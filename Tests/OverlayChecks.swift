import Cocoa

final class CanvasDelegate: ScreenshotCanvasDelegate {
    var saveCount = 0
    var completedCount = 0
    var cancelCount = 0
    var ocrCount = 0
    var pinCount = 0
    var beautifyCount = 0
    var recordCount = 0
    var pickedWindow: DetectedWindow?
    var restart: (mode: CaptureMode, delay: TimeInterval)?
    var lastSelection: CaptureSelection?
    var lastDocument: CaptureDocument? { try? lastSelection?.document() }
    var scrolling: (region: NSRect, frame: CGImage)?
    func canvasDidCancel() { cancelCount += 1 }
    func canvasDidFinish(_ selection: CaptureSelection, selectionRectInScreen: NSRect) { completedCount += 1; lastSelection = selection }
    func canvasDidRequestSave(_ selection: CaptureSelection) { saveCount += 1; lastSelection = selection }
    func canvasDidRequestPin(_ selection: CaptureSelection, selectionRectInScreen: NSRect) { pinCount += 1; lastSelection = selection }
    func canvasDidRequestOCR(_ selection: CaptureSelection) { ocrCount += 1; lastSelection = selection }
    func canvasDidRequestBeautify(_ selection: CaptureSelection) { beautifyCount += 1; lastSelection = selection }
    func canvasDidRequestScrollingCapture(region: NSRect, firstFrame: CGImage) { scrolling = (region, firstFrame) }
    func canvasDidPickWindow(_ window: DetectedWindow) { pickedWindow = window }
    func canvasDidRequestRestart(mode: CaptureMode, delay: TimeInterval) { restart = (mode, delay) }
    func canvasDidRequestRecording() { recordCount += 1 }
}

/// A desktop with one app window, drawn at `scale` pixels per point.
private func overlayFakeDesktop(_ size: NSSize, scale: CGFloat, window: NSRect) -> CGImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGradient(starting: NSColor(hex: 0x2B4C6F), ending: NSColor(hex: 0x7A5C8E))!.draw(in: NSRect(origin: .zero, size: size), angle: 35)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: window, xRadius: 10, yRadius: 10).fill()
    NSColor(hex: 0xECEEED).setFill()
    NSBezierPath(rect: NSRect(x: window.minX, y: window.maxY - 44, width: window.width, height: 34)).fill()
    for (index, color) in [NSColor(hex: 0xFF5F57), NSColor(hex: 0xFEBC2E), NSColor(hex: 0x28C840)].enumerated() {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: window.minX + 14 + CGFloat(index) * 20, y: window.maxY - 26, width: 12, height: 12)).fill()
    }
    ("ENShot release notes" as NSString).draw(at: NSPoint(x: window.minX + 40, y: window.maxY - 100),
                                             withAttributes: [.font: NSFont.systemFont(ofSize: 30, weight: .bold), .foregroundColor: Theme.ink])
    for row in 0..<9 {
        NSColor(hex: row % 3 == 0 ? 0x14A57A : 0xC9CECB).setFill()
        let width = window.width - 80 - CGFloat((row * 97) % 260)
        NSBezierPath(roundedRect: NSRect(x: window.minX + 40, y: window.maxY - 150 - CGFloat(row) * 34, width: width, height: 14), xRadius: 4, yRadius: 4).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

/// Capture overlay: modes, selection, window picking, loupe, tools, shortcuts, inline text and rendering.
func runOverlayChecks() throws {
    let screen = NSScreen.screens.first!
    let panel = OverlayPanel(screen: screen)
    check(panel.animationBehavior == .none, "screenshot overlay disables window animations")
    // Waiting for an overlay to show neither keeps its window nor outlives the overlay.
    do {
        let coordinator = ScreenshotCoordinator.shared
        weak var waitedOn: NSWindow?
        autoreleasepool {
            let hidden = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: true)
            hidden.isReleasedWhenClosed = false
            waitedOn = hidden
            coordinator.markWhenOnScreenForTesting(hidden)
            check(coordinator.isWaitingForOnScreenForTesting, "an overlay not on screen yet is waited for")
        }
        check(waitedOn == nil, "waiting for an overlay to show doesn't keep its window")
        coordinator.closeOverlay()
        check(!coordinator.isWaitingForOnScreenForTesting, "closing the overlay stops waiting for it to show")
    }
    // A pointer pushed against the top of the display reports y == the window height, outside every view.
    let edgeSize = NSSize(width: 800, height: 600)
    let topEdge = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 300, y: 600), modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    let movedIn = OverlayPanel.insideContent(topEdge, size: edgeSize)
    check(movedIn.locationInWindow.y < edgeSize.height && movedIn.locationInWindow.x == 300 && movedIn.type == .leftMouseDown
          && movedIn.clickCount == 1, "a press at the top edge of the display is moved inside the overlay, so a selection can start there")
    let rightEdge = NSEvent.mouseEvent(with: .leftMouseDragged, location: NSPoint(x: 800, y: 100), modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    check(OverlayPanel.insideContent(rightEdge, size: edgeSize).locationInWindow.x < edgeSize.width, "a drag at the right edge stays inside the overlay")
    let inside = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    check(OverlayPanel.insideContent(inside, size: edgeSize) === inside, "presses inside the overlay are passed on unchanged")
    // macOS gives a press on a display's top row to the menu bar, so the pointer is kept a point below it while picking.
    let display = NSRect(x: 0, y: 0, width: 2560, height: 1440)
    check(OverlayPanel.pointerBelowTopEdge(NSPoint(x: 800, y: 1440), frame: display) == NSPoint(x: 800, y: 1439),
          "a pointer on the top row of the display is moved one point down, where the overlay gets its press")
    check(OverlayPanel.pointerBelowTopEdge(NSPoint(x: 800, y: 1439), frame: display) == nil
          && OverlayPanel.pointerBelowTopEdge(NSPoint(x: 2600, y: 1440), frame: display) == nil
          && OverlayPanel.pointerBelowTopEdge(NSPoint(x: 800, y: 1442), frame: display) == nil,
          "the pointer is left alone below the top row and on other displays")
    check(OverlayPanel.pointerBelowTopEdge(NSPoint(x: 800, y: 1440), frame: display,
                                           otherDisplays: [NSRect(x: 0, y: 1440, width: 1728, height: 1117)]) == nil,
          "a pointer at the top edge can move on to a display arranged above")
    check(ScreenshotCanvasView.topEdgeSnap >= 1, "a selection started a point below the top edge starts at the edge")
    check(panel.styleMask.contains(.nonactivatingPanel) && !panel.canBecomeMain, "overlay takes keyboard focus without becoming the main window")
    check(!panel.hidesOnDeactivate, "overlay remains visible while another app is active")

    // Exercise the real canvas and event handlers without screen-recording permission or visible UI.
    panel.setFrame(NSRect(x: -20000, y: -20000, width: 900, height: 700), display: false)
    let background = NSImage(size: NSSize(width: 900, height: 700))
    background.lockFocus()
    NSColor.darkGray.setFill()
    NSRect(x: 0, y: 0, width: 900, height: 700).fill()
    background.unlockFocus()
    // Own preferences: the overlay changes cursor, color format and recent colors.
    let settingsSuite = "ENShotOverlayTests-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: settingsSuite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: settingsSuite)!)
    let canvas = ScreenshotCanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 700),
        screenImage: background, screenCGImage: nil, mosaicImage: nil, detectedWindows: [], settings: settings)
    panel.contentView = canvas
    panel.makeFirstResponder(canvas)
    let foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    panel.makeKeyAndOrderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(NSWorkspace.shared.frontmostApplication?.processIdentifier == foregroundPID, "presenting the overlay preserves the foreground application")
    check(panel.isKeyWindow && panel.firstResponder === canvas, "nonactivating overlay still receives keyboard focus")
    panel.orderOut(nil)
    let delegate = CanvasDelegate()
    canvas.delegate = delegate
    let toolbar = canvas.toolbar

    func key(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false, on view: NSView? = nil) {
        (view ?? canvas).keyDown(with: keyEvent(chars, code: code, window: panel, modifiers: modifiers, repeatKey: repeatKey))
    }

    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1, on target: ScreenshotCanvasView? = nil) {
        let view = target ?? canvas
        let event = mouseEvent(type, x, y, window: view.window ?? panel, modifiers: modifiers, clickCount: clickCount)
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        case .mouseMoved: view.mouseMoved(with: event)
        default: fatalError("unsupported mouse event")
        }
    }

    func click(_ x: CGFloat, _ y: CGFloat, modifiers: NSEvent.ModifierFlags = [], on target: ScreenshotCanvasView? = nil) {
        mouse(.leftMouseDown, x, y, modifiers: modifiers, on: target)
        mouse(.leftMouseUp, x, y, modifiers: modifiers, on: target)
    }

    func drag(_ from: NSPoint, _ to: NSPoint, modifiers: NSEvent.ModifierFlags = [], on target: ScreenshotCanvasView? = nil) {
        mouse(.leftMouseDown, from.x, from.y, modifiers: modifiers, on: target)
        mouse(.leftMouseDragged, (from.x + to.x) / 2, (from.y + to.y) / 2, modifiers: modifiers, on: target)
        mouse(.leftMouseDragged, to.x, to.y, modifiers: modifiers, on: target)
        mouse(.leftMouseUp, to.x, to.y, modifiers: modifiers, on: target)
    }

    func renderedCGImage() -> CGImage {
        let image = canvas.renderSelectedImage()!
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
    }

    func patch(_ image: CGImage, at point: NSPoint) -> Data {
        let scale = CGFloat(image.width) / canvas.selectionRect.width
        let size = 50 * scale
        let rect = CGRect(x: (point.x - canvas.selectionRect.minX - 25) * scale,
            y: (canvas.selectionRect.maxY - point.y - 25) * scale, width: size, height: size)
        return NSBitmapImageRep(cgImage: image.cropping(to: rect)!).representation(using: .png, properties: [:])!
    }

    // Mode bar before a selection.
    check(!canvas.modeBar.isHidden && toolbar.isHidden, "the mode bar shows until a region is selected")
    for id in ["overlay.mode.area", "overlay.mode.window", "overlay.mode.fullscreen", "overlay.mode.scrolling", "overlay.mode.text",
               "overlay.mode.record", "overlay.delay", "overlay.cursor", "overlay.exit", "overlay.hintBar", "overlay.hintBar.close"] {
        check(canvas.descendant(id) != nil, "overlay exposes \(id)")
    }
    // Dismissal is a preference shared by every display, and survives a new capture.
    canvas.mode = .window
    let otherDisplay = ScreenshotCanvasView(frame: canvas.bounds, screenImage: background, screenCGImage: nil,
                                            detectedWindows: [], mode: .window, settings: settings)
    check(settings.showCaptureHints && !canvas.hintBar.isHidden, "capture hints are shown by default")
    let closeHints = canvas.descendant("overlay.hintBar.close", as: NSButton.self)!
    let closePoint = closeHints.convert(NSPoint(x: closeHints.bounds.midX, y: closeHints.bounds.midY), to: canvas)
    check(canvas.hitTest(closePoint) === closeHints && closeHints.accessibilityLabel() == L("Hide capture hints"),
          "the hint close button receives mouse input and has an accessible label")
    check(canvas.hitTest(NSPoint(x: canvas.hintBar.frame.minX + 10, y: canvas.hintBar.frame.midY)) === canvas,
          "the rest of the hint bar still passes capture input through")
    closeHints.performClick(nil)
    check(!settings.showCaptureHints && canvas.hintBar.isHidden && otherDisplay.hintBar.isHidden,
          "closing hints hides them on all displays")
    check(delegate.cancelCount == 0 && delegate.pickedWindow == nil && canvas.selectionRect == .zero && !canvas.isSelectionLocked,
          "closing hints keeps capture active without changing the selection")
    canvas.mode = .text
    canvas.setFrameSize(NSSize(width: 1000, height: 700))
    check(canvas.hintBar.isHidden, "mode changes and relayout do not bring dismissed hints back")
    let nextCapture = ScreenshotCanvasView(frame: canvas.bounds, screenImage: background, screenCGImage: nil,
        detectedWindows: [], mode: .window, settings: AppSettings(defaults: settings.defaults))
    check(nextCapture.hintBar.isHidden, "a new capture reads the persisted hint preference")
    settings.showCaptureHints = true
    check(!canvas.hintBar.isHidden && !otherDisplay.hintBar.isHidden, "turning capture hints back on restores visible hint bars")
    canvas.setFrameSize(NSSize(width: 900, height: 700))
    canvas.mode = .area
    key("\t", code: 48)
    check(canvas.mode == .window, "Tab switches to window mode")
    key("\t", code: 48, modifiers: .shift)
    check(canvas.mode == .area, "Shift-Tab switches back to area mode")
    (canvas.descendant("overlay.mode.text") as? NSButton)?.performClick(nil)
    check(canvas.mode == .text, "clicking a mode in the bar switches mode")
    (canvas.descendant("overlay.mode.area") as? NSButton)?.performClick(nil)
    let cursorWasShown = settings.showCursor
    (canvas.descendant("overlay.cursor") as? NSButton)?.performClick(nil)
    check(settings.showCursor != cursorWasShown && canvas.modeBar.showsCursor == settings.showCursor, "the cursor toggle changes Show Cursor")
    (canvas.descendant("overlay.cursor") as? NSButton)?.performClick(nil)
    (canvas.descendant("overlay.mode.record") as? NSButton)?.performClick(nil)
    check(delegate.recordCount == 1, "the record button starts step recording")
    (canvas.descendant("overlay.delay") as? NSButton)?.performClick(nil)
    (canvas.descendant("overlay.delay.3") as? NSButton)?.performClick(nil)
    check(delegate.restart?.mode == .area && delegate.restart?.delay == 3, "choosing a delay restarts the capture after the countdown")
    check(canvas.descendant("overlay.delay.3") == nil, "the delay menu closes after a choice")

    key("a", code: 0)
    check(toolbar.selectedTool == nil, "tool shortcuts wait for a locked selection")
    mouse(.leftMouseDown, 100, 100)
    mouse(.leftMouseDragged, 800, 550)
    check(canvas.modeBar.isHidden, "the mode bar hides while dragging a selection")
    mouse(.leftMouseUp, 800, 550)
    check(canvas.isSelectionLocked && canvas.selectionRect.size == NSSize(width: 700, height: 450), "drag locks the screenshot region")
    check(!toolbar.isHidden && canvas.modeBar.isHidden, "the annotation toolbar replaces the mode bar")
    check(toolbar.frame.maxY <= canvas.selectionRect.minY - 8 + 0.5 && abs(toolbar.frame.minX + toolbar.mainBarSize.width - canvas.selectionRect.maxX) < 1,
          "the toolbar sits 8 pt below the selection, right-aligned")
    for id in AnnotationTool.toolbarOrder.map({ "overlay.tool." + String(describing: $0) })
        + ["overlay.undo", "overlay.redo", "overlay.ocr", "overlay.pin", "overlay.beautify", "overlay.save", "overlay.cancel", "overlay.done", "overlay.lockRatio"] {
        check(canvas.descendant(id) != nil, "overlay exposes \(id)")
    }
    key("\t", code: 48)
    check(canvas.mode == .area, "Tab does not change mode once a region is selected")
    check(canvas.isAccessibilityElement() && canvas.accessibilityRole() == .group && canvas.accessibilityLabel() == L("Screenshot Overlay")
          && toolbar.isAccessibilityElement() && toolbar.styleBar.isAccessibilityElement() && toolbar.styleBar.accessibilityLabel() == L("Style"),
          "VoiceOver reads the overlay, its toolbar and the style bar as named groups")

    key("a", code: 0)
    check(toolbar.selectedTool == .arrow, "A selects the arrow")
    check(!toolbar.styleBar.isHidden && canvas.descendant("overlay.style.color.0") != nil, "the style bar shows sizes and colors for the arrow")
    key("A", code: 0, modifiers: .shift)
    key("a", code: 0, repeatKey: true)
    check(toolbar.selectedTool == .arrow, "uppercase and held shortcuts keep the tool selected")
    mouse(.leftMouseDown, 180, 180)
    key("s", code: 1)
    check(toolbar.selectedTool == .arrow, "a shortcut during a drag cannot change the active tool")
    mouse(.leftMouseDragged, 330, 250)
    mouse(.leftMouseUp, 330, 250)
    check(canvas.annotations.last?.tool == .arrow && toolbar.canUndo, "dragging draws an arrow and enables undo")
    key("r", code: 15)
    check(toolbar.selectedTool == .rectangle, "R selects the rectangle")
    check(canvas.descendant("overlay.style.fill") != nil, "rectangles offer the translucent fill toggle")
    (canvas.descendant("overlay.style.fill") as? NSButton)?.performClick(nil)
    check(toolbar.fill == .translucent, "the fill toggle turns on translucent fill")
    mouse(.leftMouseDown, 430, 180)
    mouse(.leftMouseDragged, 680, 280)
    mouse(.leftMouseUp, 680, 280)
    check(canvas.annotations.last?.tool == .rectangle && canvas.annotations.last?.filled == true, "new rectangles use the fill setting")
    (canvas.descendant("overlay.style.stroke") as? NSButton)?.performClick(nil)

    let shortcuts: [(String, UInt16, AnnotationTool)] = [("e", 14, .ellipse), ("p", 35, .brush), ("h", 4, .highlighter), ("m", 46, .mosaic),
                                                         ("b", 11, .blur), ("t", 17, .text), ("f", 3, .spotlight)]
    for (letter, code, tool) in shortcuts {
        key(letter, code: code)
        check(toolbar.selectedTool == tool, "\(letter.uppercased()) selects \(tool.title)")
    }
    check(!toolbar.styleBar.isHidden && canvas.descendant("overlay.style.spotlight.0") != nil && canvas.descendant("overlay.style.size.0") == nil
          && canvas.descendant("overlay.style.color.0") == nil, "spotlight offers only its shapes")
    // A Cyrillic layout types к on the R key: the key's place on a US keyboard picks the tool, as menus do.
    key("к", code: 15)
    check(toolbar.selectedTool == .rectangle, "tool keys work with a non-Latin keyboard layout")
    key("h", code: 4)
    drag(NSPoint(x: 130, y: 470), NSPoint(x: 330, y: 470))
    check(canvas.annotations.last?.tool == .highlighter, "the highlighter draws a stroke")
    key("z", code: 6, modifiers: .command)
    check(canvas.annotations.last?.tool == .rectangle && toolbar.canRedo, "Command-Z undoes the highlighter")
    key("z", code: 6, modifiers: [.command, .shift])
    check(canvas.annotations.last?.tool == .highlighter && !toolbar.canRedo, "Shift-Command-Z redoes it")
    (canvas.descendant("overlay.undo") as? NSButton)?.performClick(nil)
    check(canvas.annotations.last?.tool == .rectangle, "the toolbar undo button undoes")
    key("я", code: 6, modifiers: .command)
    check(canvas.annotations.last?.tool == .arrow, "Command-Z undoes with a non-Latin keyboard layout")
    key("Я", code: 6, modifiers: [.command, .shift])
    check(canvas.annotations.last?.tool == .rectangle, "Shift-Command-Z redoes with a non-Latin keyboard layout")

    // Shift constrains shapes to squares.
    key("e", code: 14)
    drag(NSPoint(x: 600, y: 330), NSPoint(x: 700, y: 360), modifiers: .shift)
    let circle = canvas.annotations.last!.boundingRect
    check(abs(circle.width - circle.height) < 0.5, "Shift draws a circle")
    key("z", code: 6, modifiers: .command)

    // Selecting, restyling and deleting an annotation.
    toolbar.selectTool(nil)
    click(555, 230)
    check(canvas.selectedAnnotationID == canvas.annotations.last?.id, "clicking an annotation selects it")
    (canvas.descendant("overlay.style.color.3") as? NSButton)?.performClick(nil)
    check(OverlayToolbarView.same(canvas.annotations.last!.color, Theme.palette[3].color), "a color click restyles the selected annotation")
    for _ in 0..<8 { (canvas.descendant("overlay.style.color.3") as? NSButton)?.performClick(nil) }
    key("z", code: 6, modifiers: .command)
    check(!OverlayToolbarView.same(canvas.annotations.last!.color, Theme.palette[3].color), "choosing the color an annotation already has adds no undo step")
    key("z", code: 6, modifiers: [.command, .shift])
    let count = canvas.annotations.count
    key("\u{7f}", code: 51)
    check(canvas.annotations.count == count - 1, "Delete removes the selected annotation")
    key("z", code: 6, modifiers: .command)
    check(canvas.annotations.count == count, "deleting can be undone")
    // Undo and Delete wait for a drag to end; the move is then one undo step.
    let beforeMove = canvas.annotations.last!.boundingRect
    mouse(.leftMouseDown, 555, 230)
    mouse(.leftMouseDragged, 575, 240)
    key("z", code: 6, modifiers: .command)
    key("\u{7f}", code: 51)
    mouse(.leftMouseUp, 575, 240)
    check(canvas.annotations.count == count && canvas.annotations.last!.boundingRect == beforeMove.offsetBy(dx: 20, dy: 10),
          "undo and delete during a drag leave the dragged annotation alone")
    key("z", code: 6, modifiers: .command)
    check(canvas.annotations.count == count && canvas.annotations.last!.boundingRect == beforeMove, "the drag is one undo step")

    key("s", code: 1)
    check(toolbar.selectedTool == .step, "S selects numbered steps")
    let firstPoint = NSPoint(x: 250, y: 400)
    let secondPoint = NSPoint(x: 450, y: 400)
    let thirdPoint = NSPoint(x: 650, y: 400)
    let empty = renderedCGImage()
    click(firstPoint.x, firstPoint.y)
    let first = renderedCGImage()
    check(patch(first, at: firstPoint) != patch(empty, at: firstPoint), "a single click renders a step marker")
    click(secondPoint.x, secondPoint.y)
    let second = renderedCGImage()
    check(patch(first, at: firstPoint) != patch(second, at: secondPoint), "successive markers have distinct number labels")
    key("z", code: 6, modifiers: .command)
    let undone = renderedCGImage()
    check(patch(undone, at: secondPoint) == patch(empty, at: secondPoint), "Command-Z removes the most recent step")
    click(secondPoint.x, secondPoint.y)
    check(patch(renderedCGImage(), at: secondPoint) == patch(second, at: secondPoint), "undo reuses the removed step number")
    click(thirdPoint.x, thirdPoint.y)

    key("s", code: 1, modifiers: .command)
    check(delegate.saveCount == 1 && toolbar.selectedTool == .step, "Command-S still saves instead of selecting steps")
    key("a", code: 0, modifiers: .control)
    key("r", code: 15, modifiers: .option)
    check(toolbar.selectedTool == .step, "Control and Option combinations do not select annotation tools")

    // Inline, multi-line text.
    toolbar.selectTool(.text)
    check(canvas.descendant("overlay.style.textStyle.1") != nil, "text offers its styles")
    click(160, 520)
    let editor = canvas.textEditor!
    check(panel.firstResponder === editor && editor.identifier?.rawValue == "overlay.textEditor", "clicking with the text tool starts inline editing")
    editor.insertText("ARS", replacementRange: NSRange(location: NSNotFound, length: 0))
    key("a", code: 0)
    key("r", code: 15)
    key("s", code: 1)
    check(toolbar.selectedTool == .text && editor.string == "ARS", "inline text ARS stays text without switching tools")
    editor.insertNewline(nil)
    editor.insertText("line 2", replacementRange: NSRange(location: NSNotFound, length: 0))
    let oneLineTop = editor.frame.maxY
    check(editor.string == "ARS\nline 2" && abs(editor.anchorTop - oneLineTop) < 0.5, "Return adds a line and the text keeps its top edge")
    (canvas.descendant("overlay.style.textStyle.1") as? NSButton)?.performClick(nil)
    check(editor.textStyle == .white && panel.firstResponder === editor, "a text style applies while typing")
    toolbar.selectTool(.step)
    check(panel.firstResponder === canvas && canvas.textEditor == nil, "toolbar selection restores keyboard focus to the canvas")
    let text = canvas.annotations.last!
    check(text.tool == .text && text.text == "ARS\nline 2" && text.textBackground == .white, "finished text becomes a multi-line annotation")
    check(abs(text.startPoint.y + text.textSize.height - oneLineTop) < 1, "the rendered text lines up with the editor")
    toolbar.selectTool(.text)
    click(text.startPoint.x + 4, text.startPoint.y + 4)
    check(canvas.textEditor?.string == "ARS\nline 2" && canvas.annotations.last?.tool != .text, "clicking existing text with the text tool edits it")
    canvas.textEditor?.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
    key("\u{1b}", code: 53, on: canvas.textEditor)
    check(canvas.textEditor == nil && canvas.annotations.last?.text == "ARS\nline 2!" && delegate.cancelCount == 0, "Escape finishes text without leaving the overlay")
    click(500, 300)
    let composing = canvas.textEditor!
    composing.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    key("\u{1b}", code: 53, on: composing)
    composing.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    check(canvas.textEditor === composing && delegate.cancelCount == 0, "Escape during input-method composition belongs to the composition")
    composing.unmarkText()
    composing.string = ""
    key("\u{1b}", code: 53, on: composing)
    check(canvas.textEditor == nil, "Escape finishes text once composition ends")
    toolbar.selectTool(.step)

    let png = NSBitmapImageRep(cgImage: renderedCGImage()).representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    let canvasBitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
    canvas.cacheDisplay(in: canvas.bounds, to: canvasBitmap)
    try canvasBitmap.representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent("canvas-preview.png"))
    for (id, counter) in [("overlay.ocr", { delegate.ocrCount }), ("overlay.pin", { delegate.pinCount }), ("overlay.beautify", { delegate.beautifyCount })] {
        let before = counter()
        (canvas.descendant(id) as? NSButton)?.performClick(nil)
        check(counter() == before + 1, "\(id) reaches the coordinator")
    }
    key("c", code: 8, modifiers: .command)
    check(delegate.completedCount == 1, "Command-C still completes the screenshot")
    key("\r", code: 36)
    check(delegate.completedCount == 2, "Return completes the screenshot")
    check(delegate.lastDocument?.annotations.count == canvas.annotations.count && delegate.lastDocument?.logicalSize == canvas.selectionRect.size,
          "the coordinator receives the built capture with its annotations")
    key("\u{1b}", code: 53)
    check(delegate.cancelCount == 1, "Escape still cancels the screenshot")
    let cropped = try canvas.makeDocument()
    check(cropped.baseCGImage!.width < 1800 && cropped.logicalSize == canvas.selectionRect.size, "saved captures contain the selected region only")
    check(cropped.kind == .area && cropped.annotations.count == canvas.annotations.count, "a dragged region is an area capture with its annotations")
    panel.close()

    try runOverlayDesktopChecks(settings: settings)
    try runOverlayHandOffChecks(settings: settings)
    try runOverlayMotionChecks(settings: settings)
    try runSurfaceMotionChecks()
    try runRetinaChecks(settings: settings)
}

/// Window picking, full screen, text, color picking and the design snapshots, on a 2× desktop with one app window.
private func runOverlayDesktopChecks(settings: AppSettings) throws {
    let size = NSSize(width: 1280, height: 800)
    let appWindow = NSRect(x: 220, y: 150, width: 840, height: 520)
    let desktop = overlayFakeDesktop(size, scale: 2, window: appWindow)
    let windows = [DetectedWindow(windowID: 4242, ownerName: "Safari", title: "ENShot release notes", frame: appWindow),
                   DetectedWindow(windowID: 0, ownerName: "Screen", title: L("Full Screen"), frame: NSRect(origin: .zero, size: size))]

    func makeCanvas(_ mode: CaptureMode) -> (ScreenshotCanvasView, NSWindow, CanvasDelegate) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // No mosaic passed: the canvas makes it when the mosaic tool is first used, as in the app.
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                          screenCGImage: desktop, detectedWindows: windows, mode: mode, settings: settings)
        let delegate = CanvasDelegate()
        canvas.delegate = delegate
        window.contentView = canvas
        window.makeFirstResponder(canvas)
        return (canvas, window, delegate)
    }
    func send(_ type: NSEvent.EventType, _ point: NSPoint, to canvas: ScreenshotCanvasView, clickCount: Int = 1) {
        let event = mouseEvent(type, point.x, point.y, window: canvas.window!, clickCount: clickCount)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: canvas.mouseMoved(with: event)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint, on canvas: ScreenshotCanvasView) {
        send(.leftMouseDown, from, to: canvas)
        send(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), to: canvas)
        send(.leftMouseDragged, to, to: canvas)
        send(.leftMouseUp, to, to: canvas)
    }
    func display(_ canvas: ScreenshotCanvasView, around point: NSPoint) -> Data {
        let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / canvas.bounds.width
        let rect = CGRect(x: (point.x - 20) * scale, y: (canvas.bounds.height - point.y - 20) * scale, width: 40 * scale, height: 40 * scale)
        return pngData(bitmap.cgImage!.cropping(to: rect)!)
    }

    do {
        // The overlay shows before ScreenCaptureKit returns the frozen image: transparent, and finishing waits for it.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(size: size), screenCGImage: nil,
                                          detectedWindows: windows, mode: .area, settings: settings)
        let delegate = CanvasDelegate()
        canvas.delegate = delegate
        window.contentView = canvas
        canvas.awaitScreenImage(pixelScale: 2)
        let middle = NSPoint(x: size.width / 2, y: size.height / 2)
        let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        let alpha = bitmap.colorAt(x: Int(middle.x * CGFloat(bitmap.pixelsWide) / size.width), y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 1
        check(canvas.isAwaitingScreenImage && alpha < 0.6, "before its image the overlay only dims the live screen (alpha \(alpha))")
        drag(NSPoint(x: 120, y: 120), NSPoint(x: 420, y: 360), on: canvas)
        canvas.toolbarDidClickDone()
        check(delegate.completedCount == 0, "a selection finished before the image arrives waits for it")
        canvas.setScreenImage(NSImage(cgImage: desktop, size: size), cgImage: desktop)
        check(!canvas.isAwaitingScreenImage && delegate.completedCount == 1
              && delegate.lastDocument?.baseCGImage?.width == 600,
              "once the image arrives the waiting selection finishes, cut from the frozen image")
        window.close()
    }

    check(OverlayColorText.string((7, 193, 96), format: 0) == "#07C160", "colors copy as HEX")
    check(OverlayColorText.string((7, 193, 96), format: 1) == "rgb(7, 193, 96)", "Shift switches colors to RGB")
    check(OverlayColorText.string((255, 0, 0), format: 2) == "hsl(0, 100%, 50%)", "and then to HSL")
    let probe = OverlayColorText.sample(desktop, x: Int(appWindow.midX * 2), y: Int((size.height - appWindow.minY - 20) * 2))
    check(probe.map { $0.r == 255 && $0.g == 255 && $0.b == 255 } == true, "the loupe samples the frozen pixels")

    // Area mode: hovering highlights the window; the loupe follows the pointer; a click selects the window.
    do {
        let (canvas, window, delegate) = makeCanvas(.area)
        send(.mouseMoved, NSPoint(x: 612, y: 420), to: canvas)
        try snapshot(window: window, name: "overlay-select", maxHeight: 1000)
        send(.leftMouseDown, NSPoint(x: 612, y: 420), to: canvas)
        send(.leftMouseUp, NSPoint(x: 612, y: 420), to: canvas)
        check(canvas.isSelectionLocked && canvas.selectionRect == appWindow, "a click in area mode selects the window under the pointer")
        let document = try canvas.makeDocument()
        check(document.kind == .window && document.sourceApp == "Safari" && document.title == "ENShot release notes",
              "a clicked window becomes a window capture with its app and title")
        check(document.baseCGImage!.width == Int(appWindow.width * 2), "window captures keep Retina pixels")
        check(delegate.completedCount == 0, "selecting a window waits for annotation")
        canvas.keyDown(with: keyEvent("\u{F703}", code: 124, window: window))
        canvas.keyDown(with: keyEvent("\u{F702}", code: 123, window: window))
        let moved = try canvas.makeDocument()
        check(canvas.selectionRect == appWindow && moved.kind == .area && moved.title == L("Screenshot") && moved.sourceApp == "Safari",
              "moving a clicked window's selection makes it an area capture of that app")

        // Annotate state for the design comparison.
        canvas.toolbar.selectTool(.rectangle)
        send(.leftMouseDown, NSPoint(x: 260, y: 330), to: canvas)
        send(.leftMouseDragged, NSPoint(x: 560, y: 470), to: canvas)
        send(.leftMouseUp, NSPoint(x: 560, y: 470), to: canvas)
        canvas.toolbar.selectTool(.arrow)
        send(.leftMouseDown, NSPoint(x: 780, y: 260), to: canvas)
        send(.leftMouseDragged, NSPoint(x: 600, y: 360), to: canvas)
        send(.leftMouseUp, NSPoint(x: 600, y: 360), to: canvas)
        canvas.toolbar.selectTool(.step)
        send(.leftMouseDown, NSPoint(x: 820, y: 240), to: canvas)
        send(.leftMouseUp, NSPoint(x: 820, y: 240), to: canvas)
        canvas.toolbar.selectTool(.highlighter)
        check(canvas.toolbar.frame.maxY <= appWindow.minY - 8 + 0.5, "the toolbar is under the selected window")
        try snapshot(window: window, name: "overlay-annotate", maxHeight: 1000)
        window.close()
    }

    // Window mode: a click hands the window to the coordinator for a clean single-window capture.
    do {
        let (canvas, window, delegate) = makeCanvas(.window)
        send(.mouseMoved, NSPoint(x: 40, y: 40), to: canvas)
        send(.leftMouseDown, NSPoint(x: 40, y: 40), to: canvas)
        check(delegate.pickedWindow == nil, "window mode ignores the desktop")
        send(.mouseMoved, NSPoint(x: 500, y: 400), to: canvas)
        send(.leftMouseDown, NSPoint(x: 500, y: 400), to: canvas)
        check(delegate.pickedWindow?.windowID == 4242, "window mode captures the clicked window")
        let fallback = try canvas.document(for: appWindow, window: windows[0])
        check(fallback.kind == .window && fallback.annotations.isEmpty && fallback.logicalSize == appWindow.size, "the frozen screen is the window capture fallback")
        window.close()
    }

    // Full screen: one click captures everything.
    do {
        let (canvas, window, delegate) = makeCanvas(.fullscreen)
        send(.leftMouseDown, NSPoint(x: 10, y: 10), to: canvas)
        check(delegate.completedCount == 1 && canvas.selectionRect == canvas.bounds, "a click captures the full screen")
        let document = try canvas.makeDocument()
        check(document.kind == .fullscreen && document.sourceApp == nil, "full screen captures are marked as such")
        window.close()
    }

    // Text mode: the selection is recognized immediately.
    do {
        let (canvas, window, delegate) = makeCanvas(.text)
        send(.leftMouseDown, NSPoint(x: 300, y: 500), to: canvas)
        send(.leftMouseDragged, NSPoint(x: 700, y: 600), to: canvas)
        send(.leftMouseUp, NSPoint(x: 700, y: 600), to: canvas)
        check(delegate.ocrCount == 1 && delegate.completedCount == 0 && canvas.toolbar.isHidden, "text mode recognizes the selection without the toolbar")
        let document = try canvas.makeDocument()
        check(document.kind == .area && document.sourceApp == "Safari", "a region inside a window records the source app")
        window.close()
    }

    // Color picker: click copies the color and closes.
    do {
        settings.colorFormat = 0
        let (canvas, window, delegate) = makeCanvas(.colorPicker)
        let point = NSPoint(x: appWindow.midX, y: appWindow.minY + 20)
        send(.mouseMoved, point, to: canvas)
        canvas.keyDown(with: keyEvent("\t", code: 48, window: window))
        check(canvas.mode == .colorPicker, "Tab does not leave the color picker")
        canvas.keyDown(with: keyEvent("c", code: 8, window: window))
        check(NSPasteboard.general.string(forType: .string) == "#FFFFFF" && delegate.cancelCount == 1, "C copies the HEX color and exits")
        check(settings.recentColors.first == "#FFFFFF", "picked colors are remembered")
        window.close()
    }

    // The pointer at a display's top edge reports y == maxY, just outside the frame.
    let primary = NSScreen.screens.first!
    let edge = NSPoint(x: primary.frame.midX, y: primary.frame.maxY)
    if !NSScreen.screens.dropFirst().contains(where: { NSMouseInRect(edge, $0.frame, false) }) {
        check(ScreenshotCoordinator.screen(containing: edge) == primary, "a capture started with the pointer at the top edge uses that display")
    }

    // Spotlights that overlap stay bright where they overlap.
    do {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 100).fill()
        let spots = [AnnotationItem(tool: .spotlight, color: .red, size: .medium, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 80)),
                     AnnotationItem(tool: .spotlight, color: .red, size: .medium, startPoint: NSPoint(x: 80, y: 20), endPoint: NSPoint(x: 180, y: 80))]
        AnnotationRenderer.drawAll(spots, in: NSRect(x: 0, y: 0, width: 200, height: 100), assets: RenderAssets(mosaic: nil, blur: nil))
        NSGraphicsContext.restoreGraphicsState()
        let red = { (x: Int, y: Int) in rep.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!.redComponent }
        check(red(100, 50) > 0.97 && red(50, 50) > 0.97 && red(150, 50) > 0.97, "overlapping spotlights stay bright, including where they overlap")
        check(red(8, 50) < 0.6 && red(100, 8) < 0.6, "the area outside every spotlight is dimmed")
    }

    // Trackpads report fractional points: the selection snaps to whole pixels so badge, crop and document agree.
    do {
        let (canvas, window, _) = makeCanvas(.area)
        drag(NSPoint(x: 300.3, y: 260.2), NSPoint(x: 500.8, y: 410.7), on: canvas)
        let rect = canvas.selectionRect
        check([rect.minX, rect.minY, rect.width, rect.height].allSatisfy { abs(($0 * 2).rounded() - $0 * 2) < 0.001 }, "a fractional drag snaps to the pixel grid")
        let document = try canvas.makeDocument()
        check(document.logicalSize == rect.size && document.baseCGImage!.width == Int(rect.width * 2) && abs(document.scale - 2) < 0.0001,
              "the document covers exactly the selected pixels at the screen's scale")

        // The toolbar steps aside while the selection moves and the lock button stays on the size badge.
        canvas.descendant("overlay.lockRatio", as: NSButton.self)!.performClick(nil)
        check(canvas.lockAspect, "the lock button locks the aspect ratio")
        send(.leftMouseDown, NSPoint(x: rect.midX, y: rect.midY), to: canvas)
        send(.leftMouseDragged, NSPoint(x: rect.midX + 40, y: rect.midY - 30), to: canvas)
        let lock = canvas.descendant("overlay.lockRatio", as: NSView.self)!
        check(canvas.toolbar.isHidden && abs(lock.frame.minY - (canvas.selectionRect.maxY + 6 + 3)) < 0.5,
              "while the selection moves the toolbar hides and the lock button follows the size badge")
        send(.leftMouseUp, NSPoint(x: rect.midX + 40, y: rect.midY - 30), to: canvas)
        check(!canvas.toolbar.isHidden && canvas.toolbar.frame.maxY <= canvas.selectionRect.minY - 8 + 0.5, "the toolbar returns under the moved selection")
        canvas.rightMouseDown(with: mouseEvent(.rightMouseDown, 10, 10, window: window))
        check(!canvas.isSelectionLocked && !canvas.lockAspect, "starting over clears the hidden aspect lock")
        drag(NSPoint(x: 300, y: 260), NSPoint(x: 700, y: 620), on: canvas)
        check(canvas.selectionRect.size == NSSize(width: 400, height: 360), "a new selection is not forced square")

        // A tooltip whose button leaves the style bar (another tool) does not linger.
        canvas.toolbar.selectTool(.arrow)
        let swatch = canvas.descendant("overlay.style.color.0", as: OverlayHUDButton.self)!
        swatch.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!)
        let tooltip = canvas.subviews.first { $0 is OverlayTooltipView }!
        check(!tooltip.isHidden, "hovering a style button shows its tooltip")

        // The mosaic copy is made on first use.
        canvas.toolbar.selectTool(.mosaic)
        check(tooltip.isHidden && canvas.descendant("overlay.style.color.0") == nil, "the tooltip hides when its button leaves the style bar")
        let title = NSPoint(x: 400, y: appWindow.maxY - 85)
        let before = display(canvas, around: title)
        drag(NSPoint(x: 330, y: title.y - 10), NSPoint(x: 470, y: title.y + 10), on: canvas)
        check(canvas.annotations.last?.tool == .mosaic && display(canvas, around: title) != before, "the mosaic tool pixelates the frozen screen")
        window.close()
    }

    // Scrolling: the first frame is the raw region, without the pointer, even with Show Cursor on.
    do {
        let showed = settings.showCursor
        settings.showCursor = true
        defer { settings.showCursor = showed }
        let (canvas, window, delegate) = makeCanvas(.scrolling)
        canvas.cursorSnapshot = CursorSnapshot(image: NSCursor.arrow.image, frame: NSRect(x: 600, y: 400, width: 24, height: 24))
        drag(NSPoint(x: 400, y: 300), NSPoint(x: 800, y: 600), on: canvas)
        canvas.keyDown(with: keyEvent("\r", code: 36, window: window))
        let region = NSRect(x: 400, y: 300, width: 400, height: 300)
        let raw = desktop.cropping(to: CGRect(x: 800, y: (size.height - region.maxY) * 2, width: 800, height: 600))!
        check(delegate.scrolling?.region == region && delegate.completedCount == 0, "Return starts the scrolling capture with the region")
        check(delegate.scrolling.map { pngData($0.frame) == pngData(raw) } == true, "the first scrolling frame has no pointer drawn in")
        window.close()
    }
}


private func overlayWait(timeout: TimeInterval = 60, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        if Date() > deadline { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    return true
}

/// Done hands the coordinator a crop and closes the overlay at once; the document is made off the main thread, byte for
/// byte what the overlay used to make on it, and a capture started meanwhile keeps its own after-capture action.
private func runOverlayHandOffChecks(settings: AppSettings) throws {
    typealias Outcome = ScreenshotCoordinator.Outcome
    let coordinator = ScreenshotCoordinator.shared
    var outcomes: [Outcome] = []
    coordinator.outcomeForTesting = { outcomes.append($0) }
    let threshold = CaptureWork.backgroundPixelThreshold
    let showedCursor = settings.showCursor
    defer {
        coordinator.outcomeForTesting = nil
        CaptureWork.backgroundPixelThreshold = threshold
        settings.showCursor = showedCursor
    }
    func name(_ outcome: Outcome) -> String {
        switch outcome {
        case .delivered(_, let then, _): return "delivered:" + (then?.rawValue ?? "settings")
        case .recorded: return "recorded"
        case .pinned: return "pinned"
        case .recognized: return "recognized"
        case .beautified: return "beautified"
        case .scrolling(_, _, _, let then): return "scrolling:" + (then?.rawValue ?? "settings")
        }
    }
    func documents() -> [CaptureDocument] {
        outcomes.compactMap { outcome in
            switch outcome {
            case .delivered(let document, _, _), .recorded(let document), .beautified(let document): return document
            default: return nil
            }
        }
    }
    func idle() -> Bool { overlayWait { CaptureWork.pendingCount == 0 } }

    /// An overlay in an off-screen panel, opened as if `begin` had, with `rect` selected (and annotated in area mode).
    func open(_ desktop: CGImage, size: NSSize, then: AfterCapture?, mode: CaptureMode = .area, select rect: NSRect,
              cursor: CursorSnapshot? = nil) -> (ScreenshotCanvasView, OverlayPanel) {
        let panel = OverlayPanel(screen: NSScreen.screens.first!)
        panel.setFrame(NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), display: false)
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                          screenCGImage: desktop, detectedWindows: [], mode: mode, settings: settings)
        canvas.cursorSnapshot = cursor
        panel.contentView = canvas
        panel.orderFront(nil)
        coordinator.adoptForTesting(panel, then: then)
        func drag(_ from: NSPoint, _ to: NSPoint) {
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, from.x, from.y, window: panel))
            canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, (from.x + to.x) / 2, (from.y + to.y) / 2, window: panel))
            canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, to.x, to.y, window: panel))
            canvas.mouseUp(with: mouseEvent(.leftMouseUp, to.x, to.y, window: panel))
        }
        drag(rect.origin, NSPoint(x: rect.maxX, y: rect.maxY))
        if mode == .area {
            canvas.toolbar.selectTool(.rectangle)
            drag(NSPoint(x: rect.minX + 20, y: rect.minY + 30), NSPoint(x: rect.midX, y: rect.midY))
            canvas.toolbar.selectTool(.arrow)
            drag(NSPoint(x: rect.maxX - 40, y: rect.minY + 40), NSPoint(x: rect.midX + 10, y: rect.midY - 20))
            canvas.toolbar.selectTool(nil)
        }
        return (canvas, panel)
    }

    // The documents are byte for byte what the overlay made on the main thread before: the frozen pixels
    // (with the pointer drawn in when shown), the annotations in selection coordinates, title and kind.
    let size = NSSize(width: 1280, height: 800)
    let desktop = overlayFakeDesktop(size, scale: 2, window: NSRect(x: 220, y: 150, width: 840, height: 520))
    let region = NSRect(x: 100, y: 100, width: 800, height: 500)
    let regionPixels = CGRect(x: 200, y: (size.height - region.maxY) * 2, width: 1600, height: 1000)
    // A 3.2-megapixel selection is encoded in the background, as a 6K one is in the app.
    CaptureWork.backgroundPixelThreshold = 100_000
    for showsCursor in [false, true] {
        settings.showCursor = showsCursor
        let cursor = CursorSnapshot(image: NSCursor.arrow.image, frame: NSRect(x: 400.5, y: 300.25, width: 24, height: 24))
        let (canvas, panel) = open(desktop, size: size, then: .copy, select: region, cursor: cursor)
        let annotations = canvas.annotations.map { $0.translated(x: -region.minX, y: -region.minY) }
        var pixels = desktop.cropping(to: regionPixels)!
        if showsCursor { pixels = ScreenshotCanvasView.composite(pixels, cursor: cursor, in: region)! }
        let expected = try CaptureDocument(image: pixels, logicalSize: region.size, annotations: annotations, title: L("Screenshot"), kind: .area)
        let onMainThread = try canvas.makeDocument()
        outcomes = []
        canvas.toolbarDidClickDone()
        let requested = Date()
        check(panel.alphaValue == 0 && !coordinator.isCapturing && outcomes.isEmpty && CaptureWork.pendingCount > 0,
              "Done closes the overlay at once and encodes a large selection in the background (pointer \(showsCursor ? "shown" : "hidden"))")
        check(idle() && outcomes.map(name) == ["delivered:copy"], "the background document is delivered with the capture's after-capture action")
        let made = documents()[0]
        check(made.basePNG == expected.basePNG && made.basePNG == onMainThread.basePNG,
              "the background document's pixels are byte-identical to the main-thread one (pointer \(showsCursor ? "drawn in" : "hidden"))")
        let json = JSONEncoder()
        json.outputFormatting = .sortedKeys
        check(made.logicalSize == expected.logicalSize && made.title == expected.title && made.kind == .area && made.sourceApp == nil,
              "the background document keeps the selection's size, title and kind")
        check((try? json.encode(made.annotations)) == (try? json.encode(expected.annotations)) && made.annotations.count == 2,
              "the background document keeps the annotations, in selection coordinates")
        check(made.createdAt <= requested, "the background document is dated when Done was pressed")
    }

    // Something copied while the document is made is newer than the capture: the clipboard request dates from Done.
    do {
        let (canvas, _) = open(desktop, size: size, then: .copy, select: region)
        outcomes = []
        canvas.toolbarDidClickDone()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("copied after Done", forType: .string)
        var stale: Bool?
        if idle(), case .delivered(_, _, let clipboard)? = outcomes.first { stale = !clipboard.isCurrent }
        check(stale == true, "a capture whose document is made after Done doesn't replace what was copied meanwhile")
    }

    // A display whose capture fails: dropped while unused, retried without the early overlay where the user is selecting.
    typealias Response = ScreenshotCoordinator.FailureResponse
    let respond = ScreenshotCoordinator.failureResponse
    check(respond(false, true, false, true) == Response.dropDisplay, "an unused other display whose capture fails is left out")
    check(respond(false, true, true, true) == Response.retryWithoutEarlyOverlay,
          "a failed capture of the other display the user is selecting on retries the capture instead of dropping it unseen")
    check(respond(false, true, true, false) == Response.giveUp && respond(true, true, false, false) == Response.giveUp,
          "a display that changed while the user was on it ends the capture with a notice")
    check(respond(true, true, false, true) == Response.retryWithoutEarlyOverlay && respond(true, false, false, true) == Response.giveUp,
          "the pointer's display retries without the early overlay once, then gives up with a notice")

    // A display change closes the overlay only when a frozen display no longer is as it was when frozen.
    do {
        let (_, unchangedPanel) = open(desktop, size: size, then: nil, select: region)
        coordinator.adoptForTesting(unchangedPanel, display: NSScreen.screens.first!.frame, then: nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        check(coordinator.isCapturing, "a display change that leaves the frozen display as it was keeps the overlay")
        coordinator.canvasDidCancel()
        let (_, movedPanel) = open(desktop, size: size, then: nil, select: region)
        coordinator.adoptForTesting(movedPanel, display: NSRect(x: 90_000, y: 0, width: 1280, height: 800), then: nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        check(!coordinator.isCapturing, "a display that moved or changed resolution since it was frozen closes the overlay")
    }

    // Two displays: the pointer moving to the other one takes the keyboard there, and the window it highlighted here goes.
    do {
        let window = DetectedWindow(windowID: 77, ownerName: "Notes", title: "Draft", frame: NSRect(x: 200, y: 150, width: 600, height: 400))
        func display() -> (ScreenshotCanvasView, OverlayPanel) {
            let panel = OverlayPanel(screen: NSScreen.screens.first!)
            panel.setFrame(NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), display: false)
            let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                              screenCGImage: desktop, detectedWindows: [window], mode: .area, settings: settings)
            panel.contentView = canvas
            panel.orderFront(nil)
            return (canvas, panel)
        }
        let (first, firstPanel) = display(), (second, secondPanel) = display()
        coordinator.adoptForTesting(firstPanel, others: [secondPanel], then: nil)
        first.mouseMoved(with: mouseEvent(.mouseMoved, 400, 300, window: firstPanel))
        check(first.hoveredWindowForTesting?.windowID == 77, "a window under the pointer is highlighted")
        first.mouseExited(with: mouseEvent(.mouseMoved, 400, 300, window: firstPanel))
        second.mouseEntered(with: mouseEvent(.mouseMoved, 10, 10, window: secondPanel))
        check(coordinator.canvasForDiagnostics === second && first.hoveredWindowForTesting == nil,
              "the pointer moving to another display takes the overlay there and clears this display's window highlight")
        coordinator.canvasDidCancel()
        _ = overlayWait(timeout: 2) { !firstPanel.isVisible && !secondPanel.isVisible }
    }
    settings.showCursor = false

    // A second capture can start while the first one's document is being made; each keeps its own after-capture action.
    do {
        let (first, _) = open(desktop, size: size, then: .copy, select: region)
        outcomes = []
        first.toolbarDidClickDone()
        let (second, _) = open(desktop, size: size, then: .pin, select: NSRect(x: 300, y: 200, width: 400, height: 300))
        check(idle() && outcomes.map(name) == ["delivered:copy"] && documents()[0].logicalSize == region.size,
              "the first capture is delivered with its own action while a second one is open")
        second.toolbarDidClickDone()
        check(idle() && outcomes.map(name) == ["delivered:copy", "delivered:pin"] && documents()[1].logicalSize == NSSize(width: 400, height: 300),
              "the second capture keeps the action it was started with")

        // Pin keeps the capture in history; finishing it must not clear the action of a capture opened meanwhile.
        let (pinned, pinnedPanel) = open(desktop, size: size, then: .save, select: region)
        let pinRect = pinnedPanel.convertToScreen(pinned.selectionRect)
        outcomes = []
        pinned.toolbarDidClickPin()
        let (next, _) = open(desktop, size: size, then: .edit, select: region)
        check(idle() && Set(outcomes.map(name)) == ["recorded", "pinned"] && outcomes.count == 2, "Pin records the capture and pins it, without delivering it")
        let pinnedID = outcomes.compactMap { outcome -> (UUID, NSRect)? in
            if case .pinned(_, let rect, let id) = outcome { return (id, rect) } else { return nil }
        }.first
        check(pinnedID?.0 == documents().first?.id && pinnedID?.1 == pinRect, "the pin shows the recorded capture where the selection was")
        next.toolbarDidClickDone()
        check(idle() && outcomes.map(name).last == "delivered:edit", "finishing a pin doesn't clear the action of the capture opened after it")

        // Save is the user's explicit choice; OCR, Beautify and text mode keep or skip history as before.
        let (saved, _) = open(desktop, size: size, then: .pin, select: region)
        outcomes = []
        saved.toolbarDidClickSave()
        check(idle() && outcomes.map(name) == ["delivered:save"], "Save delivers as Save whatever the capture was started with")
        let (read, _) = open(desktop, size: size, then: nil, select: region)
        outcomes = []
        read.toolbarDidClickOCR()
        check(idle() && Set(outcomes.map(name)) == ["recorded", "recognized"], "the toolbar's text recognition also keeps the capture")
        outcomes = []
        _ = open(desktop, size: size, then: nil, mode: .text, select: region)
        check(idle() && outcomes.map(name) == ["recognized"] && !coordinator.isCapturing, "text mode only reads the selection")
        let (beautified, _) = open(desktop, size: size, then: nil, select: region)
        outcomes = []
        beautified.toolbarDidClickBeautify()
        check(idle() && outcomes.map(name) == ["recorded", "beautified"] && documents().allSatisfy { $0.beautify != nil },
              "Beautify records the capture and opens it with the default background")
        let (scrolling, scrollingPanel) = open(desktop, size: size, then: .copy, mode: .scrolling, select: region)
        outcomes = []
        scrolling.keyDown(with: keyEvent("\r", code: 36, window: scrollingPanel))
        check(outcomes.map(name) == ["scrolling:copy"] && !coordinator.isCapturing, "the scrolling capture takes the after-capture action with its first frame")
    }

    // A 6K selection (6016×3384 pixels) with annotations: Done to overlay closed stays short on the main thread.
    let size6K = NSSize(width: 3008, height: 1692)
    let desktop6K = overlayFakeDesktop(size6K, scale: 2, window: NSRect(x: 300, y: 200, width: 2000, height: 1200))
    CaptureWork.backgroundPixelThreshold = threshold
    var times: [TimeInterval] = []
    var oldPath: TimeInterval = 0
    for _ in 0..<3 {
        let (canvas, panel) = open(desktop6K, size: size6K, then: .copy, select: NSRect(origin: .zero, size: size6K))
        let start = CFAbsoluteTimeGetCurrent()
        _ = try canvas.makeDocument()
        oldPath = CFAbsoluteTimeGetCurrent() - start
        outcomes = []
        let done = CFAbsoluteTimeGetCurrent()
        canvas.toolbarDidClickDone()
        times.append(CFAbsoluteTimeGetCurrent() - done)
        check((!panel.isVisible || panel.alphaValue == 0) && CaptureWork.pendingCount > 0, "a 6K selection closes the overlay before it is encoded")
        check(overlayWait { !panel.isVisible }, "the hidden overlay leaves the screen on the next turn")
        check(idle() && documents().first?.basePixelSize == NSSize(width: 6016, height: 3384), "the 6K capture is delivered at full size")
    }
    print(String(format: "TIMING: 6016x3384 with annotations, Done to overlay closed on the main thread: %.1f / %.1f / %.1f ms (encoding there: %.1f ms)",
                 times[0] * 1000, times[1] * 1000, times[2] * 1000, oldPath * 1000))
    check(times.min()! < 0.1, "Done on a 6K selection returns to the event loop within 0.1 s, without encoding")
    // A small selection doesn't wait for its encoding and the history write on the main thread either.
    outcomes = []
    let (smallCanvas, smallPanel) = open(desktop, size: size, then: .copy, select: region)
    smallCanvas.toolbarDidClickDone()
    check(smallPanel.alphaValue == 0 && CaptureWork.pendingCount > 0 && outcomes.isEmpty,
          "Done on a small selection hides the overlay at once and makes the document in the background")
    check(idle() && documents().count == 1, "the small capture is then delivered")

    // Save, Pin, Text and Beautify on a selection just under the background threshold (3.6 MP): the overlay goes
    // without the main thread encoding it first, and the action's result still arrives.
    let nearThreshold = NSRect(x: 40, y: 20, width: 1200, height: 760)
    var clickTimes: [String: Double] = [:], resultTimes: [String: Double] = [:]
    let actions: [(String, String, (ScreenshotCanvasView) -> Void)] = [
        ("Save", "delivered:save", { $0.toolbarDidClickSave() }), ("Pin", "pinned", { $0.toolbarDidClickPin() }),
        ("Text", "recognized", { $0.toolbarDidClickOCR() }), ("Beautify", "beautified", { $0.toolbarDidClickBeautify() })]
    for (label, expected, click) in actions {
        let (canvas, panel) = open(desktop, size: size, then: nil, select: nearThreshold)
        outcomes = []
        let start = CFAbsoluteTimeGetCurrent()
        click(canvas)
        clickTimes[label] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        check(panel.alphaValue == 0 && !coordinator.isCapturing, "\(label) hides the overlay at once")
        check(overlayWait { outcomes.contains { name($0) == expected } }, "\(label) still delivers its result")
        resultTimes[label] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        check(idle(), "\(label) finishes its background work")
    }
    print("TIMING: 3.6 MP toolbar action, main thread blocked / result: " + actions.map { label, _, _ in
        String(format: "%@ %.1f / %.1f ms", label, clickTimes[label]!, resultTimes[label]!) }.joined(separator: ", "))
    check(clickTimes.values.allSatisfy { $0 < 20 }, "Save, Pin, Text and Beautify return to the event loop without encoding the selection")
    check(!coordinator.isCapturing, "no capture is left open after the hand-off checks")
}

/// The overlay's chrome moves like the recording bar's and costs the frozen screen nothing: hovering and dragging
/// change layers over it, the bars share the recording bar's look, and Reduce Motion keeps only fades.
private func runOverlayMotionChecks(settings: AppSettings) throws {
    let size = NSSize(width: 1280, height: 800)
    let appWindow = NSRect(x: 220, y: 150, width: 840, height: 520)
    let desktop = overlayFakeDesktop(size, scale: 2, window: appWindow)
    let screenRect = NSRect(origin: .zero, size: size)
    let windows = [DetectedWindow(windowID: 4242, ownerName: "Safari", title: "ENShot release notes", frame: appWindow),
                   DetectedWindow(windowID: 0, ownerName: "Screen", title: L("Full Screen"), frame: screenRect)]
    func makeCanvas(_ mode: CaptureMode = .area) -> (ScreenshotCanvasView, NSWindow) {
        let window = NSWindow(contentRect: screenRect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = ScreenshotCanvasView(frame: screenRect, screenImage: NSImage(cgImage: desktop, size: size), screenCGImage: desktop,
                                          detectedWindows: windows, mode: mode, settings: settings)
        window.contentView = canvas
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        window.makeFirstResponder(canvas)
        canvas.displayIfNeeded()
        return (canvas, window)
    }
    func send(_ type: NSEvent.EventType, _ point: NSPoint, to canvas: ScreenshotCanvasView) {
        let event = mouseEvent(type, point.x, point.y, window: canvas.window!)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: canvas.mouseMoved(with: event)
        }
    }
    func enter(_ button: NSView, _ inside: Bool) {
        let event = NSEvent.enterExitEvent(with: inside ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: button.window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        inside ? button.mouseEntered(with: event) : button.mouseExited(with: event)
    }
    defer { RecordingMotion.reduceMotionForTesting = nil }
    /// Displays as the app would: the view tree, then Core Animation's commit, where layer-backed subviews draw.
    func settle(_ canvas: ScreenshotCanvasView) {
        canvas.displayIfNeeded()
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }

    // The bars share the recording bar's look: its fill, border, 20 pt corners and a shadow on the layer.
    do {
        let (canvas, window) = makeCanvas()
        check(canvas.modeBar.cornerRadius == RecordingBarStyle.barRadius && canvas.modeBar.fillColor == RecSurfaceStyle.fill
              && canvas.modeBar.borderColor == RecordingBarStyle.border && canvas.modeBar.layer?.shadowPath != nil,
              "the mode bar has the recording bar's fill, border, 20 pt corners and layer shadow")
        check(canvas.toolbar.mainBar.cornerRadius == min(RecordingBarStyle.barRadius, OverlayToolbarView.mainBarHeight / 2)
              && canvas.toolbar.mainBar.fillColor == RecSurfaceStyle.fill && canvas.toolbar.mainBar.layer?.shadowPath != nil,
              "the annotation toolbar has the recording bar's look")
        let area = canvas.modeBar.descendant("overlay.mode.area", as: OverlayHUDButton.self)!
        check(abs(canvas.modeBar.highlight.frame.midX - area.frame.midX) < 0.5 && !canvas.modeBar.highlight.isHidden,
              "one highlight sits under the selected mode")
        window.close()
    }

    // Hovering from window to window morphs the highlight on its layers; the frozen screen never redraws.
    do {
        let (canvas, window) = makeCanvas()
        let frame = canvas.selectionFrameForTesting
        send(.mouseMoved, NSPoint(x: 600, y: 400), to: canvas)
        settle(canvas)
        let draws = canvas.drawsForTesting, loupeDraws = canvas.loupeViewForTesting.drawsForTesting, barDraws = canvas.modeBar.barDrawsForTesting
        check(frame.shape?.rect == appWindow && frame.shape?.isHighlight == true, "the frame highlights the window under the pointer")
        var followed = true
        for step in 0..<40 {
            // In and out of the window: the highlight switches between it and the whole screen.
            let point = NSPoint(x: step % 2 == 0 ? 120 + CGFloat(step) : 600 + CGFloat(step), y: 400)
            send(.mouseMoved, point, to: canvas)
            followed = followed && canvas.loupeViewForTesting.frame.origin == canvas.loupeRectForTesting.origin
            settle(canvas)
        }
        check(frame.shape?.rect == appWindow, "the highlight follows the pointer onto the window")
        check(followed && !canvas.loupeViewForTesting.isHidden, "the loupe follows the pointer")
        check(canvas.loupeViewForTesting.drawsForTesting > loupeDraws || canvas.loupeViewForTesting.needsDisplay,
              "the loupe redraws itself for the new pixels (\(canvas.loupeViewForTesting.drawsForTesting - loupeDraws) draws)")
        check(canvas.drawsForTesting == draws && canvas.modeBar.barDrawsForTesting == barDraws,
              "hovering across windows redraws neither the frozen screen nor the bars (\(canvas.drawsForTesting - draws) screen redraws)")
        // The counter does count: a marked screen redraws on display.
        canvas.needsDisplay = true
        settle(canvas)
        check(canvas.drawsForTesting > draws, "a marked overlay screen redraws on display")
        send(.mouseMoved, NSPoint(x: 100, y: 400), to: canvas)
        check(frame.isMorphing && frame.shape?.rect == screenRect, "leaving the window morphs the highlight out to the screen")
        RecordingMotion.reduceMotionForTesting = true
        send(.mouseMoved, NSPoint(x: 600, y: 400), to: canvas)
        check(!frame.isMorphing && frame.shape?.rect == appWindow, "Reduce Motion: the highlight changes with a fade, without morphing")
        RecordingMotion.reduceMotionForTesting = nil

        // Hovering a mode fades its fill on its own layer; the bar isn't redrawn.
        let windowMode = canvas.modeBar.descendant("overlay.mode.window", as: OverlayHUDButton.self)!
        settle(canvas)
        enter(windowMode, true)
        check(windowMode.hovering && windowMode.layer?.animation(forKey: kCATransition) != nil, "hovering a mode fades its fill in on its own layer")
        check(!canvas.modeBar.needsDisplay && !canvas.needsDisplay,
              "hovering a mode redraws neither the bar (\(canvas.modeBar.needsDisplay)) nor the screen (\(canvas.needsDisplay))")
        enter(windowMode, false)
        windowMode.animatePressForTesting(true)
        check(windowMode.isPressScaledForTesting, "a pressed button scales down")
        windowMode.animatePressForTesting(false)
        RecordingMotion.reduceMotionForTesting = true
        windowMode.animatePressForTesting(true)
        check(!windowMode.isPressScaledForTesting, "Reduce Motion: a press doesn't scale")
        windowMode.animatePressForTesting(false)
        RecordingMotion.reduceMotionForTesting = nil

        // Switching mode slides the one highlight over.
        canvas.switchMode(.window)
        check(canvas.modeBar.highlight.isSliding && canvas.modeBar.highlight.frame == windowMode.frame, "the selected highlight slides to the new mode")
        RecordingMotion.reduceMotionForTesting = true
        canvas.switchMode(.area)
        check(!canvas.modeBar.highlight.isSliding, "Reduce Motion: the highlight moves without sliding")
        RecordingMotion.reduceMotionForTesting = nil
        window.close()
    }

    // Dragging a selection only moves layers: no screen redraw, the size chip follows, and it stays well under a frame.
    do {
        let (canvas, window) = makeCanvas()
        send(.mouseMoved, NSPoint(x: 100, y: 700), to: canvas)
        canvas.displayIfNeeded()
        send(.leftMouseDown, NSPoint(x: 100, y: 700), to: canvas)
        settle(canvas)
        let draws = canvas.drawsForTesting
        let start = CACurrentMediaTime()
        let steps = 120
        for step in 1...steps {
            send(.leftMouseDragged, NSPoint(x: 100 + CGFloat(step) * 6, y: 700 - CGFloat(step) * 4), to: canvas)
            canvas.displayIfNeeded()
        }
        let perEvent = (CACurrentMediaTime() - start) / Double(steps) * 1000
        settle(canvas)
        let frame = canvas.selectionFrameForTesting
        check(frame.shape?.rect == canvas.selectionRect && frame.shape?.handles == true && frame.shape?.isHighlight == false,
              "the frame and handles follow the selection being drawn")
        check(canvas.drawsForTesting == draws, "drawing a selection redraws no part of the frozen screen (\(canvas.drawsForTesting - draws) redraws)")
        check(!canvas.sizeChipForTesting.isHidden && canvas.sizeChipForTesting.content.detail.contains("\(Int(canvas.selectionRect.width * 2))"),
              "the size chip shows the selection's pixel size as it is drawn")
        check(perEvent < 8, "a drag event with its display takes under 8 ms (\(String(format: "%.2f", perEvent)) ms)")
        print("PERF: overlay selection drag \(String(format: "%.2f", perEvent)) ms per event")
        send(.leftMouseUp, NSPoint(x: 820, y: 220), to: canvas)
        check(canvas.isSelectionLocked && !canvas.toolbar.isHidden, "the toolbar shows by the new selection")
        check(canvas.toolbar.layer?.animation(forKey: "rec.appear.opacity") != nil && canvas.toolbar.layer?.animation(forKey: "rec.appear.transform") != nil,
              "the toolbar grows and fades in by the selection")
        settle(canvas)
        let lockedDraws = canvas.drawsForTesting
        // Moving the locked, empty selection: the frame moves, the screen stays.
        let middle = NSPoint(x: canvas.selectionRect.midX, y: canvas.selectionRect.midY)
        send(.leftMouseDown, middle, to: canvas)
        for step in 1...30 {
            send(.leftMouseDragged, NSPoint(x: middle.x - CGFloat(step) * 3, y: middle.y + CGFloat(step)), to: canvas)
            settle(canvas)
        }
        check(canvas.drawsForTesting == lockedDraws && frame.shape?.rect == canvas.selectionRect,
              "moving a selection moves only its frame (\(canvas.drawsForTesting - lockedDraws) screen redraws)")
        RecordingMotion.reduceMotionForTesting = true
        send(.leftMouseUp, NSPoint(x: middle.x - 90, y: middle.y + 30), to: canvas)
        check(!canvas.toolbar.isHidden && canvas.toolbar.layer?.animation(forKey: "rec.appear.transform") == nil,
              "Reduce Motion: the toolbar only fades in")
        RecordingMotion.reduceMotionForTesting = nil
        // Another tool's style options cross-fade in place.
        canvas.toolbar.selectTool(.rectangle)
        canvas.toolbar.selectTool(.text)
        check(canvas.toolbar.styleBar.layer?.animation(forKey: kCATransition) != nil, "switching tools cross-fades the style options")
        window.close()
    }

    // Shape layers draw at the display's scale; the recording bar's choices read as radio buttons and switches.
    do {
        let (canvas, window) = makeCanvas()
        let scale = window.backingScaleFactor
        check(canvas.selectionFrameForTesting.dim.contentsScale == scale && canvas.selectionFrameForTesting.border.contentsScale == scale,
              "the overlay's frame layers draw at the display's scale (\(scale))")
        let recordingFrame = RecordingSelectionFrame(frame: canvas.bounds)
        canvas.addSubview(recordingFrame)
        check(recordingFrame.ring.contentsScale == scale && recordingFrame.dim.contentsScale == scale,
              "the recording frame's layers draw at the display's scale")
        recordingFrame.removeFromSuperview()
        window.close()
        let tile = RecordingBarButton(style: .tile, symbol: "display", text: "Display", label: "Record the Full Screen", identifier: "t.tile")
        let toggle = RecordingBarButton(style: .toggle, symbol: "speaker.wave.2.fill", label: "Record System Sound", identifier: "t.toggle")
        check(tile.accessibilityRole() == .radioButton && (tile.accessibilityValue() as? Bool) == false, "a target tile reads as an unselected radio button")
        tile.isOn = true
        tile.isOn = true
        check((tile.accessibilityValue() as? Bool) == true, "a chosen tile reads as selected, even when chosen again")
        check(toggle.accessibilityRole() == .checkBox, "the system sound toggle reads as a checkbox")
    }

    // The recording bar and its options popover from the keyboard: Tab stops, arrows in groups, Space, Esc back to the options button.
    do {
        var options = RecordingOptions()
        options.microphoneID = nil
        options.framesPerSecond = 30
        let barSize = NSSize(width: 1440, height: 900)
        let view = RecordingSelectionView(frame: NSRect(origin: .zero, size: barSize), screenFrame: NSRect(origin: .zero, size: barSize), displayID: 0,
                                          backingScale: 2, windows: [], options: options, keystrokesAllowed: true)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        let bar = view.setupBar
        func press(_ code: UInt16, _ chars: String, shift: Bool = false) {
            view.keyDown(with: keyEvent(chars, code: code, window: window, modifiers: shift ? [.shift] : []))
        }
        func focused() -> String? { bar.focusedButton?.identifier?.rawValue }
        let ring = { view.descendant("rec.focusRing", as: NSView.self) }
        press(48, "\t")
        check(focused() == "rec.setup.cancel" && ring() != nil, "Tab puts a focus ring on the bar's first control")
        if let ring = ring(), let button = bar.focusedButton {
            check(ring.frame == view.convert(button.bounds, from: button) && view.subviews.last === ring, "the ring sits on the focused control, above the bar")
        }
        press(48, "\t")
        check(focused() == "rec.setup.target.window", "the next stop is the target group, on its chosen tile")
        press(124, "")
        check(view.targetKind == .area && focused() == "rec.setup.target.area", "an arrow chooses the next target")
        press(48, "\t", shift: true)
        check(focused() == "rec.setup.cancel", "Shift-Tab goes back")
        for _ in 0..<12 where focused() != "rec.setup.options" { press(48, "\t") }
        check(focused() == "rec.setup.options", "Tab reaches the options button")
        press(49, " ")
        check(bar.optionsPopover != nil && focused() == "rec.menu.fps.30", "Space opens the options and focuses its frame rate")
        press(124, "")
        check(bar.options.framesPerSecond == 60 && focused() == "rec.menu.fps.60", "an arrow changes the frame rate")
        press(48, "\t"); press(48, "\t")
        let clicks = bar.options.showsClicks
        check(focused() == "rec.setup.clicks", "Tab moves through the countdown to the switches")
        press(49, " ")
        check(bar.options.showsClicks != clicks, "Space toggles a switch")
        press(53, "\u{1b}")
        check(bar.optionsPopover == nil && focused() == "rec.setup.options" && ring() != nil, "Esc closes the options and returns focus to their button")
        press(36, "\r")
        check(bar.optionsPopover != nil, "Return presses the focused button")
        bar.closeMenu()
        check(focused() == "rec.setup.options", "closing the options returns focus to their button")
        bar.tearDown()
        window.close()
    }

    // Each language's mode bar fits a 1280-point display, and the bars open with a short rise.
    for code in ["en", "ja", "zh-Hans", "zh-Hant"] {
        withLanguage(code) {
            let (canvas, window) = makeCanvas()
            check(canvas.modeBar.frame.width <= size.width - 32 && canvas.modeBar.frame.minX >= 16,
                  "the \(code) mode bar fits a 1280-point display (\(canvas.modeBar.frame.width) pt)")
            let clipped = canvas.modeBar.subviews.compactMap { $0 as? OverlayHUDButton }
                .filter { !$0.isHidden && $0.frame.width + 0.5 < $0.intrinsicContentSize.width }
            check(clipped.isEmpty, "no \(code) mode button is narrower than its label")
            let phone = canvas.modeBar.phoneButton!
            let recordScreen = canvas.modeBar.subviews.first { $0.identifier?.rawValue == "overlay.mode.recordScreen" }
            check(!phone.isHidden && phone.frame.minX >= (recordScreen?.frame.maxX ?? .infinity)
                  && phone.frame.maxX < canvas.modeBar.delayButton.frame.minX,
                  "the \(code) mode bar shows Phone after the record buttons (\(phone.frame.width) pt)")
            canvas.animateChromeIn()
            check(canvas.modeBar.layer?.animation(forKey: "rec.appear.transform") != nil, "the \(code) bars rise in as the overlay opens")
            window.close()
        }
    }
}

/// The other screenshot-time surfaces: pins, the Record Steps and scrolling-capture HUDs, the OCR window and the
/// pixel inspector share the recording bar's look and motion, and hovering or dragging redraws only what changes.
private func runSurfaceMotionChecks() throws {
    // Reduce Transparency: the delay menu's popover goes opaque like the recording bar's.
    let delayMenu = OverlayDelayMenu(current: 0)
    func delayAlpha() -> CGFloat {
        var alpha: CGFloat = -1
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { alpha = delayMenu.fillColor.usingColorSpace(.sRGB)?.alphaComponent ?? -1 }
        return alpha
    }
    Theme.reduceTransparencyForTesting = false
    let seeThroughDelay = delayAlpha()
    Theme.reduceTransparencyForTesting = true
    let opaqueDelay = delayAlpha()
    Theme.reduceTransparencyForTesting = nil
    check(seeThroughDelay > 0.8 && seeThroughDelay < 1 && opaqueDelay == 1,
          "the delay menu is opaque with Reduce Transparency (\(seeThroughDelay) → \(opaqueDelay))")
    defer { RecordingMotion.reduceMotionForTesting = nil }
    func settle() {
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
    }

    // Pins grow in, hover shows a ring without redrawing the image, and the toolbar fades out.
    do {
        let manager = PinManager.shared
        let image = NSImage(cgImage: testImage(width: 480, height: 320), size: NSSize(width: 240, height: 160))
        RecordingMotion.reduceMotionForTesting = false
        let pin = manager.pin(image: image, screenRect: NSRect(x: 300, y: 300, width: 240, height: 160))
        let layer = pin.window?.contentView?.layer
        check(layer?.animation(forKey: "rec.appear.opacity") != nil && layer?.animation(forKey: "rec.appear.transform") != nil,
              "a new pin fades and grows in")
        pin.window?.contentView?.displayIfNeeded()
        settle()
        let draws = pin.pinDrawsForTesting
        pin.setHoveredForTesting(true)
        pin.window?.contentView?.displayIfNeeded()
        settle()
        check(pin.isHoverRingShownForTesting && pin.pinDrawsForTesting == draws,
              "hovering a pin shows its ring without drawing the image again (\(draws) → \(pin.pinDrawsForTesting))")
        pin.setHoveredForTesting(false)
        check(!pin.isHoverRingShownForTesting, "the hover ring goes when the pointer leaves")

        pin.showToolbarForTesting()
        let toolbar = pin.toolbarWindowForTesting
        check(toolbar?.contentView?.layer?.animation(forKey: "rec.appear.opacity") != nil, "the pin toolbar fades in")
        toolbar?.contentView?.layoutSubtreeIfNeeded()
        toolbar?.contentView?.displayIfNeeded()
        check(toolbar?.contentView?.layer?.cornerRadius == 14 && toolbar?.contentView?.layer?.borderWidth == 1,
              "the pin toolbar has the recording bar's border and rounder corners")
        pin.hideToolbarForTesting(animated: true)
        check(pin.toolbarVisibleForTesting, "the pin toolbar fades out rather than vanishing")
        pin.showToolbarForTesting()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        check(pin.toolbarVisibleForTesting && abs((toolbar?.alphaValue ?? 0) - 1) < 0.01, "pointing at a pin again keeps its fading toolbar")
        pin.hideToolbarForTesting(animated: true)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        check(!pin.toolbarVisibleForTesting && abs((toolbar?.alphaValue ?? 0) - 1) < 0.01, "the faded toolbar is gone, ready to show again")

        // Moving a pin lays nothing out and only moves the toolbar along.
        pin.showToolbarForTesting()
        let before = toolbar?.frame
        pin.nudge(dx: 10, dy: 0)
        check(toolbar.map { abs($0.frame.minX - (before?.minX ?? 0) - 10) < 0.5 && $0.frame.size == before?.size } == true,
              "the toolbar follows a moved pin at its size")

        pin.dismiss()
        check(manager.controllers.contains { $0 === pin }, "a pin closed from its controls fades out first")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        check(!manager.controllers.contains { $0 === pin }, "then it closes")

        RecordingMotion.reduceMotionForTesting = true
        let still = manager.pin(image: image, screenRect: NSRect(x: 300, y: 300, width: 240, height: 160))
        let stillLayer = still.window?.contentView?.layer
        check(stillLayer?.animation(forKey: "rec.appear.opacity") != nil && stillLayer?.animation(forKey: "rec.appear.transform") == nil,
              "with Reduce Motion a pin only fades in")
        still.closePin()
        RecordingMotion.reduceMotionForTesting = nil
    }

    // Record Steps: the recording bar's surface, no measuring on each tick, and the capsule comes down.
    do {
        RecordingMotion.reduceMotionForTesting = false
        let hud = StepRecorderHUD()
        let surface = hud.capsule.contentView as? RecHUDSurface
        check(surface?.fill == RecSurfaceStyle.fill && surface?.border == RecordingBarStyle.border, "the steps HUD has the recording bar's surface")
        hud.update(elapsed: 1, steps: 2, paused: false, saving: 0)
        let resizes = hud.capsuleResizesForTesting
        for second in 2...5 { hud.update(elapsed: TimeInterval(second), steps: 2, paused: false, saving: 0) }
        check(hud.capsuleResizesForTesting == resizes, "the steps HUD isn't resized as its timer ticks")
        hud.show()
        check(hud.capsule.contentView?.layer?.animation(forKey: "rec.appear.transform") != nil, "the steps HUD comes down as it shows")
        hud.hide()

        // Pill buttons: hover cross-fades this button only; a press scales unless Reduce Motion is on.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 80), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let button = RecPillButton("Cancel", kind: .plain)
        button.frame = NSRect(x: 20, y: 20, width: 100, height: 32)
        window.contentView?.addSubview(button)
        window.orderFront(nil)
        button.setHoveringForTesting(true)
        check(button.isHoveringForTesting && button.layer?.animation(forKey: "transition") != nil, "a HUD pill cross-fades its hover")
        animatePressScale(button, pressed: true)
        check(!CATransform3DIsIdentity(button.layer?.transform ?? CATransform3DIdentity), "a pressed HUD pill scales down")
        animatePressScale(button, pressed: false)
        RecordingMotion.reduceMotionForTesting = true
        animatePressScale(button, pressed: true)
        check(CATransform3DIsIdentity(button.layer?.transform ?? CATransform3DIdentity), "with Reduce Motion a pressed pill doesn't scale")
        animatePressScale(button, pressed: false)
        RecordingMotion.reduceMotionForTesting = nil
        window.close()
    }

    // Scrolling capture: the mask over the display redraws only when what it shows changes.
    do {
        let mask = ScrollMaskView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        mask.update(hint: .addFrame, problem: false, header: 0, footer: 0, pixelScale: 2)
        let redraws = mask.redrawsForTesting
        for _ in 0..<5 { mask.update(hint: .addFrame, problem: false, header: 0, footer: 0, pixelScale: 2) }
        check(mask.redrawsForTesting == redraws, "the scrolling-capture mask isn't redrawn for every frame stitched")
        mask.update(hint: .scrolling, problem: false, header: 0, footer: 0, pixelScale: 2)
        check(mask.redrawsForTesting == redraws + 1, "a new hint redraws it")
        check(ScrollHUDRootView().fill == RecSurfaceStyle.popoverFill, "the scrolling-capture HUD has the recording bar's surface")
    }

    // OCR: hovering a block redraws that block, not the screenshot.
    do {
        let ocr = OCRWindowController()
        ocr.window?.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        ocr.showForTesting(image: NSImage(cgImage: testImage(), size: NSSize(width: 600, height: 400)),
                           result: CaptureRecognitionResult(blocks: [RecognizedBlock(text: "Launch", box: CGRect(x: 0.1, y: 0.7, width: 0.4, height: 0.1),
                                                                                     lines: ["Launch"])], codes: []),
                           title: "Motion")
        ocr.window?.orderFront(nil)
        ocr.window?.contentView?.layoutSubtreeIfNeeded()
        let canvas = ocr.canvasForTesting
        canvas.hoverForTesting(0)
        canvas.hoverForTesting(nil)
        let dirty = canvas.hoverInvalidationsForTesting
        check(dirty.count == 2 && dirty.allSatisfy { $0.width * $0.height < canvas.bounds.width * canvas.bounds.height / 4 },
              "hovering an OCR block redraws only that block (\(dirty))")
        ocr.close()
    }

    // Pixel inspector: a measurement being dragged redraws around it, and the mode switch cross-fades.
    do {
        let inspector = PixelInspectorWindow(image: testImage(width: 1200, height: 900), title: "Motion")
        inspector.window?.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        inspector.showWindow(nil)
        inspector.window?.contentView?.layoutSubtreeIfNeeded()
        let canvas = inspector.canvas
        let window = inspector.window!
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            let location = canvas.convert(point, to: nil)
            return mouseEvent(type, location.x, location.y, window: window)
        }
        canvas.mouseDown(with: event(.leftMouseDown, NSPoint(x: 100, y: 100)))
        canvas.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: 160, y: 100)))
        canvas.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: 180, y: 100)))
        let dirty = canvas.dragInvalidationsForTesting
        canvas.mouseUp(with: event(.leftMouseUp, NSPoint(x: 180, y: 100)))
        check(!dirty.isEmpty && dirty.allSatisfy { $0.width * $0.height < canvas.bounds.width * canvas.bounds.height / 2 },
              "dragging a measurement redraws around it, not the screenshot (\(dirty.map(\.size)))")
        let color = window.contentView?.descendant("inspector.mode.color", as: NSButton.self)
        color?.performClick(nil)
        check(color?.layer?.animation(forKey: "transition") != nil, "the inspector's mode switch cross-fades")
        inspector.close()
    }
}

/// A window that reports a 2x backing scale, so a 1x test Mac can check what a Retina display gets.
private final class Retina2xWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}

/// At a 2x backing scale the bars, the toolbar and the selection frames are Retina-sharp: every layer we make draws
/// at 2x (no 1x bitmap scaled up), and the surfaces drawn into a 2x bitmap have hairline-sharp edges.
private func runRetinaChecks(settings: AppSettings) throws {
    func host(_ content: NSView) -> NSWindow {
        let window = Retina2xWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: content.frame.size),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        // What AppKit tells every view when its window moves to a Retina display.
        func notify(_ view: NSView) { view.viewDidChangeBackingProperties(); view.subviews.forEach(notify) }
        notify(content)
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        CATransaction.flush()
        return window
    }
    /// Layers we make ourselves (shapes, icons, rings, highlights with contents) below `view` that would be 1x.
    var inspectedLayers = 0
    func lowResolutionLayers(in view: NSView) -> [String] {
        var problems: [String] = []
        func visit(_ layer: CALayer, _ path: String) {
            let viewLayer = layer.delegate is NSView
            if !viewLayer, layer is CAShapeLayer || layer is CATextLayer || layer.contents != nil {
                inspectedLayers += 1
                if layer.contentsScale < 2 { problems.append("\(path) \(type(of: layer)) at \(layer.contentsScale)x") }
                if let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID, layer.contentsGravity == .resize,
                   layer.bounds.width >= 4, CGFloat((contents as! CGImage).width) < layer.bounds.width * 2 - 1 {
                    problems.append("\(path) image \((contents as! CGImage).width) px for \(layer.bounds.width) pt")
                }
            }
            for (index, sublayer) in (layer.sublayers ?? []).enumerated() { visit(sublayer, path + "/\(index)") }
        }
        if let layer = view.layer { visit(layer, view.identifier?.rawValue ?? String(describing: type(of: view))) }
        for subview in view.subviews where subview.layer?.superlayer !== view.layer || view.layer == nil {
            problems += lowResolutionLayers(in: subview)
        }
        return problems
    }
    /// How many device pixels the view's left edge takes to go from clear to its fill, drawn into a 2x bitmap.
    func edgeWidth(of view: NSView) -> Int {
        let width = Int(view.bounds.width * 2), height = Int(view.bounds.height * 2)
        guard width > 40, height > 4, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                                 bytesPerRow: 0, bitsPerPixel: 0) else { return .max }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let row = height / 2
        let alphas = (0..<min(width, 60)).map { rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0 }
        guard let first = alphas.firstIndex(where: { $0 > 0.03 }), first + 12 < alphas.count else { return .max }
        let plateau = alphas[(first + 6)...(first + 12)].max() ?? 1
        guard plateau > 0.2, let full = alphas[first...].firstIndex(where: { $0 >= plateau * 0.95 }) else { return .max }
        return full - first + 1
    }

    // The screenshot overlay: mode bar, toolbar and selection frame.
    do {
        let size = NSSize(width: 1280, height: 800)
        let desktop = testImage(width: 1280, height: 800)
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                          screenCGImage: desktop, detectedWindows: [], mode: .area, settings: settings)
        let window = host(canvas)
        window.orderFrontRegardless()
        defer { window.close() }
        // The mode bar shows until a selection is made.
        let modeEdge = edgeWidth(of: canvas.modeBar)
        check(modeEdge <= 2, "the mode bar's edge is sharp at 2x (\(modeEdge) px, hidden \(canvas.modeBar.isHiddenOrHasHiddenAncestor))")
        for (type, point) in [(NSEvent.EventType.leftMouseDown, NSPoint(x: 300, y: 300)), (.leftMouseDragged, NSPoint(x: 700, y: 560)),
                              (.leftMouseUp, NSPoint(x: 700, y: 560))] {
            let event = mouseEvent(type, point.x, point.y, window: window)
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        func notify(_ view: NSView) { view.viewDidChangeBackingProperties(); view.subviews.forEach(notify) }
        notify(canvas)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayIfNeeded()
        CATransaction.flush()
        let frame = canvas.selectionFrameForTesting
        check([frame.dim, frame.border, frame.handleSquares].allSatisfy { $0.contentsScale == 2 }, "the overlay's selection frame layers draw at 2x on Retina")
        inspectedLayers = 0
        let problems = lowResolutionLayers(in: canvas)
        check(problems.isEmpty && inspectedLayers > 0,
              "every layer of the screenshot overlay draws at 2x on Retina (\(inspectedLayers) layers) \(problems.prefix(6))")
        let toolbarEdge = edgeWidth(of: canvas.toolbar.mainBar)
        check(toolbarEdge <= 2, "the toolbar's edge is sharp at 2x (\(toolbarEdge) px)")

        let recordingFrame = RecordingSelectionFrame(frame: canvas.bounds)
        canvas.addSubview(recordingFrame)
        notify(recordingFrame)
        check([recordingFrame.dim, recordingFrame.ring].allSatisfy { $0.contentsScale == 2 } && lowResolutionLayers(in: recordingFrame).isEmpty,
              "the recording selection frame's layers draw at 2x on Retina")
        recordingFrame.removeFromSuperview()
    }

    // The recording setup bar.
    do {
        let bar = RecordingSetupBar(options: RecordingOptions(), keystrokesAllowed: true)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: bar.frame.width + 40, height: bar.frame.height + 40))
        holder.wantsLayer = true
        holder.addSubview(bar)
        bar.setFrameOrigin(NSPoint(x: 20, y: 20))
        let window = host(holder)
        window.orderFrontRegardless()
        defer { window.close() }
        inspectedLayers = 0
        let problems = lowResolutionLayers(in: bar)
        check(problems.isEmpty && inspectedLayers > 0, "every layer of the recording bar draws at 2x on Retina (\(inspectedLayers) layers) \(problems.prefix(6))")
        let edge = edgeWidth(of: bar)
        check(edge <= 2, "the recording bar's edge is sharp at 2x (\(edge) px)")
    }
}
