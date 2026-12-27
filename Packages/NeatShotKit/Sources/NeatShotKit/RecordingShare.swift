import Cocoa

/// Copies of recordings with their edit applied (the pointer recorded as data, a trim), kept beside the recording in
/// history as `shared.mp4`, so a Copy, a drag and a Save of the same recording export it once. A copy whose edit
/// changed is made again. At most `limit` are kept, none older than `maxAge`. Main thread.
enum RecordingShareCache {
    static let fileName = "shared.mp4"
    /// The edit the copy was made with.
    static let editFileName = "shared.json"
    static var limit = 10
    static var maxAge: TimeInterval = 7 * 24 * 60 * 60
    /// How long an export may take before a pill shows how far it is, with Cancel.
    static var noticeDelay: TimeInterval = 0.3

    /// One export of a recording with its edit, and the hand-offs waiting for it. Main thread.
    final class Job {
        fileprivate var completions: [(Result<URL, Error>) -> Void]
        /// How far the export is, 0…1.
        private(set) var fraction: Double = 0
        private(set) var isCancelled = false
        private var stop: (() -> Void)?

        fileprivate init(_ completion: @escaping (Result<URL, Error>) -> Void) { completions = [completion] }

        /// The export's progress, for the pill.
        func report(_ fraction: Double) {
            guard !isCancelled else { return }
            self.fraction = max(0, min(1, fraction))
            RecordingShareCache.refreshPill()
        }

        /// What stops the export when the user cancels: at once if they already did.
        func onCancel(_ stop: @escaping () -> Void) {
            if isCancelled { stop() } else { self.stop = stop }
        }

        /// Everyone waiting hears `VideoExportError.cancelled` now; the export's own result is dropped when it comes.
        fileprivate func cancel() {
            guard !isCancelled else { return }
            isCancelled = true
            let stop = self.stop, completions = self.completions
            self.stop = nil
            self.completions = []
            stop?()
            completions.forEach { $0(.failure(VideoExportError.cancelled)) }
        }
    }

    private struct Key: Hashable { var folder: URL; var edit: Data }
    private static var jobs: [Key: Job] = [:]
    /// The job whose export is starting: `RecordingHooks.exportEdited` reports its progress to it and gives it a way to
    /// stop. Only set while the hook is called.
    private(set) static var starting: Job?
    private static var pill: RecordingSharePill?
    /// Whether the pill is due: the export has taken longer than `noticeDelay`.
    private static var showsPill = false
    private static let queue = DispatchQueue(label: "ENShot.RecordingShareCache", qos: .utility)

    /// Requests waiting for an export (tests).
    static var isExporting: Bool { !jobs.isEmpty }

    /// The pill while it shows, which a recording started meanwhile leaves out.
    static var pillWindow: NSWindow? { pill?.window.flatMap { $0.isVisible ? $0 : nil } }

    #if DEBUG
    static var pillForTesting: RecordingSharePill? { pill }
    #endif

    /// The recording with `edit` applied: the kept copy while it is current (the same edit, and the same `variant` of
    /// how it is encoded), otherwise exported now; requests made meanwhile wait for the same export. While it takes,
    /// a pill shows how far it is, and its Cancel fails every request with `VideoExportError.cancelled`. The file
    /// belongs to the cache: callers copy it, never move or delete it. `completion` runs on the main thread.
    static func file(for id: UUID, edit: VideoEdit, variant: String = "", store: CaptureStore, export: @escaping RecordingHooks.Export,
                     completion: @escaping (Result<URL, Error>) -> Void) {
        guard let source = store.mediaURL(id) else { return completion(.failure(CocoaError(.fileNoSuchFile))) }
        let folder = store.folder(id)
        let file = folder.appendingPathComponent(fileName), stamp = folder.appendingPathComponent(editFileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard var encoded = try? encoder.encode(edit) else { return completion(.failure(CocoaError(.coderInvalidValue))) }
        encoded.append(contentsOf: Data(("\n" + variant).utf8))
        let key = Key(folder: folder, edit: encoded)
        if (try? Data(contentsOf: stamp)) == encoded, FileManager.default.fileExists(atPath: file.path) {
            // The most recently used are the ones kept.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return completion(.success(file))
        }
        if let job = jobs[key] { job.completions.append(completion); return }
        let job = Job(completion)
        jobs[key] = job
        showPillIfStillExporting()
        func isSource(_ url: URL) -> Bool { url.standardizedFileURL.resolvingSymlinksInPath() == source.standardizedFileURL.resolvingSymlinksInPath() }
        starting = job
        export(source, edit) { result in
            // Cancelled: everyone waiting was told, and what comes too late is dropped.
            guard jobs[key] === job else {
                if case .success(let exported) = result, !isSource(exported) { try? FileManager.default.removeItem(at: exported) }
                return
            }
            jobs[key] = nil
            let kept = result.map { exported -> URL in
                // A hook that hands back the recording itself has nothing to keep.
                guard !isSource(exported) else { return exported }
                do {
                    // A copy being handed out keeps its file open; history may be on another volume than the export.
                    try? FileManager.default.removeItem(at: stamp)
                    try? FileManager.default.removeItem(at: file)
                    try FileManager.default.moveItem(at: exported, to: file)
                    try encoded.write(to: stamp, options: .atomic)
                    purge(in: store.directory)
                    return file
                } catch {
                    // The recording was deleted meanwhile, or the disk is full: the export is still good, and is left
                    // in the temporary folder for every request waiting for it.
                    return exported
                }
            }
            refreshPill()
            job.completions.forEach { $0(kept) }
        }
        if starting === job { starting = nil }
    }

    /// An export that hands a recording out without being kept (Copy Without Sound) shows in the pill and stops with its
    /// Cancel too: the export calls the `completion` returned, which reaches `done` once, or never after a Cancel.
    static func track(_ done: @escaping (Result<URL, Error>) -> Void) -> (job: Job, completion: (Result<URL, Error>) -> Void) {
        let key = Key(folder: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString), edit: Data())
        let job = Job(done)
        jobs[key] = job
        showPillIfStillExporting()
        return (job, { result in
            guard jobs[key] === job else {
                if case .success(let exported) = result { try? FileManager.default.removeItem(at: exported) }
                return
            }
            jobs[key] = nil
            refreshPill()
            job.completions.forEach { $0(result) }
        })
    }

    /// Stops every export being prepared (the pill's Cancel): whoever waits gets `VideoExportError.cancelled`.
    static func cancelAll() {
        let cancelled = Array(jobs.values)
        jobs.removeAll()
        refreshPill()
        cancelled.forEach { $0.cancel() }
    }

    /// Removes a recording's copy, when its edit changed.
    static func remove(in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(editFileName))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(fileName))
    }

    /// Keeps the `limit` most recently used copies in history, none older than `maxAge`. In the background.
    static func purge(in directory: URL, now: Date = Date(), completion: (() -> Void)? = nil) {
        let limit = self.limit, maxAge = self.maxAge
        queue.async {
            let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let copies = folders.compactMap { folder -> (folder: URL, used: Date)? in
                let file = folder.appendingPathComponent(fileName)
                guard let used = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
                return (folder, used)
            }.sorted { $0.used > $1.used }
            for (index, copy) in copies.enumerated() where index >= limit || now.timeIntervalSince(copy.used) > maxAge {
                remove(in: copy.folder)
            }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    /// Immediate feedback for an export someone waits for; skipped when it is done before anyone would notice.
    private static func showPillIfStillExporting() {
        DispatchQueue.main.asyncAfter(deadline: .now() + noticeDelay) {
            guard !jobs.isEmpty, !showsPill else { return }
            showsPill = true
            refreshPill()
        }
    }

    fileprivate static func refreshPill() {
        guard !jobs.isEmpty else {
            showsPill = false
            pill?.hide()
            return
        }
        guard showsPill else { return }
        let pill = self.pill ?? RecordingSharePill(cancel: cancelAll)
        self.pill = pill
        pill.show(fraction: jobs.values.map(\.fraction).reduce(0, +) / Double(jobs.count), count: jobs.count)
    }
}

/// A pill near the bottom of the screen, where the "Video Copied" toast then appears, while recordings are drawn with
/// their edit for a hand-off: how far, and Cancel. Above a toast or a link's upload pill that is there already, or
/// that comes over it; a toast shown while it's there goes above it.
final class RecordingSharePill {
    private var panel: HUDPanel?
    /// Where its middle is while it shows, so it stays there as it grows and shrinks.
    private var center: CGFloat = 0
    private let label = makeLabel("", size: 13, weight: .medium, color: Theme.hudText)
    private let percent = makeLabel("", size: 12, color: Theme.hudSecondaryText)
    private let bar = ProgressLine()
    private let cancel: () -> Void

    #if DEBUG
    var isVisibleForTesting: Bool { panel?.isVisible == true }
    var titleForTesting: String { label.stringValue }
    var percentForTesting: String { percent.stringValue }
    var isSweepingForTesting: Bool { bar.isSweepingForTesting }
    var frameForTesting: NSRect? { panel?.frame }
    func cancelForTesting() { cancelPressed() }
    #endif

    init(cancel: @escaping () -> Void) { self.cancel = cancel }

    var window: NSWindow? { panel }

    /// The pills that show how far something being handed out is, this one and a link's upload, while they're on
    /// screen: they stay until it's done, so a toast goes above them.
    static var progressPills: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && ["recording.share.progress", "share.progress"].contains($0.contentView?.identifier?.rawValue ?? "") }
    }

    /// `frame` moved up just above those of `others` it would cover, 8 points apart.
    static func lifted(_ frame: NSRect, above others: [NSRect]) -> NSRect {
        var frame = frame
        // The lowest first, so a stack of them is climbed in one pass.
        for other in others.sorted(by: { $0.minY < $1.minY }) where other.intersects(frame) { frame.origin.y = other.maxY + 8 }
        return frame
    }

    /// At 1 every frame is drawn and the file is being finished, which takes a moment for a long recording: it says so,
    /// the bar sweeping, as the export sheet does, so a full bar never looks stuck.
    func show(fraction: Double, count: Int) {
        let panel = self.panel ?? makePanel()
        let finishing = fraction >= 1
        label.stringValue = count == 1 ? L("Preparing the video…") : L("Preparing %d videos…", count)
        percent.stringValue = finishing ? L("Finishing…") : NumberFormatter.localizedString(from: NSNumber(value: fraction), number: .percent)
        bar.fraction = CGFloat(fraction)
        bar.isIndeterminate = finishing
        // As wide as what it says, within bounds.
        panel.contentView?.layoutSubtreeIfNeeded()
        let width = min(480, max(340, (panel.contentView?.fittingSize.width ?? 340).rounded(.up)))
        let others = NSApp.windows.filter { $0 !== panel && $0 is HUDPanel && $0.isVisible && $0.alphaValue > 0.01 }.map(\.frame)
        guard !panel.isVisible else {
            // Where it is, centered there, unless something came over it since (a link's upload pill): then above that.
            let frame = Self.lifted(NSRect(x: (center - width / 2).rounded(), y: panel.frame.minY, width: width, height: 44), above: others)
            if frame != panel.frame { panel.setFrame(frame, display: true) }
            return
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            center = visible.midX
            let frame = NSRect(x: (center - width / 2).rounded(), y: visible.minY + 72, width: width, height: 44)
            panel.setFrame(Self.lifted(frame, above: others), display: true)
        }
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel.contentView ?? panel, notification: .announcementRequested,
                             userInfo: [.announcement: label.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func hide() { panel?.orderOut(nil) }

    @objc private func cancelPressed() { cancel() }

    private func makePanel() -> HUDPanel {
        let panel = HUDPanel(size: NSSize(width: 340, height: 44), level: .statusBar)
        panel.sharingType = .none
        let background = HUDView()
        background.cornerRadius = 22
        background.identifier = NSUserInterfaceItemIdentifier("recording.share.progress")
        background.toolTip = L("Drawing the pointer and your edits into a copy to share. You can keep working.")
        panel.contentView = background
        let icon = NSImageView(image: NSImage.symbol("film", size: 12, weight: .bold) ?? NSImage())
        icon.contentTintColor = Theme.hudText
        icon.setAccessibilityElement(false)
        percent.font = Theme.digits(12)
        percent.alignment = .right
        // Wider for "Finishing…".
        percent.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        percent.setContentHuggingPriority(.required, for: .horizontal)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
        bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let button = SymbolButton(symbol: "xmark", label: L("Cancel"), style: .hud, side: 22, target: self, action: #selector(cancelPressed))
        button.pointSize = 10
        button.identifier = NSUserInterfaceItemIdentifier("recording.share.cancel")
        label.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView.horizontal([icon, label, bar, percent, button], spacing: 10)
        background.addSubview(row)
        row.pinEdges(to: background, insets: NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 10))
        panel.title = L("Preparing the video…")
        self.panel = panel
        return panel
    }
}

extension VideoEdit {
    /// Whether the edit only draws the pointer, clicks and keys recorded beside the video, so the recording as it was
    /// captured is the next best thing when that can't be drawn. Not with the camera's bubble: the recording as
    /// captured has no camera at all.
    var onlyDrawsRecordedData: Bool {
        guard bubble?.shows != true else { return false }
        var plain = self
        plain.cursor = nil
        plain.clicks = nil
        plain.keys = nil
        plain.hiddenKeys = []
        plain.bubble = nil
        return plain.isIdentity && !isIdentity
    }
}
