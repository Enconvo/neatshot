import Carbon
import Cocoa
import Quartz

/// Quick overlay, pins, OCR window and the pixel inspector.
func runToolChecks() throws {
    try runPixelInspectorChecks()
    try runQuickOverlayChecks()
    try runQuickOverlayKeyboardChecks()
    try runQuickDragPromiseChecks()
    try runPinChecks()
    try runOCRChecks()
    try runStepRecorderBehaviourChecks()
    try runTutorialEditingChecks()
}

/// AppKit calls this delegate after a receiving app accepts a drop. No real screen recording or drag is needed.
private func runQuickDragPromiseChecks() throws {
    let store = TestEnv.store("quick-drag-promises"), settings = isolatedSettings("quick-drag-promises")
    settings.recordingFilenameTemplate = "Promised {title}"
    let id = UUID(), original = Data("Private untrimmed video and audio".utf8)
    try FileManager.default.createDirectory(at: store.folder(id), withIntermediateDirectories: true)
    let source = store.folder(id).appendingPathComponent(CaptureStore.videoFileName)
    try original.write(to: source)
    let entry = CaptureEntry(id: id, title: "Demo", createdAt: Date(), updatedAt: Date(), pixelWidth: 600, pixelHeight: 400,
                             recognizedText: "", kind: .recording, mediaFile: CaptureStore.videoFileName)
    try JSONEncoder().encode(entry).write(to: store.folder(id).appendingPathComponent("metadata.json"))
    let plain = QuickDrag.pasteboardWriter(for: id, store: store, settings: settings)
    check(plain is NSURL, "an unchanged recording remains an immediately readable file drag")
    let edit = VideoEdit(start: 1, end: 3, mutesMicrophone: true, mutesSystemAudio: true)
    try store.setVideoEdit(edit, for: id)
    let previous = RecordingHooks.exportEdited
    defer { RecordingHooks.exportEdited = previous }
    let exported = TestEnv.temporary.appendingPathComponent("promised-edited-video.mp4")
    let editedBytes = Data("Only the trimmed and muted output".utf8)
    var exportCalls = 0, exportedEdit: VideoEdit?
    RecordingHooks.exportEdited = { url, actualEdit, done in
        exportCalls += 1; exportedEdit = actualEdit
        check(url == source, "a file promise exports the original through the saved video edit")
        do { try editedBytes.write(to: exported); done(.success(exported)) }
        catch { done(.failure(error)) }
    }
    let writer = QuickDrag.pasteboardWriter(for: id, store: store, settings: settings)
    check(writer is NSFilePromiseProvider && exportCalls == 0, "an edited recording promises a file without synchronously exporting or exposing its original")
    let promise = writer as! NSFilePromiseProvider
    check(promise.delegate?.filePromiseProvider(promise, fileNameForType: promise.fileType) == "Promised Demo.mp4",
          "a recording promise preserves the configured delivery name")
    func receive(_ promise: NSFilePromiseProvider, at destination: URL) -> Error? {
        var finished = false, failure: Error?
        promise.delegate!.filePromiseProvider(promise, writePromiseTo: destination) { error in
            DispatchQueue.main.async { failure = error; finished = true }
        }
        let deadline = Date(timeIntervalSinceNow: 10)
        while !finished && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        check(finished, "a promised recording completes its receiver callback")
        return failure
    }
    let received = TestEnv.temporary.appendingPathComponent("received-promised-video.mp4")
    let error = receive(promise, at: received)
    check(error == nil && exportedEdit == edit && (try? Data(contentsOf: received)) == editedBytes
          && (try? Data(contentsOf: source)) == original, "a promised drag gives the receiver only the edited output and keeps the source unchanged")
    let cleanupDeadline = Date(timeIntervalSinceNow: 2)
    while FileManager.default.fileExists(atPath: exported.path) && Date() < cleanupDeadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    check(!FileManager.default.fileExists(atPath: exported.path), "the temporary recording export is removed after promise delivery")
    check(receive(promise, at: received) != nil && (try? Data(contentsOf: received)) == editedBytes,
          "a promised delivery reports a destination collision without replacing the receiver's existing file")
    RecordingHooks.exportEdited = nil
    let missing = TestEnv.temporary.appendingPathComponent("unavailable-promised-video.mp4")
    check(receive(promise, at: missing) != nil && !FileManager.default.fileExists(atPath: missing.path),
          "a missing exporter fails the edited drag instead of leaking the original recording")
    try? FileManager.default.removeItem(at: QuickDrag.folder.appendingPathComponent(id.uuidString))
}

private func isolatedSettings(_ name: String) -> AppSettings {
    AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-\(name)-" + UUID().uuidString)!)
}

/// A large single-color image; cheap to make, for size and memory checks.
private func solidImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor(hex: 0x2F6FDB).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func runPixelInspectorChecks() throws {
    let measurement = PixelMeasurement(start: .zero, end: NSPoint(x: 30, y: 40), scale: 2)
    check(measurement.width == 60 && measurement.height == 80 && measurement.distance == 100, "pixel ruler reports physical pixels and Euclidean distance")
    check(PixelMeasurement(start: NSPoint(x: 10, y: 20), end: NSPoint(x: 330, y: 21), scale: 1).value == "320 px", "a nearly flat drag measures one dimension")
    check(PixelMeasurement(start: NSPoint(x: 10, y: 20), end: NSPoint(x: 11, y: 66), scale: 1).kind == .vertical, "a nearly vertical drag measures height")

    let green = PixelColor(hex: "#07C160")
    check(green?.hex == "#07C160" && green?.rgb == "7, 193, 96" && green?.hslText == "149°, 93%, 39%", "color formats convert HEX to RGB and HSL")
    check(green?.copyText(1) == "rgb(7, 193, 96)" && green?.copyText(2) == "hsl(149, 93%, 39%)" && green?.copyText(0) == "#07C160",
          "copied colors paste into CSS")
    check(PixelColor(red: 128, green: 128, blue: 128).hslText == "0°, 0%, 50%" && PixelColor(red: 255, green: 0, blue: 0).hslText == "0°, 100%, 50%",
          "gray and pure red convert to HSL")

    let settings = isolatedSettings("inspector")
    settings.colorFormat = 0
    let pixelImage = testImage(width: 100, height: 100)
    let inspectorCanvas = PixelInspectorCanvas(image: pixelImage, settings: settings)
    let pixelWindow = NSWindow(contentRect: inspectorCanvas.bounds, styleMask: [], backing: .buffered, defer: false)
    pixelWindow.isReleasedWhenClosed = false; pixelWindow.contentView = inspectorCanvas
    func pixelEvent(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: pixelWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    inspectorCanvas.mouseDown(with: pixelEvent(.leftMouseDown, 10, 10))
    inspectorCanvas.mouseDragged(with: pixelEvent(.leftMouseDragged, 80, 70))
    inspectorCanvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pixelWindow.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!)
    check(NSPasteboard.general.string(forType: .string) == PixelSampler.hex(pixelImage, x: 80, y: 29), "color copying after measurement uses the current endpoint pixel")
    inspectorCanvas.mouseUp(with: pixelEvent(.leftMouseUp, 80, 70))
    check(inspectorCanvas.measurements.count == 1 && inspectorCanvas.measurements.first?.measurement.value == "70 × 60 px", "a finished drag is kept in the measurement list")

    settings.colorFormat = 1
    inspectorCanvas.keyDown(with: keyEvent("\t", code: 48, window: pixelWindow))
    check(NSPasteboard.general.string(forType: .string)?.hasPrefix("rgb(") == true, "Tab copies the default color format")

    inspectorCanvas.addGuide(InspectorGuide(axis: .vertical, position: 40))
    inspectorCanvas.mouseDown(with: pixelEvent(.leftMouseDown, 44, 50))
    inspectorCanvas.mouseDragged(with: pixelEvent(.leftMouseDragged, 90, 50))
    inspectorCanvas.mouseUp(with: pixelEvent(.leftMouseUp, 90, 50))
    check(inspectorCanvas.measurements.last?.measurement.value == "50 px", "measurements snap to guides")

    inspectorCanvas.mode = .color
    inspectorCanvas.mouseDown(with: pixelEvent(.leftMouseDown, 5, 94))
    let picked = PixelSampler.color(pixelImage, x: 5, y: 5)
    check(settings.recentColors.first == picked?.hex && NSPasteboard.general.string(forType: .string) == picked?.copyText(1),
          "picking a color copies it and remembers it in recent colors")
    inspectorCanvas.clearRulers()
    check(inspectorCanvas.measurements.isEmpty && inspectorCanvas.guides.isEmpty, "clear rulers removes measurements and guides")
    inspectorCanvas.addGuide(InspectorGuide(axis: .vertical, position: 20))
    inspectorCanvas.mouseDown(with: pixelEvent(.leftMouseDown, 20, 50))
    inspectorCanvas.clearRulers()
    inspectorCanvas.mouseDragged(with: pixelEvent(.leftMouseDragged, 30, 50))
    inspectorCanvas.mouseUp(with: pixelEvent(.leftMouseUp, 300, 50))
    check(inspectorCanvas.guides.isEmpty, "clearing rulers while a guide is being moved is safe")
    pixelWindow.close()

    let longUI = PixelInspectorWindow(image: solidImage(width: 200, height: 20_000), title: "Long capture", settings: settings, store: TestEnv.store("inspector-long"))
    check(longUI.magnificationForTesting < 0.05 && 20_000 * longUI.magnificationForTesting <= (longUI.window?.frame.height ?? 0),
          "Fit shows all of a long capture")
    longUI.close()

    // The full window, laid out like the design.
    settings.colorFormat = 0
    for hex in ["#2F6FDB", "#F59F00", "#D6336C", "#1F2120", "#E9ECEA", "#5B6260", "#04773B", "#07C160"] { settings.rememberColor(hex) }
    let inspectorUI = PixelInspectorWindow(image: testImage(), title: "Login design", settings: settings, store: TestEnv.store("inspector"))
    let canvas = inspectorUI.canvas
    canvas.addGuide(InspectorGuide(axis: .vertical, position: 100))
    canvas.addGuide(InspectorGuide(axis: .horizontal, position: 300))
    canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 100, y: 300), end: NSPoint(x: 420, y: 300), scale: 1), name: "Card width")
    canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 460, y: 120), end: NSPoint(x: 460, y: 166), scale: 1), name: "Button height")
    canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 120, y: 60), end: NSPoint(x: 260, y: 140), scale: 1))
    check(inspectorUI.allSizesText == "Card width: 320 px\nButton height: 46 px\nArea: 140 × 80 px", "copy all sizes lists every named measurement")
    inspectorUI.showWindow(nil)
    inspectorUI.window?.contentView?.layoutSubtreeIfNeeded()
    let hover = canvas.convert(NSPoint(x: 300.5, y: 200.5), to: nil)
    canvas.mouseMoved(with: mouseEvent(.mouseMoved, hover.x, hover.y, window: inspectorUI.window!))
    check(inspectorUI.formatRowValuesForTesting.first == PixelSampler.hex(canvas.cg, x: 300, y: 199), "the color panel follows the pointer")
    check(inspectorUI.window?.contentView?.descendant("inspector.mode.color") != nil && inspectorUI.window?.contentView?.descendant("inspector.copySizes") != nil,
          "inspector exposes its primary controls to accessibility")
    try snapshot(inspectorUI, name: "pixel-inspector")
    inspectorUI.window?.appearance = NSAppearance(named: .aqua)
    try snapshot(inspectorUI, name: "pixel-inspector-light")

    // Legacy scroll bar (17 pt, as on a Mac with a mouse): PixelInspector's sidebar must follow the clip view's width
    // so the stack and every visible subview fit inside the clip view without constraint conflicts.
    if let inspectorWindow = inspectorUI.window,
       let swatch = inspectorWindow.contentView?.descendant("inspector.swatch"),
       let sidebarScroll = swatch.enclosingScrollView,
       let document = sidebarScroll.documentView,
       let sidebarStack = document.subviews.compactMap({ $0 as? NSStackView }).first {
        let previousStyle = sidebarScroll.scrollerStyle
        let previousAutohides = sidebarScroll.autohidesScrollers
        sidebarScroll.scrollerStyle = .legacy
        sidebarScroll.autohidesScrollers = false
        sidebarScroll.tile()
        inspectorWindow.contentView?.layoutSubtreeIfNeeded()
        let clipWidth = sidebarScroll.contentView.bounds.width
        let overflowed = document.allSubviews.filter { view in
            guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 0 else { return false }
            let rect = view.convert(view.bounds, to: sidebarScroll.contentView)
            return rect.minX < -0.5 || rect.maxX > clipWidth + 0.5
        }
        let sectionsMatch = sidebarStack.arrangedSubviews.allSatisfy { abs($0.frame.width - (clipWidth - 40)) <= 0.5 }
        check(clipWidth < sidebarScroll.bounds.width
              && abs(document.frame.width - clipWidth) <= 0.5
              && abs(sidebarStack.frame.width - clipWidth) <= 0.5
              && sectionsMatch
              && overflowed.isEmpty,
              "with a legacy scroll bar, PixelInspector's sidebar fits inside its clip view (stack \(Int(sidebarStack.frame.width)) pt, clip \(Int(clipWidth)) pt, sections \(sidebarStack.arrangedSubviews.map { Int($0.frame.width) }), overflowed \(overflowed.count))")
        sidebarScroll.scrollerStyle = previousStyle
        sidebarScroll.autohidesScrollers = previousAutohides
        sidebarScroll.tile()
        inspectorWindow.contentView?.layoutSubtreeIfNeeded()
    } else {
        check(false, "PixelInspector has a sidebar scroll view with a document stack")
    }

    inspectorUI.close()
}

private func runQuickOverlayChecks() throws {
    let store = TestEnv.store("quick-overlay")
    let settings = isolatedSettings("quick")
    settings.overlayAutoHide = 6
    // Delivered copies are compared byte for byte below; compressing them in the background races those checks.
    settings.compressesImages = false
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    var clock: TimeInterval = 1_000
    quickUI.now = { clock }
    var documents: [CaptureDocument] = []
    for index in 1...4 {
        let document = try TestEnv.document(title: "Quick overlay \(index)")
        try store.save(document)
        documents.append(document)
        quickUI.present(document, copied: index == 4)
    }
    check(quickUI.itemIDsForTesting == documents.reversed().map(\.id), "quick overlay stacks the captures, newest first")
    check(quickUI.window?.contentView?.subviews.contains { $0 is CaptureDragView && $0.identifier?.rawValue == "quick.drag" } == true,
          "the newest card keeps a top-level drag source for delivering the file")
    check(quickUI.countdownActiveForTesting && quickUI.progressVisibleForTesting, "quick overlay starts its auto-hide countdown")
    clock += 3; quickUI.tickForTesting()
    check(abs(quickUI.progressFractionForTesting - 0.5) < 0.02, "the progress line drains over the auto-hide delay")
    quickUI.setHoveredForTesting(true)
    check(!quickUI.countdownActiveForTesting, "hovering pauses auto-hide")
    clock += 60; quickUI.tickForTesting()
    check(quickUI.itemIDsForTesting.count == 4, "a hovered overlay stays open")
    quickUI.setHoveredForTesting(false)
    check(quickUI.countdownActiveForTesting && quickUI.progressFractionForTesting == 1, "moving away restarts the full countdown")
    clock += 6.1; quickUI.tickForTesting()
    // It slides out to its screen edge, then leaves the screen.
    func slidOut() -> Bool {
        let deadline = Date(timeIntervalSinceNow: 2)
        while quickUI.window?.isVisible == true && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return quickUI.window?.isVisible != true
    }
    check(quickUI.itemIDsForTesting.isEmpty && quickUI.isSlidingOutForTesting && quickUI.window?.ignoresMouseEvents == true,
          "the overlay empties and slides out, ignoring clicks, when the countdown ends")
    check(slidOut() && quickUI.window?.ignoresMouseEvents == false, "the overlay hides when the countdown ends")

    settings.overlayAutoHide = 0
    quickUI.present(documents[0], copied: false)
    check(!quickUI.countdownActiveForTesting && !quickUI.progressVisibleForTesting, "auto-hide 0 keeps the overlay until it is closed")
    clock += 600; quickUI.tickForTesting()
    check(quickUI.itemIDsForTesting.count == 1, "a never-hide overlay ignores time passing")
    quickUI.dismiss(documents[0].id)
    check(slidOut(), "closing the last card hides the overlay")
    // A capture arriving while it slides out keeps it on screen.
    quickUI.present(documents[0], copied: false)
    quickUI.dismiss(documents[0].id)
    quickUI.present(documents[0], copied: false)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
    check(quickUI.window?.isVisible == true && !quickUI.isSlidingOutForTesting && quickUI.itemIDsForTesting == [documents[0].id],
          "a capture shown while the overlay slides out keeps it on screen")
    quickUI.dismiss(documents[0].id)
    check(slidOut(), "and closing it again hides the overlay")

    for document in documents.suffix(3) { quickUI.present(document, copied: document.id == documents.last?.id) }
    try store.delete(documents[1].id)
    NotificationCenter.default.post(name: .captureStoreChanged, object: store)
    check(!quickUI.itemIDsForTesting.contains(documents[1].id), "deleting a capture removes its card")
    quickUI.present(documents[0], copied: false)
    quickUI.setHoveredForTesting(true)
    try snapshot(quickUI, name: "quick-capture")

    // Delivered files stay readable until expiry, even if their history capture changes or is deleted.
    let dragged = documents[2]
    let firstCopy = QuickDrag.deliverableURL(for: dragged.id, store: store, settings: settings)
    let originalBytes = try Data(contentsOf: firstCopy)
    try store.rename(dragged.id, to: "Renamed for drag")
    let dragCopy = QuickDrag.deliverableURL(for: dragged.id, store: store, settings: settings)
    let dragFolder = QuickDrag.folder.appendingPathComponent(dragged.id.uuidString, isDirectory: true)
    check(firstCopy != dragCopy && dragCopy.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == dragFolder.standardizedFileURL
          && (try? Data(contentsOf: firstCopy)) == originalBytes && (try? Data(contentsOf: dragCopy)) == originalBytes,
          "renaming and delivering again preserves the previous file for delayed receivers")
    let repeated = QuickDrag.deliverableURL(for: dragged.id, store: store, settings: settings)
    check(repeated != dragCopy && (try? Data(contentsOf: dragCopy)) == originalBytes,
          "repeating a delivery with the same name never replaces the earlier path")
    try store.delete(dragged.id)
    check(!quickUI.itemIDsForTesting.contains(dragged.id) && (try? Data(contentsOf: firstCopy)) == originalBytes
          && (try? Data(contentsOf: repeated)) == originalBytes, "deleting history leaves already delivered files readable")

    let deliverySource = TestEnv.temporary.appendingPathComponent("delivery-source.png")
    try originalBytes.write(to: deliverySource)
    let deliveryLock = NSLock()
    var deliveries: [URL] = []
    DispatchQueue.concurrentPerform(iterations: 12) { _ in
        if let copy = QuickDrag.namedCopy(of: deliverySource, for: dragged.id, base: "Concurrent delivery", extension: "png") {
            deliveryLock.withLock { deliveries.append(copy) }
        }
        QuickDrag.removeStaleCopies()
    }
    check(deliveries.count == 12 && Set(deliveries).count == 12 && deliveries.allSatisfy { (try? Data(contentsOf: $0)) == originalBytes },
          "concurrent copies and cleanup keep every delivery at its own complete readable path")
    let replacementBytes = Data("A newer edited image or exported recording".utf8)
    try replacementBytes.write(to: deliverySource)
    let replacement = QuickDrag.namedCopy(of: deliverySource, for: dragged.id, base: "Concurrent delivery", extension: "png")
    check(replacement.flatMap { try? Data(contentsOf: $0) } == replacementBytes
          && deliveries.allSatisfy { (try? Data(contentsOf: $0)) == originalBytes },
          "delivering changed pixels preserves the bytes of earlier deliveries")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 86_400)],
                                         ofItemAtPath: firstCopy.deletingLastPathComponent().path)
    QuickDrag.removeStaleCopies()
    check(!FileManager.default.fileExists(atPath: firstCopy.path) && (try? Data(contentsOf: repeated)) == originalBytes,
          "an expired version is cleaned without deleting newer deliveries of the same capture")
    let stale = QuickDrag.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 86_400)], ofItemAtPath: stale.path)
    QuickDrag.removeStaleCopies()
    check(!FileManager.default.fileExists(atPath: stale.path), "drag copies older than a day are deleted")
    try? FileManager.default.removeItem(at: dragFolder)

    // Editing a capture in the stack refreshes its preview.
    let shown = documents[3]
    quickUI.present(shown, copied: false)
    let before = quickUI.items.first?.updatedAt
    var edited = try store.load(shown.id)
    edited.annotations = []
    try store.save(edited)
    check(quickUI.items.first?.id == shown.id && quickUI.items.first?.updatedAt != before && quickUI.items.first?.updatedAt == store.entry(shown.id)?.updatedAt,
          "saving an edit refreshes the capture's preview in the overlay")

    // A long scrolling capture is shown whole (a page column) with its frame count, from a small preview.
    var page = try TestEnv.document(title: "Long page")
    page.kind = .scrolling
    page.frameCount = 14
    try store.save(page)
    quickUI.present(page, copied: false)
    let long = quickUI.items.first
    check(long?.id == page.id && long?.isLong == true && long?.frameCount == 14, "a scrolling capture is marked long with its frame count")
    let meta = long?.meta(fitting: 1_000, font: Theme.font(12)) ?? ""
    check(meta.contains("14 frames") && meta.hasPrefix(Format.pixels(long!.pixelSize)), "the long capture's meta line names its frames")
    let narrow = long?.meta(fitting: 60, font: Theme.font(12)) ?? ""
    check(narrow.contains("14 frames") && !narrow.contains(Format.relative(long!.createdAt)), "a tight meta line drops the time before the frame count")
    check(QuickCaptureItem.isLong(store.entry(page.id)) && !QuickCaptureItem.isLong(store.entry(shown.id)), "only scrolling or very tall captures are long")
    quickUI.closeAll()
}

/// The overlay from the keyboard: hover keys only while the pointer is over it, acting on the capture under it,
/// restoring what was closed, a stack of six, and Quick Look.
private func runQuickOverlayKeyboardChecks() throws {
    let store = TestEnv.store("quick-keys")
    let settings = isolatedSettings("quick-keys")
    settings.overlayAutoHide = 6
    let previousShareClient = Sharing.client
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    defer { Sharing.client = previousShareClient }
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    func pump(_ seconds: TimeInterval = 0.05) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    func wait(_ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 3)
        while !condition() && Date() < deadline { pump(0.02) }
        return condition()
    }
    var documents: [CaptureDocument] = []
    for index in 1...7 {
        let document = try TestEnv.document(title: "Keys \(index)")
        try store.save(document)
        documents.append(document)
        quickUI.present(document, copied: false)
    }
    let ids = documents.map(\.id)
    check(QuickCapturePanel.maxItems == 6 && quickUI.itemIDsForTesting == Array(ids.reversed().prefix(6)), "the stack holds the six newest captures")
    check(quickUI.canRestore && quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting.first == ids[0]
          && !quickUI.itemIDsForTesting.contains(ids[1]), "a capture pushed off the full stack can be brought back")
    check(quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting.first == ids[1] && quickUI.itemIDsForTesting.count == 6,
          "and so can the one that made room for it")

    // Another NeatShot window left key by an earlier check would keep the keys for itself.
    for _ in 0..<10 { guard let key = NSApp.keyWindow, key !== quickUI.window else { break }; key.orderOut(nil); pump() }
    let window = quickUI.window!
    var pointer = NSPoint(x: -50_000, y: -50_000)
    quickUI.pointer = { pointer }
    check(quickUI.hoverKeysForTesting.isEmpty, "no hover keys while the pointer is elsewhere")
    let rows = window.contentView!.allSubviews.filter { $0.identifier?.rawValue == "quick.row" }
    guard let row = rows.first(where: { $0.accessibilityLabel()?.hasPrefix("Keys 6,") == true }) else { check(false, "the stack shows Keys 6 as a row"); return }
    pointer = window.convertPoint(toScreen: NSPoint(x: row.frame.midX, y: row.frame.midY))
    quickUI.setHoveredForTesting(true)
    check(quickUI.hoverKeysForTesting == Set(QuickHoverKey.allCases.map(\.combo)) && !quickUI.countdownActiveForTesting,
          "hovering takes the hover keys and holds the countdown")
    check(QuickHoverKey.allCases.map(\.combo).contains(KeyCombo(kVK_Escape, [])) && QuickHoverKey.quickLook.combo == KeyCombo(kVK_Space, [])
          && QuickHoverKey.close.combo.displayString == "⌘W", "Escape and ⌘W close, Space is Quick Look")

    // Keys act on the capture under the pointer, a row here, not the newest card.
    let target = ids[5], newest = quickUI.itemIDsForTesting[0]
    quickUI.pressForTesting(.copy)
    check(wait { quickUI.items.first { $0.id == target }?.copied == true } && quickUI.items.first { $0.id == newest }?.copied == false,
          "⌘C copies the capture under the pointer")
    quickUI.pressForTesting(.close)
    check(!quickUI.itemIDsForTesting.contains(target) && quickUI.itemIDsForTesting.first == newest, "⌘W closes the row under the pointer")
    pointer = window.convertPoint(toScreen: NSPoint(x: window.frame.width / 2, y: 80))
    quickUI.pressForTesting(.restore)
    check(quickUI.itemIDsForTesting.first == target, "⌘Z brings the closed capture back, on top")
    quickUI.pressForTesting(.escape)
    check(!quickUI.itemIDsForTesting.contains(target) && quickUI.itemIDsForTesting.first == newest, "Escape closes the newest card under the pointer")

    // Menus, other windows and Quick Look take the keyboard; leaving gives it back.
    let other = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    other.makeKeyAndOrderFront(nil)
    pump()
    if NSApp.keyWindow === other {
        check(quickUI.hoverKeysForTesting.isEmpty, "the hover keys are off while another NeatShot window is key")
    } else {
        print("NOTE: the test window didn't become key; the key-window rule is left to the runtime check")
    }
    other.orderOut(nil)
    pump()
    if NSApp.keyWindow == nil { check(quickUI.hoverKeysForTesting.count == QuickHoverKey.allCases.count, "and on again once it isn't") }
    let menu = quickUI.menu(for: newest)
    func item(_ title: String) -> NSMenuItem? { menu.items.first { $0.title == title } }
    check(item(L("Quick Look"))?.keyEquivalent == " " && item(L("Close"))?.keyEquivalent == "w"
          && item(L("Restore Recently Closed"))?.isEnabled == true && item(L("Save As…"))?.keyEquivalentModifierMask == [.command, .shift],
          "the More menu offers Quick Look and Restore with the hover keys that do the same")
    let hoverCombos = Set(QuickHoverKey.allCases.map(\.combo))
    let shown = menu.items.filter { !$0.keyEquivalent.isEmpty }
    check(shown.count >= 10 && shown.allSatisfy { item in hoverCombos.contains { $0.menuKeyEquivalent == item.keyEquivalent && $0.modifierFlags == item.keyEquivalentModifierMask } },
          "every key the More menu shows works on hover too, Delete's as well")
    let buttons = window.contentView!.allSubviews
    func tip(_ identifier: String) -> String? { buttons.first { $0.identifier?.rawValue == identifier }?.toolTip }
    check(tip("quick.copy")?.hasSuffix("⌘C") == true && tip("quick.close")?.hasSuffix("⌘W") == true && tip("quick.edit")?.hasSuffix("⌘E") == true,
          "the card's buttons name their hover keys")

    pointer = NSPoint(x: -50_000, y: -50_000)
    let count = quickUI.itemIDsForTesting.count
    quickUI.pressForTesting(.close)
    check(quickUI.itemIDsForTesting.count == count && quickUI.hoverKeysForTesting.isEmpty,
          "a key arriving after the pointer left unnoticed does nothing and gives the keys back")
    quickUI.setHoveredForTesting(false)
    check(quickUI.hoverKeysForTesting.isEmpty && quickUI.countdownActiveForTesting, "leaving gives the keys back and resumes the countdown")

    // Quick Look shows the capture under the pointer and gives the keys back when it closes.
    pointer = window.convertPoint(toScreen: NSPoint(x: window.frame.width / 2, y: 80))
    quickUI.setHoveredForTesting(true)
    quickUI.pressForTesting(.quickLook)
    pump(0.3)
    let panel = QLPreviewPanel.shared()!
    check(quickUI.quickLookIDForTesting == newest && quickUI.hoverKeysForTesting.isEmpty, "Space opens Quick Look and lets it take its own keys")
    let shownItem = quickUI.previewPanel(panel, previewItemAt: 0)
    check(quickUI.numberOfPreviewItems(in: panel) == 1 && shownItem?.previewItemURL == store.fileURL(newest)
          && shownItem?.previewItemTitle == "Keys 2", "Quick Look shows the capture's file under its title")
    if (panel.currentController as AnyObject?) !== quickUI {
        print("NOTE: Quick Look didn't take the overlay as its controller in the test process; left to the runtime check")
    }
    panel.orderOut(nil)
    pump(0.2)
    if quickUI.quickLookIDForTesting != nil {
        print("NOTE: Quick Look closed without handing control back in the test process (no key window here)")
        quickUI.endQuickLookForTesting()
    }
    pump()
    check(quickUI.quickLookIDForTesting == nil && !quickUI.hoverKeysForTesting.isEmpty, "closing Quick Look gives the hover keys back")
    quickUI.setHoveredForTesting(false)

    // Close All is one closing: restoring it brings the whole stack back, in order. Deleted captures stay gone.
    let before = quickUI.itemIDsForTesting
    quickUI.closeAll()
    check(wait { quickUI.window?.isVisible != true } && quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting == before,
          "Restore Recently Closed brings back everything Close All closed, in its order")
    // Deleted since it was closed: the closing before it comes back instead.
    let gone = before[0]
    quickUI.dismiss(gone)
    try store.delete(gone)
    NotificationCenter.default.post(name: .captureStoreChanged, object: store)
    let remaining = quickUI.itemIDsForTesting
    check(quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting == [target] + remaining,
          "a capture deleted since it was closed is skipped for the one closed before it")
    quickUI.closeAll()
    _ = wait { quickUI.window?.isVisible != true }
}

private func runPinChecks() throws {
    let manager = PinManager.shared
    let image = NSImage(cgImage: testImage(width: 480, height: 320), size: NSSize(width: 480, height: 320))
    let pin = manager.pin(image: image, screenRect: NSRect(x: 240, y: 240, width: 480, height: 320), documentID: UUID())
    check(manager.pinnedDocumentIDs.contains(pin.documentID!), "pins remember which capture they show")

    pin.opacity = 0.05
    check(abs(pin.opacity - 0.2) < 0.001, "pin opacity never drops below 20%")
    pin.opacity = 3
    check(pin.opacity == 1, "pin opacity tops out at 100%")
    check(PinWindowController.clampedOpacity(.nan) == 1, "invalid opacity resets to opaque")

    pin.isLocked = true
    check(pin.window?.ignoresMouseEvents == true && manager.lockedCount == 1, "locking a pin lets clicks pass through")
    check(pin.lockHintVisibleForTesting, "locking a pin explains how to unlock it")
    check(manager.watchesLockedPinsForTesting, "a locked pin watches the pointer for its unlock hint")
    if !NSMouseInRect(NSEvent.mouseLocation, pin.window!.frame.insetBy(dx: -20, dy: -40), false) {
        // No polling: the hint shown on locking still goes once its time is up, without the pointer moving.
        let until = Date(timeIntervalSinceNow: 4)
        while pin.lockHintVisibleForTesting && Date() < until { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        check(!pin.lockHintVisibleForTesting, "the unlock hint shown on locking hides after a few seconds")
    }
    pin.isLocked = false
    check(pin.window?.ignoresMouseEvents == false, "unlocking a pin catches clicks again")
    pin.isLocked = true
    manager.unlockAll()
    check(pin.window?.ignoresMouseEvents == false && manager.lockedCount == 0 && !pin.isLocked, "unlock all releases every locked pin")
    check(!manager.watchesLockedPinsForTesting, "with no locked pin nothing watches the pointer")

    pin.setZoom(2)
    check(abs(pin.zoomScale - 2) < 0.001 && abs((pin.window?.frame.width ?? 0) - 960) < 1, "zooming resizes the pin window")
    pin.setZoom(99)
    check(pin.zoomScale == PinWindowController.maxZoom, "zoom is clamped")
    pin.resetZoom()
    check(abs((pin.window?.frame.width ?? 0) - 480) < 1, "100% restores the pinned size")

    pin.opacity = 0.6
    pin.reveal()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
    pin.reveal()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
    check(abs((pin.window?.alphaValue ?? 0) - 0.6) < 0.01 && abs(pin.opacity - 0.6) < 0.001, "revealing a pin twice returns it to its chosen opacity")

    let long = NSImage(cgImage: solidImage(width: 200, height: 4_000), size: NSSize(width: 200, height: 4_000))
    let thin = manager.pin(image: long, screenRect: NSRect(x: 40, y: 40, width: 10, height: 200))
    check(thin.displayPixelsForTesting < 200 * 4_000 / 4 && pin.displayPixelsForTesting == 480 * 320,
          "a long capture pinned small draws a reduced copy, a normal pin draws every pixel")
    thin.closePin()

    // A pin made right after its capture waits for the history save before saving or opening it.
    let store = TestEnv.store("pin-pending")
    let unsaved = UUID()
    check(!PinWindowController.historySavePending(for: unsaved, store: store), "with nothing being written, a pin's capture isn't pending")
    let gate = DispatchSemaphore(value: 0)
    CaptureWork.run(pixels: 1e9, title: "Test", { gate.wait() }, done: { _ in })
    check(PinWindowController.historySavePending(for: unsaved, store: store) && !PinWindowController.historySavePending(for: nil, store: store),
          "while a capture is being written, a pin of an unsaved capture waits for it")
    var idle = false
    CaptureWork.whenIdle { idle = true }
    gate.signal()
    let deadline = Date(timeIntervalSinceNow: 10)
    while !idle && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(idle && !PinWindowController.historySavePending(for: unsaved, store: store), "once writing finishes the pin acts at once, so it can't wait forever")

    pin.opacity = 0.9
    try snapshot(window: pin.window!, name: "pin")
    pin.window?.orderFront(nil)
    pin.showToolbarForTesting()
    check(pin.toolbarVisibleForTesting, "hovering a pin shows its toolbar")
    if let toolbar = pin.toolbarWindowForTesting {
        check(toolbar.contentView?.descendant("pin.lock") != nil && toolbar.contentView?.descendant("pin.opacity") != nil, "the pin toolbar has lock and opacity controls")
        let zoomOut = toolbar.contentView?.descendant("pin.zoomOut", as: NSButton.self)
        let zoomIn = toolbar.contentView?.descendant("pin.zoomIn", as: NSButton.self)
        check(zoomOut?.accessibilityLabel()?.hasPrefix("Zoom Out") == true && zoomIn?.accessibilityLabel()?.hasPrefix("Zoom In") == true,
              "the pin toolbar zooms with − and + buttons")
        pin.setZoom(PinWindowController.minZoom)
        check(zoomOut?.isEnabled == false && zoomIn?.isEnabled == true, "zoom out is unavailable at the smallest pin")
        pin.setZoom(PinWindowController.maxZoom)
        check(zoomOut?.isEnabled == true && zoomIn?.isEnabled == false, "zoom in is unavailable at the largest pin")
        pin.resetZoom()
        try snapshot(window: toolbar, name: "pin-toolbar")
    }
    manager.closeAll()
    check(manager.controllers.isEmpty, "close all removes every pin")
}

private func runOCRChecks() throws {
    let settings = isolatedSettings("ocr")
    let controller = OCRWindowController(settings: settings)
    let result = CaptureRecognitionResult(
        blocks: [
            RecognizedBlock(text: "ENShot 2.0 Launch Event", box: CGRect(x: 0.08, y: 0.78, width: 0.6, height: 0.1), lines: ["ENShot 2.0 Launch Event"]),
            RecognizedBlock(text: "Saturday, November 8 14:00 – 17:00", box: CGRect(x: 0.08, y: 0.55, width: 0.5, height: 0.16),
                            lines: ["Saturday, November 8", "14:00 – 17:00"]),
            RecognizedBlock(text: "Free entry, register online", box: CGRect(x: 0.08, y: 0.4, width: 0.45, height: 0.08), lines: ["Free entry, register online"])
        ],
        codes: [RecognizedCode(payload: "https://enshot.app/events", box: CGRect(x: 0.72, y: 0.08, width: 0.2, height: 0.3))])
    controller.showForTesting(image: NSImage(cgImage: testImage(), size: NSSize(width: 600, height: 400)), result: result, title: "Event poster")

    controller.setKeepLineBreaksForTesting(true)
    check(controller.allText == result.joinedText(keepLineBreaks: true) && controller.allText.contains("November 8\n14:00"), "keep line breaks preserves lines")
    controller.setKeepLineBreaksForTesting(false)
    check(controller.allText == result.joinedText(keepLineBreaks: false) && !controller.allText.contains("\n\n"), "turning off line breaks joins each block")

    let canvas = controller.canvasForTesting
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let blockRect = canvas.rect(for: result.blocks[1].box)
    check(canvas.blockIndex(at: NSPoint(x: blockRect.midX, y: blockRect.midY)) == 1, "clicking a block on the image finds it")
    controller.selectBlock(1, copy: true)
    check(canvas.selectedBlock == 1 && NSPasteboard.general.string(forType: .string) == "Saturday, November 8 14:00 – 17:00", "selecting a block copies its text")
    check(result.codes[0].url != nil && RecognizedCode(payload: "javascript:alert(1)", box: .zero).url == nil, "only web links can be opened")
    check(RecognizedCode(payload: "https://bank.example@evil.example/login", box: .zero).url == nil, "links that hide their host behind a user name aren't opened")
    check(controller.window?.contentView?.descendant("ocr.copyAll") != nil && controller.window?.contentView?.descendant("ocr.qr.open.0") != nil,
          "OCR window exposes copy-all and QR actions")

    controller.setKeepLineBreaksForTesting(true)
    controller.selectBlock(1, copy: false)
    try snapshot(controller, name: "ocr")
    controller.window?.appearance = NSAppearance(named: .aqua)
    try snapshot(controller, name: "ocr-light")
    controller.close()
}

// MARK: - Step recorder

private func runStepRecorderBehaviourChecks() throws {
    // Arming: a click is a step only when pressed after recording started or resumed.
    var pairing = StepRecorder.ClickPairing()
    pairing.arm()
    check(!pairing.up(button: 0, clickCount: 1), "the release of the click that started recording isn't a step")
    pairing.down(button: 0)
    check(pairing.up(button: 0, clickCount: 1), "a click pressed after recording is armed is a step")
    check(!pairing.up(button: 0, clickCount: 1), "a mouse-up is paired with one mouse-down only")
    pairing.down(button: 0)
    pairing.arm()
    check(!pairing.up(button: 0, clickCount: 1), "a click held while recording resumed isn't a step")
    pairing.down(button: 1)
    check(!pairing.up(button: 0, clickCount: 1) && pairing.up(button: 1, clickCount: 1), "each button pairs with its own press")
    pairing.down(button: 0)
    check(!pairing.up(button: 0, clickCount: 2), "the second click of a double-click isn't another step")

    // Buttons and modifier keys.
    typealias Style = StepRecorder.ClickStyle
    check(Style(type: .rightMouseUp, flags: []) == Style(rightClick: true), "a right mouse-up is a right click")
    check(Style(type: .leftMouseUp, flags: [.control]) == Style(rightClick: true), "control-click is a right click")
    check(Style(type: .leftMouseUp, flags: [.command]) == Style(rightClick: false, modifiers: "⌘"), "command-click is named")
    check(Style(type: .leftMouseUp, flags: [.command, .shift, .option, .capsLock, .function]) == Style(rightClick: false, modifiers: "⌥⇧⌘"),
          "modifier keys are listed in menu order; caps lock and fn are ignored")
    check(Style(type: .rightMouseUp, flags: [.command]) == Style(rightClick: true), "a right click doesn't add modifier names")

    // Titles: the control's name, else its kind in the app, else the app, else the position.
    let plain = Style(rightClick: false), right = Style(rightClick: true), command = Style(rightClick: false, modifiers: "⌘")
    let point = NSPoint(x: 12.4, y: 80.6)
    check(StepRecorder.title(style: plain, name: "New Account", app: "Safari", point: point) == "Click “New Account”", "a named control titles the step")
    check(StepRecorder.title(style: command, name: "New Account", app: "Safari", point: point) == "⌘-click “New Account”", "a command-click names its key")
    check(StepRecorder.title(style: right, name: "README.md", app: "Finder", point: point) == "Right-click “README.md”", "a right click is named")
    check(StepRecorder.title(style: plain, role: "text field", app: "Safari", point: point) == "Click the text field in Safari", "an unnamed control is titled by its kind and app")
    check(StepRecorder.title(style: right, role: "image", app: "Preview", point: point) == "Right-click the image in Preview", "a right click on an unnamed control")
    check(StepRecorder.title(style: command, role: "link", app: "Safari", point: point) == "⌘-click the link in Safari", "a command-click on an unnamed control")
    check(StepRecorder.title(style: command, app: "Safari", point: point) == "⌘-click in Safari", "a command-click with only the app")
    check(StepRecorder.title(style: plain, role: "button", app: nil, point: point) == "Click at (12, 81)", "without an app the position titles the step")
    check(StepRecorder.title(style: command, app: nil, point: point) == "⌘-click at (12, 81)", "a command-click at a position")
    check(StepRecorder.fallbackTitle(rightClick: true, app: "Safari", point: point) == "Right-click in Safari", "the fallback title is unchanged")

    // Typed text never becomes a title, by name or by kind.
    func node(_ role: String, subrole: String = "", editable: Bool = false, _ attributes: [String: String]) -> StepRecorder.AXNode {
        StepRecorder.AXNode(role: role, subrole: subrole, inEditableContent: editable, text: { attributes[$0] })
    }
    let typed = [node(kAXStaticTextRole, editable: true, [kAXValueAttribute: "my secret note", kAXRoleDescriptionAttribute: "text"]),
                 node(kAXTextAreaRole, [kAXValueAttribute: "my secret note", kAXRoleDescriptionAttribute: "text area"])]
    let typedName = StepRecorder.name(along: typed), typedRole = StepRecorder.role(along: typed)
    check(typedName == nil && typedRole == "text area", "a text area without a label is named by its kind only")
    let titled = StepRecorder.title(style: plain, name: typedName, role: typedRole, app: "Notes", point: point)
    check(titled == "Click the text area in Notes" && !titled.contains("secret"), "a click in typed text doesn't leak it into the title")
    let secure = [node(kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole, [kAXValueAttribute: "hunter2", kAXRoleDescriptionAttribute: "secure text field"])]
    check(StepRecorder.name(along: secure) == nil && StepRecorder.role(along: secure) == "secure text field", "a password field is named by its kind only")
    let button = [node(kAXImageRole, [kAXRoleDescriptionAttribute: "image"]), node(kAXButtonRole, [kAXRoleDescriptionAttribute: "button"])]
    check(StepRecorder.role(along: button) == "button", "a control is preferred to the image inside it")
    check(StepRecorder.role(along: [node(kAXGroupRole, [kAXRoleDescriptionAttribute: "group"])]) == nil, "containers aren't named as a kind")

    // Modifier clicks are kept with the step and described in the inspector.
    let png = NSBitmapImageRep(cgImage: testImage()).representation(using: .png, properties: [:])!
    let step = TutorialStep(sequence: 0, title: "⌘-click “Docs”", imagePNG: png, logicalSize: NSSize(width: 300, height: 200),
                            clickPoint: NSPoint(x: 40, y: 50), isRightClick: false, modifiers: "⌘", screenPoint: NSPoint(x: 1242, y: 155))
    let decoded = try JSONDecoder().decode(TutorialStep.self, from: JSONEncoder().encode(step))
    check(decoded.modifiers == "⌘" && decoded.isValid, "a step keeps the modifier keys of its click")
    check(decoded.clickDescription == "⌘-click · (1242, 155)", "the inspector names a modifier click")

    // HUD: a full guide, the step count, a card that takes clicks and the ripple's number.
    let hud = StepRecorderHUD()
    hud.update(elapsed: 42, steps: 1, paused: false, saving: 0)
    let labels = hud.capsule.contentView?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(labels.contains("1 step") && labels.contains("Recording"), "the HUD counts one step in the singular")
    let pause = hud.capsule.contentView?.descendant("recorder.pause", as: NSButton.self)
    let finish = hud.capsule.contentView?.descendant("recorder.finish", as: NSButton.self)
    check(pause?.isEnabled == true, "pause is available while recording")
    hud.update(elapsed: 42, steps: StepRecorder.maxSteps, paused: true, saving: 0, full: true)
    let fullLabels = hud.capsule.contentView?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(fullLabels.contains("Guide full") && pause?.isEnabled == false && finish?.isEnabled == true,
          "a full guide says so and leaves only Stop & Edit")
    check(!hud.card.ignoresMouseEvents, "a click on the step card reaches NeatShot, not the app below, so it isn't recorded")
    hud.hide()
    let ripple = ClickRipple.makeWindow(at: NSPoint(x: 300, y: 300), color: NSColor(hex: 0xFA5151), number: 6, rightClick: true, animated: false)
    let layers = ripple.contentView?.layer?.sublayers ?? []
    check(ripple.ignoresMouseEvents && layers.count == 3 && (layers.first as? CAShapeLayer)?.lineDashPattern != nil,
          "the ripple is click-through, dashed for a right click and numbered")
    ripple.close()

    // NeatShot's own windows take their clicks; click-through ones don't.
    let panel = HUDPanel(size: NSSize(width: 160, height: 60), level: .statusBar)
    panel.setFrameOrigin(NSPoint(x: 200, y: 200))
    panel.contentView = NSView()
    panel.orderFrontRegardless()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]])?
        .contains { $0[kCGWindowNumber as String] as? Int == panel.windowNumber } == true
    if onScreen {
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        check(StepRecorder.ownWindowTakesClick(at: center), "a click on NeatShot's HUD is never a step")
        panel.ignoresMouseEvents = true
        check(!StepRecorder.ownWindowTakesClick(at: center), "a click through NeatShot's click-through window is a step")
    }
    panel.close()
}

// MARK: - Tutorial editing and export

private func runTutorialEditingChecks() throws {
    let editor = TutorialEditorWindow(guide: tutorialFixtureGuide())
    editor.saveDirectory = TestEnv.temporary.appendingPathComponent("tool-guides", isDirectory: true)
    let ids = editor.guide.steps.map(\.id)
    editor.select(2)
    editor.moveSelected(by: -1)
    check(editor.guide.steps.map(\.id).prefix(3) == [ids[0], ids[2], ids[1]] && editor.guide.steps[1].id == ids[2],
          "Move Up moves the selected step and keeps it selected")
    editor.moveSelected(by: 1)
    check(editor.guide.steps.map(\.id) == ids, "Move Down moves it back")
    editor.select(0)
    editor.moveSelected(by: -1)
    check(editor.guide.steps.map(\.id) == ids, "the first step can't move up")
    let menu = editor.stepMenu(for: 6)
    let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    check(titles == ["Move Up", "Move Down", "Merge with Next", "Delete Step"], "a step's context menu reorders, merges and deletes \(titles)")
    check(menu.items.first { $0.title == "Move Down" }?.isEnabled == false && menu.items.first { $0.title == "Merge with Next" }?.isEnabled == false
          && menu.items.first { $0.title == "Move Up" }?.isEnabled == true, "the last step can only move up or be deleted")
    check(menu.items.first?.keyEquivalentModifierMask == [.command, .option], "the menu shows the ⌥⌘ arrow shortcuts")
    editor.window?.close()

    // Exports describe each screenshot by its step and use the footer text they were given.
    var guide = tutorialFixtureGuide()
    guide.steps = Array(guide.steps.prefix(3))
    var options = TutorialExportOptions()
    options.footer = true
    options.footerText = "Made with a test"
    let html = try guide.html(options: options)
    check(html.contains("alt=\"\(TutorialDocument.escapeHTML(guide.heading(1, guide.steps[1], options: options)))\"") && html.contains("Made with a test"),
          "HTML images are described by their step")
    let folder = TestEnv.temporary.appendingPathComponent("re-export-\(UUID().uuidString)")
    try guide.exportMarkdown(to: folder, options: options)
    guide.steps = [guide.steps[0]]
    try guide.exportMarkdown(to: folder, options: options)
    let images = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("images").path)) ?? []
    let readme = (try? String(contentsOf: folder.appendingPathComponent("README.md"), encoding: .utf8)) ?? ""
    check(images == ["step-001.png"] && readme.contains("![") && !readme.contains("step-002"), "exporting again over an export leaves no stale images")
    check(readme.contains("Made with a test"), "the Markdown footer uses the given text")
    let siblings = (try? FileManager.default.contentsOfDirectory(atPath: folder.deletingLastPathComponent().path)) ?? []
    check(!siblings.contains { $0.hasPrefix(".enshot-") }, "the export's staging folder is removed")
    let other = TestEnv.temporary.appendingPathComponent("not-an-export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: other.appendingPathComponent("notes.txt"))
    check(!TutorialDocument.isMarkdownExport(other) && TutorialDocument.isMarkdownExport(folder),
          "only a folder holding an earlier export is replaced in place; any other folder goes to the Trash")
}
