import Cocoa

/// Real typed search, wheel scrolling and viewport reuse with 5000 OCR-rich records.
func runHistoryInteractionPerformanceChecks() throws {
    let store = TestEnv.store("history-interactions"), settings = TestEnv.settings
    let original = try TestEnv.document(title: "Original", annotations: [])
    try store.save(original)
    let encoder = JSONEncoder(), now = Date()
    for index in 0..<4999 {
        let entry = CaptureEntry(id: UUID(), title: "Capture \(index)", createdAt: now.addingTimeInterval(-Double(index + 1) * 3600), updatedAt: now,
            pixelWidth: 3840, pixelHeight: 2160, recognizedText: String(repeating: "invoice total due description product quantity amount ", count: 24) + " \(index)", sourceApp: "Safari")
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
        try FileManager.default.linkItem(at: store.thumbnailURL(original.id), to: store.thumbnailURL(entry.id))
    }
    let main = MainWindowController(store: store, settings: settings, hotKeys: HotKeyManager(settings: settings),
        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("history-interaction-guides"), initialPage: .library)
    let window = main.window!, library = main.library
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
    waitForHistory(main.index)
    var actions: [String: [Double]] = [:], frames: [String: [Double]] = [:], resultLatency: [Double] = []
    func paint() {
        let content = window.contentView!
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
    }
    func measure(_ name: String, _ action: () -> Void) {
        autoreleasepool {
            let start = CFAbsoluteTimeGetCurrent()
            action()
            actions[name, default: []].append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            paint()
            frames[name, default: []].append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    paint()
    let queries = ["i", "in", "inv", "invo", "invoice", "invoice 3", "invoice 31", "invoice 317", "", "CAPTURE 3", "total amount", ""]
    let reference = main.index.entries()
    let expected = Dictionary(uniqueKeysWithValues: Set(queries).map { query in
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return (query, reference.filter { entry in
            let text = [entry.title, entry.recognizedText, entry.sourceApp ?? ""].joined(separator: " ")
            return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }.map(\.id))
    })
    for _ in 0..<3 {
        for query in queries {
            let start = CFAbsoluteTimeGetCurrent()
            measure("typed search") {
                library.searchField.stringValue = query
                library.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: library.searchField))
            }
            let deadline = Date(timeIntervalSinceNow: 3)
            while library.visibleEntries.map(\.id) != expected[query]! && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
            paint()
            resultLatency.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            check(library.visibleEntries.map(\.id) == expected[query]!, "typed “\(query)” paints its complete matching results")
        }
    }
    check(library.visibleEntries.count == 5000, "continuous typing and clearing restores all 5000 records")
    func settle() -> Bool {
        let deadline = Date(timeIntervalSinceNow: 3)
        while library.isSearchPendingForDiagnostics && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        return !library.isSearchPendingForDiagnostics
    }
    for mode in [LibraryViewController.ViewMode.grid, .list] {
        library.setViewMode(mode); paint()
        let view: NSView = mode == .grid ? library.collectionView : library.tableView
        let scroll = view.enclosingScrollView!
        let initial = scroll.contentView.bounds.origin
        for step in 0..<40 {
            measure("\(mode) wheel") {
                let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step < 30 ? -180 : 180, wheel2: 0, wheel3: 0)!
                scroll.scrollWheel(with: NSEvent(cgEvent: cg)!)
            }
        }
        check(scroll.contentView.bounds.origin != initial, "\(mode) receives real wheel events and moves through history")
        for fraction: CGFloat in [0.7, 0.2, 0.95, 0.5, 0, 1, 0.4, 0.8] {
            measure("\(mode) far jump") {
                let height = max(0, view.frame.height - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: height * fraction))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        if mode == .grid {
            let paths = library.collectionView.indexPathsForVisibleItems()
            check(!paths.isEmpty && paths.allSatisfy { path in
                guard library.sections.indices.contains(path.section), library.sections[path.section].entries.indices.contains(path.item),
                      let item = library.collectionView.item(at: path) as? LibraryItem else { return false }
                return item.entryID == library.sections[path.section].entries[path.item].id
            }, "far grid scrolling displays cells for the correct current records")
            check(library.collectionView.visibleItems().count < 100, "5000 grid records retain only a bounded visible set of cells")
        } else {
            let range = library.tableView.rows(in: library.tableView.visibleRect)
            check(range.location != NSNotFound && range.length < 100 && range.length > 0, "5000 list records render a bounded viewport after far scrolling")
            let entryRows = (range.location..<NSMaxRange(range)).filter { library.rows.indices.contains($0) && library.rows[$0].entry != nil }
            check(!entryRows.isEmpty && entryRows.allSatisfy { row in
                (library.tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? LibraryNameCell)?.entryID == library.rows[row].entry?.id
            }, "far list scrolling reuses cells without mixing capture identities")
        }
    }
    library.setViewMode(.grid); library.setQuery("inv"); paint()
    let grid = library.collectionView, scroll = grid.enclosingScrollView!
    scroll.contentView.scroll(to: NSPoint(x: 0, y: (grid.frame.height - scroll.contentView.bounds.height) * 0.4))
    scroll.reflectScrolledClipView(scroll.contentView); paint()
    let path = grid.indexPathsForVisibleItems().sorted().first!, item = grid.item(at: path), origin = scroll.contentView.bounds.origin
    library.searchField.stringValue = "invoice"
    library.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: library.searchField))
    check(settle(), "a same-result live query finishes")
    paint()
    check(grid.item(at: path) === item && scroll.contentView.bounds.origin == origin, "same-result typing preserves existing cells and the scrolled viewport")
    for query in ["invoice 3", "invoice 31", "missing", "invoice 317"] {
        library.searchField.stringValue = query
        library.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: library.searchField))
    }
    check(settle() && library.visibleEntries.map(\.id) == expected["invoice 317"]!, "rapid typing cancels older queries and displays only the last query")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(library.visibleEntries.map(\.id) == expected["invoice 317"]!, "late search completions cannot replace the latest results")
    library.searchField.stringValue = "fresh unique"
    library.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: library.searchField))
    try store.updateRecognizedText("Fresh unique OCR token", qrCount: 0, for: original.id)
    check(settle() && library.visibleEntries.map(\.id) == [original.id], "OCR arriving during a search invalidates the old snapshot and refreshes results")
    try store.rename(original.id, to: "Fresh renamed caption")
    check(window.contentView!.descendant("library.inspector.name", as: NSTextField.self)?.stringValue == "Fresh renamed caption",
          "reused detail rows still refresh after capture metadata changes")
    library.searchField.stringValue = "invoice"
    library.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: library.searchField))
    library.setFilter(.window)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(library.visibleEntries.isEmpty && !library.isSearchPendingForDiagnostics, "changing filters supersedes a pending text search")
    library.setFilter(.all)
    let updated = main.index.entries()
    for sort in LibraryViewController.Sort.allCases {
        library.setSort(sort)
        library.setQuery("invoice 317")
        let wanted = Set(expected["invoice 317"]!)
        let ordered = LibraryViewController.sections(updated.filter { wanted.contains($0.id) }, sort: sort).flatMap(\.entries).map(\.id)
        check(library.visibleEntries.map(\.id) == ordered, "cached day sections preserve \(sort) order for searched records")
    }
    func stats(_ values: [Double]) -> [String: Any] {
        let sorted = values.sorted()
        return ["medianMS": sorted[sorted.count / 2], "p95MS": sorted[Int(Double(sorted.count - 1) * 0.95)], "maxMS": sorted.last!, "samplesMS": values]
    }
    let result: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "actions": actions.mapValues(stats), "frames": frames.mapValues(stats), "resultLatency": stats(resultLatency)]
    try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("history-interaction-performance.json"), options: .atomic)
    for name in actions.keys.sorted() {
        let sorted = actions[name]!.sorted(), painted = frames[name]!.sorted()
        print(String(format: "TIMING: %@ action median %.1f p95 %.1f max %.1f; painted median %.1f p95 %.1f max %.1f ms", name,
            sorted[sorted.count / 2], sorted[Int(Double(sorted.count - 1) * 0.95)], sorted.last!, painted[painted.count / 2], painted[Int(Double(painted.count - 1) * 0.95)], painted.last!))
    }
    window.orderOut(nil)
    try runHistorySearchSemanticsChecks()
    check(actions["typed search"]!.sorted()[Int(Double(actions["typed search"]!.count - 1) * 0.95)] < 16,
          "5000-entry typed search returns to the event loop within one frame")
    check(resultLatency.sorted()[Int(Double(resultLatency.count - 1) * 0.95)] < 100, "typed search paints complete results within 100 ms at p95")
    check(frames.filter { $0.key.contains("wheel") }.values.allSatisfy { samples in samples.sorted()[Int(Double(samples.count - 1) * 0.95)] < 33 },
          "5000-entry history wheel scrolling paints within a smooth frame budget")
}

private func runHistorySearchSemanticsChecks() throws {
    let store = TestEnv.store("history-search-semantics")
    let image = testImage(width: 40, height: 30)
    for text in ["Straße café résumé", "İstanbul IĞDIR", "ﬃ Straße", "CAFÉ cafe\u{301}", "中文 invoice🚀", "ΜΆΪΟΣ σςΣ", "Ångström", "ＦＯＯ", "s", "ss", "sss", "ff", "ffi", "office", "Strasse", "stras", "ǰ", "J̌", "ﬀ", "fl", "ﬂ", "ẞ", "İI", "i\u{307}", "ß"] {
        var document = try CaptureDocument(image: image, logicalSize: NSSize(width: 40, height: 30), title: text)
        document.sourceApp = text == "Straße café résumé" ? "Safari 浏览器" : nil
        try store.save(document)
        try store.updateRecognizedText("OCR " + text, qrCount: 0, for: document.id)
    }
    let index = CaptureIndex(store: store)
    waitForHistory(index)
    let reference = try store.entries()
    for query in ["STRASSE", "straße", "stras", "strass", "straß", "ße", "cafe", "café", "CAFÉ", "cafe\u{301}", "i", "İ", "ı", "istanbul", "ığdır", "f", "ff", "fi", "ffi", "ﬃ", "σ", "Σ", "ς", "μαϊοσ", "中文", "invoice🚀", "ÅNGSTRÖM", "foo", "ＦＯＯ", "SAFARI", "浏览器", "café safari", "   "] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let expected = reference.filter { entry in
            let text = [entry.title, entry.recognizedText, entry.sourceApp ?? ""].joined(separator: " ")
            return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }.map(\.id)
        check(index.entries(matching: query).map(\.id) == expected, "optimized search preserves localized matching for “\(query)”")
    }
    let scans = index.fullScanCountForTesting, updated = reference[0]
    try store.updateRecognizedText("Fresh OCR token", qrCount: 0, for: updated.id)
    try store.rename(updated.id, to: "Renamed search result")
    check(index.entries(matching: "fresh token renamed").map(\.id) == [updated.id], "OCR and rename refresh the cached searchable fields")
    let inserted = try TestEnv.document(title: "Inserted search result", annotations: [])
    try store.save(inserted)
    check(index.entries(matching: "INSERTED").map(\.id) == [inserted.id], "a newly saved capture enters the optimized search immediately")
    try store.delete(updated.id)
    check(index.entries(matching: "fresh token").isEmpty && index.fullScanCountForTesting == scans, "deletion removes cached search text without rescanning history")
}
