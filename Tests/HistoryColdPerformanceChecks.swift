import Cocoa

/// Cold history must yield to AppKit before the metadata scan has finished.
func runHistoryColdPerformanceChecks() throws {
    let store = TestEnv.store("history-cold-performance"), settings = TestEnv.settings
    let original = try TestEnv.document(title: "Original history capture", annotations: [])
    try store.save(original)
    let encoder = JSONEncoder(), now = Date()
    for index in 0..<4999 {
        let entry = CaptureEntry(id: UUID(), title: "Capture \(index)", createdAt: now.addingTimeInterval(-Double(index + 1) * 3600), updatedAt: now,
            pixelWidth: 3840, pixelHeight: 2160,
            recognizedText: String(repeating: "invoice total due description product quantity amount ", count: 24) + " \(index)")
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
        try FileManager.default.linkItem(at: store.thumbnailURL(original.id), to: store.thumbnailURL(entry.id))
    }
    func paint(_ window: NSWindow) {
        let content = window.contentView!
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
    }
    var timings: [String: Double] = [:]
    let start = CFAbsoluteTimeGetCurrent()
    let main = MainWindowController(store: store, settings: settings, hotKeys: HotKeyManager(settings: settings),
        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("history-cold-guides"), initialPage: nil)
    let window = main.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
    main.select(.library); paint(window)
    timings["cold open first paint"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
    check(main.index.isLoading && window.contentView!.descendant("library.loading") != nil
          && window.contentView!.descendant("library.empty") == nil, "cold history shows Loading instead of a false empty history")
    let interactionStart = CFAbsoluteTimeGetCurrent()
    main.library.setQuery("invoice 317")
    main.select(.pins); paint(window)
    main.select(.library); paint(window)
    timings["navigation and search while loading"] = (CFAbsoluteTimeGetCurrent() - interactionStart) * 1000
    var previousBeat = CFAbsoluteTimeGetCurrent(), maxGap = 0.0, beats = 0
    let timer = Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { _ in
        let now = CFAbsoluteTimeGetCurrent()
        maxGap = max(maxGap, (now - previousBeat) * 1000)
        previousBeat = now; beats += 1
    }
    let deadline = Date(timeIntervalSinceNow: 10)
    while !main.index.hasLoaded && Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    }
    check(main.library.searchField.stringValue == "invoice 317" && !main.library.visibleEntries.isEmpty
          && main.library.visibleEntries.allSatisfy { $0.recognizedText.contains("317") }, "a query typed during loading is applied when the full history arrives")
    paint(window)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    maxGap = max(maxGap, (CFAbsoluteTimeGetCurrent() - previousBeat) * 1000)
    timer.invalidate()
    timings["loaded 5000 entries"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
    timings["loading main-thread gap"] = maxGap
    main.library.setQuery(""); paint(window)
    check(main.library.visibleEntries.count == 5000, "cold history eventually displays all 5000 records")
    let searchStart = CFAbsoluteTimeGetCurrent()
    main.library.setQuery("invoice 317"); paint(window)
    timings["loaded search paint"] = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000
    check(!main.library.visibleEntries.isEmpty && main.library.visibleEntries.allSatisfy { $0.recognizedText.contains("317") },
          "cold history search uses the complete loaded index")
    check(main.index.fullScanCountForTesting == 1 && beats > 0, "cold browsing shares one scan while AppKit continues processing events")
    try snapshot(main, name: "history-cold-loaded")
    window.orderOut(nil)
    try JSONSerialization.data(withJSONObject: ["host": ProcessInfo.processInfo.hostName, "timingsMS": timings, "loadingHeartbeats": beats], options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("history-cold-performance.json"), options: .atomic)
    for name in timings.keys.sorted() { print(String(format: "TIMING: %@ %.1f ms", name, timings[name]!)) }
    check(timings["cold open first paint"]! < 250 && maxGap < 100, "5000-entry cold history opens and loads without blocking the interface")
    try runHistoryLoadingConsistencyChecks()
}

private func runHistoryLoadingConsistencyChecks() throws {
    func wait(_ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return condition()
    }
    let store = TestEnv.store("history-loading-races")
    let removed = try TestEnv.document(title: "Removed during loading"), renamed = try TestEnv.document(title: "Before loading")
    try store.save(removed); try store.save(renamed)
    let read = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let index = CaptureIndex(store: store, readEntries: {
        let snapshot = try store.entries()
        read.signal(); _ = release.wait(timeout: .now() + 5)
        return snapshot
    })
    var results: [[CaptureEntry]] = [], callbacksOnMain = true
    for _ in 0..<2 { index.load { result in
        callbacksOnMain = callbacksOnMain && Thread.isMainThread
        if let entries = try? result.get() { results.append(entries) }
    } }
    check(wait { read.wait(timeout: .now()) == .success }, "a real history snapshot is held before publication")
    for _ in 0..<10 { _ = index.entries(matching: "invoice") }
    let saved = try TestEnv.document(title: "Saved during loading")
    try store.save(saved)
    try store.rename(renamed.id, to: "Renamed during loading")
    try store.updateRecognizedText("fresh searchable invoice", qrCount: 1, for: renamed.id)
    try store.delete(removed.id)
    release.signal()
    check(wait { results.count == 2 } && callbacksOnMain, "concurrent history consumers receive one completed snapshot on the main thread")
    check(results.allSatisfy { entries in
        Set(entries.map(\.id)) == [saved.id, renamed.id]
        && entries.first { $0.id == renamed.id }?.title == "Renamed during loading"
        && entries.first { $0.id == renamed.id }?.recognizedText == "fresh searchable invoice"
    }, "cold loading reconciles save, rename, OCR and delete without resurrecting stale records")
    check(index.fullScanCountForTesting == 1 && index.entries(matching: "fresh invoice").map(\.id) == [renamed.id],
          "cold changes update the snapshot without restarting the full scan or losing search text")

    let oldRead = DispatchSemaphore(value: 0), releaseOld = DispatchSemaphore(value: 0), lock = NSLock()
    defer { releaseOld.signal() }
    var reads = 0
    let invalidated = CaptureIndex(store: store, readEntries: {
        let sequence = lock.withLock { reads += 1; return reads }
        let snapshot = try store.entries()
        if sequence == 1 { oldRead.signal(); _ = releaseOld.wait(timeout: .now() + 5) }
        return snapshot
    })
    var loaded: [CaptureEntry]?, callbacks = 0
    invalidated.load { result in loaded = try? result.get(); callbacks += 1 }
    check(wait { oldRead.wait(timeout: .now()) == .success }, "an invalidation can race with a real pending scan")
    try store.rename(renamed.id, to: "Newest snapshot")
    NotificationCenter.default.post(name: .captureStoreChanged, object: store)
    check(wait { loaded != nil } && loaded?.first { $0.id == renamed.id }?.title == "Newest snapshot", "full invalidation reloads the latest history before completing its waiters")
    releaseOld.signal()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(callbacks == 1 && invalidated.entries().first { $0.id == renamed.id }?.title == "Newest snapshot", "a cancelled older scan cannot overwrite newer history or repeat callbacks")

    let held = DispatchSemaphore(value: 0), releaseHeld = DispatchSemaphore(value: 0)
    defer { releaseHeld.signal() }
    weak var releasedIndex: CaptureIndex?
    var temporary: CaptureIndex? = CaptureIndex(store: store, readEntries: {
        held.signal(); _ = releaseHeld.wait(timeout: .now() + 5)
        return try store.entries()
    })
    releasedIndex = temporary
    _ = temporary!.entries()
    check(wait { held.wait(timeout: .now()) == .success }, "a history scan can be pending while its window closes")
    temporary = nil
    check(releasedIndex == nil, "closing a loading history releases its index without waiting for disk")
    releaseHeld.signal()

    // Real directory failure, then a native retry action: failure must never look like an empty history.
    let directory = TestEnv.temporary.appendingPathComponent("history-unreadable-directory")
    try Data("not a directory".utf8).write(to: directory)
    let settings = TestEnv.settings
    let failure = MainWindowController(store: CaptureStore(directory: directory), settings: settings,
        hotKeys: HotKeyManager(settings: settings), tutorialsDirectory: TestEnv.temporary.appendingPathComponent("history-error-guides"), initialPage: .library)
    check(wait { failure.index.loadError != nil } && !failure.index.hasLoaded, "a failed directory read remains an error, not a completed empty history")
    let failedScans = failure.index.fullScanCountForTesting
    for _ in 0..<10 { _ = failure.index.entries() }
    check(failure.index.fullScanCountForTesting == failedScans, "a failed history scan waits for explicit retry instead of spinning")
    let retry = failure.window!.contentView!.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == L("Try Again") }
    check(retry != nil, "history exposes a retry button after a directory read fails")
    try FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    retry!.performClick(nil)
    waitForHistory(failure.index)
    check(failure.index.loadError == nil && failure.library.visibleEntries.isEmpty && failure.window!.contentView!.descendant("library.loading") == nil,
          "retrying a repaired directory shows the real empty history and clears its loading state")
    try FileManager.default.removeItem(at: directory)
    try Data("temporarily unavailable".utf8).write(to: directory)
    failure.index.invalidate()
    _ = failure.index.entries()
    check(wait { failure.index.loadError != nil }, "a later transient directory failure is reported")
    try FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    waitForHistory(failure.index)
    check(failure.index.loadError == nil && failure.index.hasLoaded, "a new explicit action retries a transient failure without requiring an app restart")
}
