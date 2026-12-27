import Carbon.HIToolbox
import Cocoa
import OSLog

/// AppKit's "Unable to simultaneously satisfy constraints" messages logged by this process since `date`: the views
/// each one names, by class (and identifier, when AppKit prints one: it doesn't always). AppKit breaks a constraint and carries on, so a
/// conflict never fails a check by itself; the views it squeezes can be drawn wrong.
func layoutConflicts(since date: Date) throws -> [[String]] {
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    let entries = try store.getEntries(at: store.position(date: date),
                                       matching: NSPredicate(format: "subsystem == %@ AND category == %@", "com.apple.AppKit", "Layout"))
    let name = try NSRegularExpression(pattern: #"([A-Za-z_][\w.]*):0x[0-9a-f]+"#)
    var conflicts: [[String]] = []
    // A position by date can start a little earlier, so each entry's own date is checked too.
    for case let entry as OSLogEntryLog in entries where entry.date >= date && entry.composedMessage.contains("Unable to simultaneously satisfy constraints") {
        let message = entry.composedMessage
        let views = name.matches(in: message, range: NSRange(message.startIndex..., in: message)).compactMap { match in
            Range(match.range(at: 1), in: message).map { String(message[$0]) }
        }.filter { !$0.hasSuffix("LayoutConstraint") }
        conflicts.append(Array(Set(views)).sorted())
    }
    return conflicts
}

/// The view the checks squeeze on purpose, so they know conflicts are read at all. Found by its class, which AppKit
/// always prints.
final class LayoutSqueezedOnPurpose: NSView {}

private func squeezedOnPurpose(_ views: [String]) -> Bool { views.contains { $0.hasSuffix("LayoutSqueezedOnPurpose") } }

/// Conflicts are read from the log, and a share upload badge placed by frames, as the quick overlay's cards place
/// theirs, breaks none.
func runLayoutChecks() throws {
    let start = Date()
    // Zero wide in a superview, as the badge was: its frame holds it there against the 46 points inside.
    let holder = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    let squeezed = LayoutSqueezedOnPurpose(frame: .zero)
    holder.addSubview(squeezed)
    let inside = NSView()
    inside.translatesAutoresizingMaskIntoConstraints = false
    squeezed.addSubview(inside)
    NSLayoutConstraint.activate([inside.leadingAnchor.constraint(equalTo: squeezed.leadingAnchor, constant: 8),
                                 inside.trailingAnchor.constraint(equalTo: squeezed.trailingAnchor, constant: -8),
                                 inside.widthAnchor.constraint(equalToConstant: 30)])
    holder.layoutSubtreeIfNeeded()
    let found = try layoutConflicts(since: start)
    check(found.contains(where: squeezedOnPurpose), "a view squeezed on purpose shows up as a layout conflict, so the checks would see a real one (\(found))")

    // Only the badge is laid out from here.
    let badgeStart = Date()
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    let badge = ShareUploadBadge()
    badge.translatesAutoresizingMaskIntoConstraints = true
    host.addSubview(badge)
    host.layoutSubtreeIfNeeded()
    let early = badge.frame.size
    badge.frame = ShareUploadBadge.frame(centeredAt: host.bounds.midX, top: host.bounds.maxY - 9)
    host.layoutSubtreeIfNeeded()
    let conflicts = try layoutConflicts(since: badgeStart)
    check(early == ShareUploadBadge.frame(centeredAt: 0, top: 0).size && conflicts.isEmpty,
          "an upload badge added before its card's layout already has its size, and breaks no constraints (\(early), \(conflicts))")

    // BUG-05 reproduction check: populated Tutorials and Pins pages, including empty -> populated Pins
    // (unhiding Unlock All / Close All) and shortcut changes widening PageHeaderView's actions stack.
    let suite = "ENShotTests-layout-pages-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    settings.setShortcut(nil, for: .recordSteps)
    let hotKeys = HotKeyManager(settings: settings)
    defer { hotKeys.unregisterAll() }
    let store = TestEnv.store("layout-pages")
    let guidesDir = TestEnv.temporary.appendingPathComponent("layout-pages-guides-\(UUID().uuidString)", isDirectory: true)
    var guide = TutorialDocument()
    guide.title = "Export weekly report"
    guide.steps = [TutorialStep(sequence: 0, title: "Open Reports", imagePNG: pngData(testImage()),
                                logicalSize: NSSize(width: 300, height: 200), clickPoint: NSPoint(x: 80, y: 80), isRightClick: false)]
    try guide.save(in: guidesDir)
    let pageStart = Date()
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guidesDir)
    let mainWindow = main.window!
    mainWindow.setFrame(NSRect(x: -20000, y: -20000, width: 1280, height: 800), display: false)
    mainWindow.orderFront(nil)
    defer {
        PinManager.shared.closeAll()
        mainWindow.orderOut(nil)
        mainWindow.close()
    }
    func settle(_ window: NSWindow) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    // 1. Tutorials page: open without shortcut, then add shortcut (widening Record Steps button via actionsChanged()).
    main.select(.tutorials)
    settle(mainWindow)
    settings.setShortcut(KeyCombo(kVK_ANSI_R, [.control, .option, .shift]), for: .recordSteps)
    NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    settle(mainWindow)
    // 2. Pins page: open empty (Unlock All & Close All hidden -> shrinks actions stack), then add a locked pin -> reload().
    main.select(.pins)
    settle(mainWindow)
    let pin = PinManager.shared.pin(image: NSImage(cgImage: testImage(width: 400, height: 260), size: NSSize(width: 400, height: 260)),
                                    screenRect: NSRect(x: -20000, y: -20000, width: 400, height: 260))
    pin.isLocked = true
    pin.opacity = 0.6
    pin.window?.orderOut(nil)
    settle(mainWindow)
    let pageConflicts = try layoutConflicts(since: pageStart)
    check(pageConflicts.isEmpty, "populated Tutorials and Pins pages lay out without constraint conflicts (\(pageConflicts))")
}

/// When the checks started, so a run stopped by a failed check still says which views broke constraints before it.
var layoutConflictsStart: Date?

/// The conflicts since `start`, but for the one made on purpose, each kind once with how often it happened.
private func layoutConflictSummary(since start: Date) throws -> (count: Int, text: String) {
    let conflicts = try layoutConflicts(since: start).filter { !squeezedOnPurpose($0) }
    let named = Dictionary(grouping: conflicts) { $0.joined(separator: ", ") }.map { "\($0.value.count)× [\($0.key)]" }.sorted()
    return (conflicts.count, named.joined(separator: "; "))
}

/// Every view the checks built since `start` laid out without breaking a constraint.
func runLayoutConflictChecks(since start: Date) throws {
    let summary = try layoutConflictSummary(since: start)
    check(summary.count == 0, "no view the checks built broke a layout constraint (\(summary.text))")
}

/// Before a failed check stops the run: the layout conflicts logged until then.
func noteLayoutConflictsSoFar() {
    guard let start = layoutConflictsStart, let summary = try? layoutConflictSummary(since: start) else { return }
    print("NOTE: layout conflicts before this failure: \(summary.count) (\(summary.text))")
}
