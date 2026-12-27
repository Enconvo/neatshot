import Cocoa

/// Timings include AppKit layout and the actual window paint, with real image data on disk.
func runInterfacePerformanceChecks() throws {
    let suite = "ENShotTests-interface-performance-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let hotKeys = HotKeyManager(settings: settings)
    let store = TestEnv.store("interface-performance")
    let guides = TestEnv.temporary.appendingPathComponent("interface-guides", isDirectory: true)
    try FileManager.default.createDirectory(at: guides, withIntermediateDirectories: true)
    let context = CGContext(data: nil, width: 3840, height: 2160, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(testImage(width: 3840, height: 2160), in: CGRect(x: 0, y: 0, width: 3840, height: 2160))
    context.setFillColor(NSColor.red.cgColor)
    context.fill(CGRect(x: 1800, y: 900, width: 300, height: 300))
    let texture = context.makeImage()!
    let first = try CaptureDocument(image: texture, logicalSize: NSSize(width: 1920, height: 1080), title: "First 4K capture")
    var second = try CaptureDocument(image: texture, logicalSize: first.logicalSize, title: "Second 4K capture")
    second.beautify = BeautifyStyle.presets[0].style
    try store.save(first)
    try store.save(second)
    let encoder = JSONEncoder(), now = Date()
    for index in 0..<998 {
        let entry = CaptureEntry(id: UUID(), title: "Capture \(index)", createdAt: now.addingTimeInterval(-Double(index + 1) * 3600),
                                 updatedAt: now, pixelWidth: 3840, pixelHeight: 2160, recognizedText: "")
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
        try FileManager.default.linkItem(at: store.thumbnailURL(first.id), to: store.thumbnailURL(entry.id))
    }
    let small = CaptureStore.thumbnailPNG(from: texture, maxSide: 480)!
    var firstGuideThumbnail: URL?
    for index in 0..<200 {
        var guide = TutorialDocument()
        guide.title = "Guide \(index)"
        guide.steps = [TutorialStep(sequence: 0, title: "Step", imagePNG: small, logicalSize: NSSize(width: 480, height: 270),
                                    clickPoint: .zero, isRightClick: false)]
        try encoder.encode(guide).write(to: TutorialLibrary.url(guide.id, in: guides))
        let summary = TutorialSummary(id: guide.id, title: guide.title, createdAt: now,
                                      updatedAt: now.addingTimeInterval(-Double(index)), stepCount: 1)
        try encoder.encode(summary).write(to: guides.appendingPathComponent(guide.id.uuidString + ".summary.json"))
        let thumbnail = guides.appendingPathComponent(guide.id.uuidString + ".thumbnail.png")
        if index == 0 { try small.write(to: thumbnail); firstGuideThumbnail = thumbnail }
        else {
            try FileManager.default.linkItem(at: firstGuideThumbnail!, to: thumbnail)
        }
    }
    var samples: [String: [Double]] = [:]
    var mediaReadiness: [String: Double] = [:]
    var actionSamples: [String: [Double]] = [:], layoutSamples: [String: [Double]] = [:], paintSamples: [String: [Double]] = [:]
    func measure(_ name: String, window: NSWindow, _ action: () -> Void) {
        autoreleasepool {
            let start = CFAbsoluteTimeGetCurrent()
            action()
            let acted = CFAbsoluteTimeGetCurrent()
            let content = window.contentView!
            content.layoutSubtreeIfNeeded()
            let laidOut = CFAbsoluteTimeGetCurrent()
            if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: bitmap)
            }
            samples[name, default: []].append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            actionSamples[name, default: []].append((acted - start) * 1000)
            layoutSamples[name, default: []].append((laidOut - acted) * 1000)
            paintSamples[name, default: []].append((CFAbsoluteTimeGetCurrent() - laidOut) * 1000)
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    func show(_ window: NSWindow) {
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
    }
    let mainStart = CFAbsoluteTimeGetCurrent()
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    samples["main window creation"] = [(CFAbsoluteTimeGetCurrent() - mainStart) * 1000]
    let mainWindow = main.window!
    mainWindow.setContentSize(NSSize(width: 1080, height: 700)); show(mainWindow)
    for page in MainPage.allCases {
        measure("navigation first " + page.identifier, window: mainWindow) { main.select(page) }
    }
    waitForHistory(main.index)
    mediaReadiness["history metadata loaded"] = (CFAbsoluteTimeGetCurrent() - mainStart) * 1000
    for _ in 0..<4 {
        for page in MainPage.allCases {
            measure("navigation warm " + page.identifier, window: mainWindow) { main.select(page) }
        }
    }
    main.select(.library)
    for index in 0..<8 {
        measure("history 4K preview selection", window: mainWindow) { main.library.setSelection([index % 2 == 0 ? first.id : second.id]) }
    }
    for mode in [LibraryViewController.ViewMode.list, .grid] {
        measure("history " + String(describing: mode), window: mainWindow) { main.library.setViewMode(mode) }
    }
    main.select(.tutorials)
    mainWindow.contentView!.layoutSubtreeIfNeeded()
    let table = mainWindow.contentView!.descendant("tutorials.list", as: NSTableView.self)!
    // Cards sit in rows of as many as fit.
    let columns = main.tutorials.columns
    check(columns > 1 && table.numberOfRows == (200 + columns - 1) / columns && table.subviews.count < 30,
          "a 200-guide list creates views only for visible rows (\(columns) cards a row)")
    let lastGuide = main.tutorials.summaries.last!
    let lastRow = main.tutorials.row(of: lastGuide.id)!
    measure("tutorial list scroll to last", window: mainWindow) { table.scrollRowToVisible(lastRow) }
    check(table.view(atColumn: 0, row: lastRow, makeIfNecessary: false)?.descendant("tutorials.row." + lastGuide.id.uuidString) != nil,
          "scrolling to an uncached guide shows its own row")
    var renamed = lastGuide
    renamed.title = "Renamed performance guide"
    renamed.updatedAt = now.addingTimeInterval(1)
    try encoder.encode(renamed).write(to: guides.appendingPathComponent(renamed.id.uuidString + ".summary.json"))
    NotificationCenter.default.post(name: .tutorialChanged, object: nil)
    table.scrollRowToVisible(0)
    mainWindow.contentView!.layoutSubtreeIfNeeded()
    check(main.tutorials.summaries.first == renamed && table.view(atColumn: 0, row: 0, makeIfNecessary: true)?
        .descendant("tutorials.row." + renamed.id.uuidString)?.accessibilityLabel()?.contains(renamed.title) == true,
          "a renamed guide updates and reorders a reused list row")
    try TutorialLibrary.delete(renamed.id, in: guides)
    check(table.numberOfRows == (199 + columns - 1) / columns && !main.tutorials.summaries.contains { $0.id == renamed.id }, "deleting a guide updates the virtual list")
    try snapshot(main, name: "interface-tutorial-list")
    let editorStart = CFAbsoluteTimeGetCurrent()
    let editor = ProjectEditorController(document: second), editorWindow = editor.window!
    samples["4K editor creation"] = [(CFAbsoluteTimeGetCurrent() - editorStart) * 1000]
    show(editorWindow)
    measure("4K editor first paint", window: editorWindow) { editor.zoomToFit() }
    let previewDeadline = Date(timeIntervalSinceNow: 3)
    while !editor.canvas.isPreviewReadyForDiagnostics && Date() < previewDeadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
    }
    check(editor.canvas.isPreviewReadyForDiagnostics, "the 4K editor finishes preparing its full-resolution picture")
    check(editor.canvas.displayPixelSizeForDiagnostics == NSSize(width: 3840, height: 2160),
          "the fast editor preview preserves every source pixel")
    measure("4K editor ready paint", window: editorWindow) {}
    mediaReadiness["4K editor picture visible"] = (CFAbsoluteTimeGetCurrent() - editorStart) * 1000
    let content = editorWindow.contentView!, picture = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
    content.cacheDisplay(in: content.bounds, to: picture)
    let point = editor.canvas.convert(NSPoint(x: editor.canvas.contentFrameInView.midX, y: editor.canvas.contentFrameInView.midY), to: content)
    let color = picture.colorAt(x: Int(point.x / content.bounds.width * CGFloat(picture.pixelsWide)),
                               y: Int((content.bounds.height - point.y) / content.bounds.height * CGFloat(picture.pixelsHigh)))?.usingColorSpace(.sRGB)
    check((color?.redComponent ?? 0) > 0.8 && (color?.blueComponent ?? 1) < 0.2,
          "the prepared 4K picture is visibly painted with the source pixels")
    for _ in 0..<3 {
        for tab in EditorInspectorTab.allCases {
            measure("editor inspector " + String(describing: tab), window: editorWindow) { editor.selectInspector(tab) }
        }
    }
    var loadedDevices = false
    let discoveryStart = CFAbsoluteTimeGetCurrent()
    RecordingDevices.loadForSettings { _ in loadedDevices = Thread.isMainThread }
    check(CFAbsoluteTimeGetCurrent() - discoveryStart < 0.02, "recording device discovery returns to the UI without blocking")
    let deviceDeadline = Date(timeIntervalSinceNow: 5)
    while !loadedDevices && Date() < deviceDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    check(loadedDevices, "recording device menus receive discovered hardware on the main thread")
    try runAsyncDeviceMenuChecks()
    weak var releasedCanvas: ProjectCanvasView?
    autoreleasepool { let canvas = ProjectCanvasView(document: second); releasedCanvas = canvas }
    check(releasedCanvas == nil, "closing a canvas while its picture is preparing releases it immediately")
    for index in 0..<8 {
        var style = BeautifyStyle.presets[0].style
        style.padding = CGFloat(40 + index * 8)
        measure("4K beautify slider", window: editorWindow) { editor.canvas.setBeautify(style, continuous: true) }
    }
    let preferencesStart = CFAbsoluteTimeGetCurrent()
    let preferences = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    samples["settings creation"] = [(CFAbsoluteTimeGetCurrent() - preferencesStart) * 1000]
    show(preferences.window!)
    for _ in 0..<3 {
        for section in SettingsSection.allCases {
            measure("settings " + section.title, window: preferences.window!) { preferences.select(section) }
        }
    }
    for window in [mainWindow, editorWindow, preferences.window!] { window.orderOut(nil) }
    let results = samples.mapValues { values -> [String: Any] in
        let sorted = values.sorted()
        return ["medianMS": sorted[sorted.count / 2], "maxMS": sorted.last!, "samplesMS": values]
    }
    try JSONSerialization.data(withJSONObject: ["host": ProcessInfo.processInfo.hostName, "timings": results,
        "actions": actionSamples, "layouts": layoutSamples, "paints": paintSamples, "mediaReadinessMS": mediaReadiness], options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("interface-performance.json"), options: .atomic)
    for name in samples.keys.sorted() {
        let values = samples[name]!.sorted()
        print(String(format: "TIMING: %@ median %.1f ms, max %.1f ms", name, values[values.count / 2], values.last!))
        if let actions = actionSamples[name] {
            print(String(format: "PARTS: %@ action %.1f layout %.1f paint %.1f ms", name, actions.max()!, layoutSamples[name]!.max()!, paintSamples[name]!.max()!))
        }
    }
    let interactions = samples.filter { !$0.key.contains("creation") }
    check(interactions.allSatisfy { name, values in values.enumerated().allSatisfy { index, value in
        value < (index == 0 && !name.contains("warm") ? 250 : 100)
    } }, "interface changes including layout and paint stay below 250 ms cold and 100 ms repeated")
    check(samples.filter { $0.key.contains("creation") }.allSatisfy { $0.value.max()! < 500 }, "cold window construction stays below half a second")
}

private func runAsyncDeviceMenuChecks() throws {
    let previous = RecordingDevices.settingsDiscoveryForTesting
    let gate = DispatchSemaphore(value: 0)
    RecordingDevices.settingsDiscoveryForTesting = {
        _ = gate.wait(timeout: .now() + 2)
        return RecordingDevices.Snapshot(microphones: [.init(id: "new-usb", name: Thread.isMainThread ? "Wrong thread" : "USB microphone")], cameras: [])
    }
    defer { gate.signal(); RecordingDevices.settingsDiscoveryForTesting = previous }
    let settings = TestEnv.settings
    let previousOptions = settings.recordingOptions
    defer { settings.recordingOptions = previousOptions }
    var options = previousOptions
    options.microphoneID = "unplugged"
    settings.recordingOptions = options
    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("device-menu-performance"))
    let start = CFAbsoluteTimeGetCurrent()
    preferences.select(.recording)
    check(CFAbsoluteTimeGetCurrent() - start < 0.25, "slow hardware discovery does not hold up the recording settings page")
    let microphone = preferences.window!.contentView!.descendant("settings.recording.microphone", as: NSPopUpButton.self)!
    check(!microphone.isEnabled && settings.recordingOptions.microphoneID == "unplugged", "a loading device menu preserves the stored microphone")
    options.microphoneID = "new-usb"
    settings.recordingOptions = options
    var receivedInput = false
    DispatchQueue.main.async { receivedInput = true; gate.signal() }
    let deadline = Date(timeIntervalSinceNow: 3)
    while !microphone.isEnabled && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    check(receivedInput && microphone.isEnabled && microphone.titleOfSelectedItem == "USB microphone"
          && settings.recordingOptions.microphoneID == "new-usb", "background device discovery keeps the UI responsive and selects the latest preference")
    preferences.close()
}
