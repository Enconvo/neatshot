import Cocoa

/// Exercises real decoded thumbnails across the entire library, including AppKit's reuse pools.
func runHistoryThumbnailPerformanceChecks() throws {
    let store = TestEnv.store("history-thumbnail-soak"), now = Date(), encoder = JSONEncoder()
    let original = try CaptureDocument(image: testImage(width: 480, height: 320), logicalSize: NSSize(width: 480, height: 320), title: "Thumbnail 0")
    try store.save(original)
    for number in 1..<5000 {
        let entry = CaptureEntry(id: UUID(), title: "Thumbnail \(number)", createdAt: now.addingTimeInterval(-Double(number) * 60), updatedAt: now,
            pixelWidth: 3840, pixelHeight: 2560, recognizedText: "Thumbnail soak fixture \(number)", sourceApp: "Safari")
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
        try FileManager.default.linkItem(at: store.thumbnailURL(original.id), to: store.thumbnailURL(entry.id))
    }
    let main = MainWindowController(store: store, settings: TestEnv.settings, hotKeys: HotKeyManager(settings: TestEnv.settings),
        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("thumbnail-soak-guides"), initialPage: .library)
    let window = main.window!, library = main.library
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
    waitForHistory(main.index)
    func paint() {
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: bitmap) }
    }
    func gridImages() -> [NSImage?] {
        library.collectionView.visibleItems().map { $0.view.subviews.compactMap { $0 as? ThumbnailView }.first?.image }
    }
    func ready(_ mode: LibraryViewController.ViewMode) -> Bool {
        if mode == .grid { let images = gridImages(); return !images.isEmpty && images.allSatisfy { $0 != nil } }
        let range = library.tableView.rows(in: library.tableView.visibleRect)
        guard range.location != NSNotFound else { return false }
        let rows = (range.location..<NSMaxRange(range)).filter { library.rows.indices.contains($0) && library.rows[$0].entry != nil }
        return !rows.isEmpty && rows.allSatisfy { (library.tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) as? LibraryNameCell)?.thumb.image != nil }
    }
    func settle(_ mode: LibraryViewController.ViewMode) -> Bool {
        let until = Date(timeIntervalSinceNow: 3)
        while !ready(mode) && Date() < until { autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) } }
        return ready(mode)
    }
    library.setViewMode(.grid); autoreleasepool { paint() }
    check(settle(.grid), "the initial visible grid finishes loading actual thumbnails")
    /// Earlier suites in the same process return (or touch) hundreds of MiB lazily, in single steps either way.
    /// The lowest reading over a second after a short settle is what this soak is actually holding.
    func settledFootprint() -> Int {
        let until = Date(timeIntervalSinceNow: 1)
        while Date() < until { autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) } }
        var lowest = Int.max
        for _ in 0..<20 {
            autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
            lowest = min(lowest, thumbnailFootprint())
        }
        return lowest
    }
    let baseline = settledFootprint()
    check(baseline > 0, "the soak measures the process physical memory footprint")
    var measurements: [[String: Any]] = [], frameTimes: [String: [Double]] = [:], seen = Set<UUID>()
    var peak = baseline, allReady = true, identitiesCorrect = true, bounded = true
    let started = CFAbsoluteTimeGetCurrent()
    let passCount = 8
    /// One full sweep of `mode`, down on even passes and up on odd ones; returns each viewport's paint time in ms.
    func sweep(_ mode: LibraryViewController.ViewMode, pass: Int) -> (times: [Double], viewports: Int) {
        autoreleasepool { library.setViewMode(mode); paint() }
        let view: NSView = mode == .grid ? library.collectionView : library.tableView
        let scroll = view.enclosingScrollView!
        let height = max(0, view.frame.height - scroll.contentView.bounds.height)
        let count = max(1, Int(ceil(height / (scroll.contentView.bounds.height * 0.8))))
        var times: [Double] = []
        for step in 0...count {
            autoreleasepool {
                let fraction = CGFloat(step) / CGFloat(count)
                let start = CFAbsoluteTimeGetCurrent()
                scroll.contentView.scroll(to: NSPoint(x: 0, y: height * (pass % 2 == 0 ? fraction : 1 - fraction)))
                scroll.reflectScrolledClipView(scroll.contentView)
                paint()
                times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
                // Match NSApplication's per-event autorelease pool, including asynchronous image delivery.
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
                if step % 40 == 0 || step == count {
                    allReady = settle(mode) && allReady
                    if mode == .grid {
                        let items = library.collectionView.visibleItems().compactMap { $0 as? LibraryItem }
                        bounded = bounded && items.count < 100
                        for path in library.collectionView.indexPathsForVisibleItems() {
                            let expected = library.sections[path.section].entries[path.item].id
                            identitiesCorrect = identitiesCorrect && (library.collectionView.item(at: path) as? LibraryItem)?.entryID == expected
                        }
                    } else {
                        let range = library.tableView.rows(in: library.tableView.visibleRect)
                        bounded = bounded && range.length < 100
                        for row in range.location..<NSMaxRange(range) {
                            guard library.rows.indices.contains(row), let entry = library.rows[row].entry else { continue }
                            identitiesCorrect = identitiesCorrect && (library.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? LibraryNameCell)?.entryID == entry.id
                        }
                    }
                    peak = max(peak, thumbnailFootprint())
                }
                if mode == .grid { seen.formUnion(library.collectionView.visibleItems().compactMap { ($0 as? LibraryItem)?.entryID }) }
            }
        }
        return (times, count + 1)
    }
    var passFootprints: [Int] = []
    for pass in 0..<passCount {
        for mode in [LibraryViewController.ViewMode.grid, .list] {
            let result = sweep(mode, pass: pass)
            frameTimes["\(mode)", default: []] += result.times
            let memory = thumbnailFootprint()
            measurements.append(["pass": pass + 1, "mode": "\(mode)", "footprintBytes": memory, "viewports": result.viewports])
            print(String(format: "TIMING: thumbnail pass %d %@ footprint %.1f MiB peak %.1f MiB", pass + 1, "\(mode)", Double(memory) / 1048576, Double(peak) / 1048576))
            fflush(stdout)
        }
        passFootprints.append(settledFootprint())
    }
    // A thumbnail leak grows with every sweep; memory from earlier suites moves in one step. So the late bound sums
    // the increases from pass 2 on and leaves out the single largest; the peak ceiling still catches one big jump.
    let increases = zip(passFootprints.dropFirst(2), passFootprints.dropFirst()).map { max(0, $0 - $1) }
    let repeatedGrowth = increases.reduce(0, +) - (increases.max() ?? 0)
    print("MEMORY: thumbnail soak settled footprint per pass " + passFootprints.map { String(format: "%.1f", Double($0) / 1048576) }.joined(separator: ", ")
          + String(format: " MiB; baseline %.1f, peak %.1f, repeated growth %.1f MiB", Double(baseline) / 1048576, Double(peak) / 1048576, Double(repeatedGrowth) / 1048576))
    func p95(_ values: [Double]) -> Double { let sorted = values.sorted(); return sorted[Int(Double(sorted.count - 1) * 0.95)] }
    // A busy shared machine can slow one sweep; a mode is slow only if a second measurement is too.
    var paintsInTime = true
    for mode in [LibraryViewController.ViewMode.grid, .list] {
        let first = p95(frameTimes["\(mode)"]!)
        guard first >= 33 else { continue }
        let again = p95(sweep(mode, pass: 0).times)
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        print(String(format: "TIMING: %@ scrolling p95 %.1f ms, measured again %.1f ms, load average %.2f %.2f %.2f", "\(mode)", first, again, load[0], load[1], load[2]))
        paintsInTime = paintsInTime && again < 33
    }
    let stats = frameTimes.mapValues { values -> [String: Any] in
        let sorted = values.sorted()
        return ["count": values.count, "medianMS": sorted[sorted.count / 2], "p95MS": sorted[Int(Double(sorted.count - 1) * 0.95)], "maxMS": sorted.last!]
    }
    let report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "recordCount": 5000, "visitedRecords": seen.count,
        "durationSeconds": CFAbsoluteTimeGetCurrent() - started,
        "baselineFootprintBytes": baseline, "peakFootprintBytes": peak, "passes": measurements, "frames": stats,
        "settledPassFootprintBytes": passFootprints, "repeatedGrowthBytes": repeatedGrowth]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("history-thumbnail-performance.json"), options: .atomic)
    check(seen.count == 5000 && identitiesCorrect, "\(passCount) full grid/list sweeps visit every record without mixed cell identities")
    check(allReady && bounded, "visible thumbnails finish loading throughout the soak with bounded cells")
    check(peak - baseline < 112 << 20 && repeatedGrowth < 48 << 20, "thumbnail memory stays bounded through repeated full-library scrolling")
    check(paintsInTime, "sustained grid/list scrolling paints within 33 ms at p95")
    window.orderOut(nil)
}

func runHistoryThumbnailLifecycleChecks() throws {
    let store = TestEnv.store("thumbnail-lifecycle"), document = try TestEnv.document()
    try store.save(document)
    let entry = store.entry(document.id)!
    // A reused item may wait in AppKit's pool for a long time before configure is called again.
    let item = LibraryItem(); _ = item.view
    item.configure(entry, pinned: false)
    item.setThumbnail(ThumbnailLoader.decode(store.thumbnailURL(document.id))!.image)
    let pending = BlockOperation()
    item.thumbnailLoad = pending
    item.prepareForReuse()
    check(item.view.subviews.compactMap { $0 as? ThumbnailView }.first?.image == nil && pending.isCancelled,
          "grid reuse releases decoded thumbnail pixels and cancels loading while waiting in AppKit's reuse pool")
    let gridLoad = BlockOperation(), listLoad = BlockOperation()
    autoreleasepool {
        let temporary = LibraryItem()
        temporary.thumbnailLoad = gridLoad
        let cell = LibraryNameCell()
        cell.thumbnailLoad = listLoad
    }
    check(gridLoad.isCancelled && listLoad.isCancelled, "discarding grid and list cells cancels their obsolete thumbnail requests")

    let main = MainWindowController(store: store, settings: TestEnv.settings, hotKeys: HotKeyManager(settings: TestEnv.settings),
        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("thumbnail-lifecycle-guides"), initialPage: .library)
    let window = main.window!, library = main.library
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
    waitForHistory(main.index)
    library.setViewMode(.list); window.contentView!.layoutSubtreeIfNeeded()
    let row = library.rows.firstIndex { $0.entry?.id == entry.id }!
    let cell = library.tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as! LibraryNameCell
    let until = Date(timeIntervalSinceNow: 3)
    while cell.thumb.image == nil && Date() < until { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
    check(cell.thumb.image.map { max($0.size.width, $0.size.height) <= 96 } == true,
          "48-point list thumbnails decode at no more than 96 pixels for Retina instead of retaining grid-size pixels")
    library.setViewMode(.grid); window.contentView!.layoutSubtreeIfNeeded()
    let gridItem = library.collectionView.item(at: IndexPath(item: 0, section: 0)) as! LibraryItem
    let thumb = gridItem.view.subviews.compactMap { $0 as? ThumbnailView }.first!
    let gridUntil = Date(timeIntervalSinceNow: 3)
    while thumb.image == nil && Date() < gridUntil { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
    check(thumb.image.map { max($0.size.width, $0.size.height) == 480 } == true,
          "switching back to the grid retains sharp thumbnails instead of reusing the small list representation")
    window.orderOut(nil)
}

func runHistoryThumbnailCacheChecks() throws {
    final class Reference { weak var image: NSImage? }
    let loader = ThumbnailLoader(), store = TestEnv.store("thumbnail-cache-budget")
    let source = store.directory.appendingPathComponent("source.png")
    try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
    try pngData(testImage(width: 480, height: 320)).write(to: source)
    let references = (0..<800).map { _ in Reference() }, version = Date()
    var completed = 0, allValid = true
    for number in references.indices {
        let url = store.directory.appendingPathComponent("\(number).png")
        try FileManager.default.linkItem(at: source, to: url)
        loader.load(url, version: version, maxPixelSize: 96) { image in
            references[number].image = image
            allValid = allValid && Thread.isMainThread && image?.size.width == 96
            completed += 1
        }
    }
    let until = Date(timeIntervalSinceNow: 10)
    while completed < references.count && Date() < until {
        autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    }
    autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    let retained = references.filter { $0.image != nil }.count
    print("TIMING: retained small thumbnail cache images \(retained) of \(references.count)")
    check(completed == references.count && allValid, "thumbnail budget checks load real downsampled images on main-thread callbacks")
    check(retained <= 256, "small-thumbnail caching bounds object count as well as decoded pixel cost")
    let largeLoader = ThumbnailLoader(), large = (0..<128).map { _ in Reference() }
    for number in large.indices {
        autoreleasepool {
            large[number].image = largeLoader.image(source, version: version.addingTimeInterval(Double(number)))
        }
    }
    let retainedLarge = large.filter { $0.image != nil }.count
    print("TIMING: retained grid thumbnail cache images \(retainedLarge) of \(large.count)")
    check(retainedLarge <= 96, "grid thumbnails are evicted by the pixel budget before reaching the object-count limit")
}

private func thumbnailFootprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}
