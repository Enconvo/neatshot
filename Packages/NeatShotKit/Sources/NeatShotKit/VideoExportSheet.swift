import Cocoa

/// The sheet a video editor's export runs in: how far it has got, about how long is left, and Cancel; then, for a file,
/// what was made, with Show in Finder, Copy and Done. Esc cancels, or closes once finished.
final class VideoExportSheet: NSWindow {
    var onCancel: (() -> Void)?
    var onReveal: (() -> Void)?
    var onCopy: (() -> Void)?
    var onDone: (() -> Void)?
    private(set) var isFinished = false

    private let icon = NSImageView()
    private let heading = makeLabel("", size: 15, weight: .bold)
    private let fileName = makeLabel("", size: 12, color: Theme.secondaryText)
    private let progressLine = ProgressLine()
    private let percent = makeLabel("", size: 12)
    private let remaining = makeLabel("", size: 12, color: Theme.secondaryText)
    private let detail = makeLabel("", size: 12, color: Theme.secondaryText)
    private let cancelButton = ENButton(L("Cancel"), style: .secondary)
    private let revealButton = ENButton(L("Show in Finder"), style: .secondary, symbol: "folder")
    private let copyButton = ENButton(L("Copy"), style: .secondary, symbol: "doc.on.doc")
    private let doneButton = ENButton(L("Done"), style: .primary)
    private var progressViews: [NSView] = []
    private var finishedViews: [NSView] = []
    private let started = Date()

    init(title: String, fileName name: String) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        build(title: title, name: name)
    }

    private func build(title: String, name: String) {
        let root = VideoEditorPane(fill: VideoEditorStyle.panel, bottomLine: false)
        contentView = root
        heading.stringValue = title
        RecUI.identify(heading, "video.exportSheet.title")
        fileName.stringValue = name
        fileName.lineBreakMode = .byTruncatingMiddle
        fileName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        RecUI.identify(fileName, "video.exportSheet.name")
        icon.image = NSImage.symbol("checkmark.circle.fill", size: 18, weight: .semibold)?.tinted(Theme.successText)
        icon.setAccessibilityElement(false)
        icon.isHidden = true
        progressLine.trackColor = Theme.fill
        progressLine.translatesAutoresizingMaskIntoConstraints = false
        progressLine.heightAnchor.constraint(equalToConstant: 6).isActive = true
        percent.font = Theme.mono(12, .semibold)
        RecUI.identify(percent, "video.exportSheet.percent")
        RecUI.identify(remaining, "video.exportSheet.remaining")
        detail.font = Theme.mono(12)
        detail.lineBreakMode = .byTruncatingTail
        RecUI.identify(detail, "video.exportSheet.detail")
        for (button, identifier, action) in [(cancelButton, "video.exportSheet.cancel", { [weak self] in self?.onCancel?() }),
                                             (revealButton, "video.exportSheet.reveal", { [weak self] in self?.onReveal?() }),
                                             (copyButton, "video.exportSheet.copy", { [weak self] in self?.onCopy?() }),
                                             (doneButton, "video.exportSheet.done", { [weak self] in self?.onDone?() })] as [(ENButton, String, () -> Void)] {
            RecUI.identify(button, identifier)
            ClosureTarget.shared.register(button, action)
        }
        doneButton.keyEquivalent = "\r"
        copyButton.toolTip = L("Copies the file, to paste into a message or another app")

        let titleRow = NSStackView.horizontal([icon, heading], spacing: 8)
        let numbers = NSStackView.horizontal([percent, Spacer(minWidth: 12), remaining], spacing: 0)
        let progressButtons = NSStackView.horizontal([Spacer(minWidth: 0), cancelButton], spacing: 8)
        let finishedButtons = NSStackView.horizontal([revealButton, copyButton, Spacer(minWidth: 12), doneButton], spacing: 8)
        progressViews = [progressLine, numbers, progressButtons]
        finishedViews = [detail, finishedButtons]
        finishedViews.forEach { $0.isHidden = true }
        let stack = NSStackView.vertical([titleRow, fileName, progressLine, numbers, detail, progressButtons, finishedButtons], spacing: 8)
        stack.setCustomSpacing(14, after: fileName)
        stack.setCustomSpacing(18, after: numbers)
        stack.setCustomSpacing(18, after: detail)
        for view in [fileName, progressLine, numbers, detail, progressButtons, finishedButtons] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        root.addSubview(stack)
        stack.pinEdges(to: root, insets: NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22))
        root.widthAnchor.constraint(equalToConstant: 400).isActive = true
        setProgress(0)
    }

    /// Shows how far the export has got (0…1), and once it can tell, about how long is left. At 1 every frame is
    /// written and the file is being finished, which takes a moment for a long MP4: it says so, the bar sweeping, so a
    /// full bar never looks stuck.
    func setProgress(_ fraction: Double) {
        let value = min(max(0, fraction.isFinite ? fraction : 0), 1)
        let finishing = value >= 1
        progressLine.fraction = CGFloat(value)
        progressLine.isIndeterminate = finishing
        percent.stringValue = finishing ? L("Finishing…") : "\(Int((value * 100).rounded()))%"
        progressLine.setAccessibilityValue(percent.stringValue)
        let elapsed = Date().timeIntervalSince(started)
        // Early guesses swing widely: none until a twentieth is done and a second has gone by.
        guard value >= 0.05, !finishing, elapsed >= 1 else { remaining.stringValue = finishing ? "" : L("Estimating time left…"); return }
        let left = elapsed * (1 - value) / value
        remaining.stringValue = left < 60 ? L("About %d s left", max(1, Int(left.rounded()))) : L("About %d min left", Int((left / 60).rounded()))
    }

    /// Turns the sheet into what was made: `detail` reads like "4.2 MB · 00:03.0 · 1920 × 1080 · H.264".
    func showFinished(title: String, detail text: String) {
        isFinished = true
        heading.stringValue = title
        detail.stringValue = text
        icon.isHidden = false
        progressLine.isIndeterminate = false
        progressViews.forEach { $0.isHidden = true }
        finishedViews.forEach { $0.isHidden = false }
        makeFirstResponder(doneButton)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: title + ", " + text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if isFinished { onDone?() } else { onCancel?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    #if DEBUG
    var percentForTesting: String { percent.stringValue }
    var isSweepingForTesting: Bool { progressLine.isSweepingForTesting }
    var remainingForTesting: String { remaining.stringValue }
    var detailForTesting: String { detail.stringValue }
    var titleForTesting: String { heading.stringValue }
    #endif
}
