import AVFoundation
import Cocoa

// The video editor's timeline and its small views: ruler, filmstrip with the trim handles, the zoom and speed lanes,
// the sound tracks and the playhead, plus the media they show (filmstrip frames and waveforms).

/// The editor's always-dark look, after the recording bar's.
enum VideoEditorStyle {
    /// Behind the preview.
    static let stage = NSColor(hex: 0x0F1114)
    /// Header, inspector and timeline.
    static let panel = NSColor(hex: 0x181A1F)
    /// Lanes, cards and wells on a panel.
    static let raised = NSColor(hex: 0x20232A)
    static let zoomFill = NSColor(hex: 0x3B2F7E)
    static let zoomChosen = NSColor(hex: 0x5B47CF)
    static let zoomMark = NSColor(hex: 0xB0A3FF)
    static let speedFill = NSColor(hex: 0x12474A)
    static let speedChosen = NSColor(hex: 0x14837C)
    static let speedMark = NSColor(hex: 0x6EE7D8)
    static let hideFill = NSColor(hex: 0x2E3440)
    static let hideChosen = NSColor(hex: 0x4C566A)
    static let hideMark = NSColor(hex: 0xC7D0DC)
    static let maskFill = NSColor(hex: 0x173A5E)
    static let maskChosen = NSColor(hex: 0x2368AD)
    static let maskMark = NSColor(hex: 0x86C8FF)
    static let keyFill = NSColor(hex: 0x4A3912)
    static let keyMark = NSColor(hex: 0xFFC857)
    static let captionFill = NSColor(hex: 0x4A2440)
    static let captionChosen = NSColor(hex: 0x8A3A78)
    static let captionMark = NSColor(hex: 0xFF9BD8)
    static let cutFill = NSColor(hex: 0xE5484D, alpha: 0.22)
    static let cutMark = NSColor(hex: 0xFF7A7F)
    static let playhead = Theme.annotationRed
    /// The line an edge snaps to.
    static let snap = NSColor(hex: 0xFFD166)
    /// A moment flagged while recording.
    static let marker = NSColor(hex: 0x7BD88F)
}

// MARK: - Timeline

/// Ruler, filmstrip, zooms, speed-ups, masks, parts with the pointer hidden, the keys pressed, the captions, the two sound tracks,
/// trim handles and playhead. Drag a handle to trim, a zoom, speed-up, mask, hidden part or cut to move or resize it,
/// click an empty lane to add a zoom, a speed-up, a mask or a hidden part, a key to hide or show it, ⌥-drag across the
/// filmstrip to cut that part, anywhere else to scrub.
/// Dragged edges snap to the playhead, the trim, the other edges and the moments flagged while recording; ⌘ drags
/// freely. Pinch or ⌘-scroll to see less of the recording at a time, scroll to move along it.
final class VideoTimelineView: NSView {
    static let handleWidth: CGFloat = 12
    static let rulerRect = NSRect(x: 0, y: 0, width: 0, height: 18)
    static let filmRect = NSRect(x: 0, y: 26, width: 0, height: 50)
    static let zoomRect = NSRect(x: 0, y: 82, width: 0, height: 28)
    static let speedRect = NSRect(x: 0, y: 116, width: 0, height: 28)
    /// The lanes below, all shown; `laneRect` gives where each is with some left out.
    static let maskRect = NSRect(x: 0, y: 150, width: 0, height: 28)
    static let pointerRect = NSRect(x: 0, y: 184, width: 0, height: 28)
    static let keysRect = NSRect(x: 0, y: 218, width: 0, height: 28)
    static let captionsRect = NSRect(x: 0, y: 252, width: 0, height: 28)
    static let microphoneRect = NSRect(x: 0, y: 286, width: 0, height: 32)
    static let systemRect = NSRect(x: 0, y: 324, width: 0, height: 32)
    /// With every lane shown.
    static let height: CGFloat = 356

    /// The lanes left out when they have nothing to show, so the preview gets their room. Zoom and Speed always show:
    /// they're where zooms and speed-ups are added. Masks show once there's one, or while the Mask tab is open;
    /// captions once they're made.
    enum OptionalLane: CaseIterable {
        case masks, pointer, keys, captions, microphone, system
        var fullRect: NSRect {
            switch self {
            case .masks: return VideoTimelineView.maskRect
            case .pointer: return VideoTimelineView.pointerRect
            case .keys: return VideoTimelineView.keysRect
            case .captions: return VideoTimelineView.captionsRect
            case .microphone: return VideoTimelineView.microphoneRect
            case .system: return VideoTimelineView.systemRect
            }
        }
    }
    /// The shortest clip the handles allow.
    static let minimumLength: TimeInterval = 0.1
    /// How close to a zoom's or speed-up's end the pointer must be to resize it.
    private static let edgeGrab: CGFloat = 6
    /// How close, in points, a dragged edge must come to another to snap to it.
    static let snapDistance: CGFloat = 6
    /// The least the timeline shows when zoomed all the way in.
    static let shortestView: TimeInterval = 1.5

    var duration: TimeInterval = 0 {
        didSet {
            visibleStart = 0
            visibleLength = duration
            needsDisplay = true
            updateElements()
        }
    }
    /// The part of the recording in view: all of it, or less once zoomed in.
    private(set) var visibleStart: TimeInterval = 0
    private(set) var visibleLength: TimeInterval = 0
    var start: TimeInterval = 0 { didSet { needsDisplay = true; updateElements() } }
    var end: TimeInterval = 0 { didSet { needsDisplay = true; updateElements() } }
    var playhead: TimeInterval = 0 { didSet { if playhead != oldValue { needsDisplay = true } } }
    var frames: [CGImage] = [] { didSet { needsDisplay = true } }
    /// Frames for the timeline zoomed in: `detailStep` seconds apart, each from the middle of its step, by index.
    private(set) var detailStep: TimeInterval = 0
    private var detailFrames: [Int: CGImage] = [:]
    var detailFrameCount: Int { detailFrames.count }
    /// About 10 MB of frames at most; those farthest from view go first.
    static let maximumDetailFrames = 160
    var microphone: [Float]? { didSet { needsDisplay = true } }
    var systemAudio: [Float]? { didSet { needsDisplay = true } }
    var hasMicrophone = false { didSet { needsDisplay = true } }
    var hasSystemAudio = false { didSet { needsDisplay = true } }
    var mutesMicrophone = false { didSet { needsDisplay = true } }
    var mutesSystemAudio = false { didSet { needsDisplay = true } }
    var zooms: [VideoZoom] = [] { didSet { if zooms != oldValue { needsDisplay = true; updateElements() } } }
    var selectedZoom: UUID? { didSet { if selectedZoom != oldValue { needsDisplay = true; updateElements() } } }
    var cuts: [VideoCut] = [] { didSet { if cuts != oldValue { needsDisplay = true; updateElements() } } }
    var selectedCut: UUID? { didSet { if selectedCut != oldValue { needsDisplay = true; updateElements() } } }
    var speeds: [VideoSpeed] = [] { didSet { if speeds != oldValue { needsDisplay = true; updateElements() } } }
    var selectedSpeed: UUID? { didSet { if selectedSpeed != oldValue { needsDisplay = true; updateElements() } } }
    /// Masks, which may overlap: those that do share the lane in rows.
    var masks: [VideoMask] = [] { didSet { if masks != oldValue { maskRows = Self.rows(of: masks); needsDisplay = true; updateElements() } } }
    var selectedMask: UUID? { didSet { if selectedMask != oldValue { needsDisplay = true; updateElements() } } }
    /// Each mask's row in its lane, and how many rows there are.
    private var maskRows: (rows: [UUID: Int], count: Int) = ([:], 1)
    var pointerHides: [VideoPointerHide] = [] { didSet { if pointerHides != oldValue { needsDisplay = true; updateElements() } } }
    var selectedPointerHide: UUID? { didSet { if selectedPointerHide != oldValue { needsDisplay = true; updateElements() } } }
    /// Whether a pointer is drawn, which can then be hidden in parts; if not, `pointerNote` in its lane says why.
    var canHidePointer = false { didSet { if canHidePointer != oldValue { needsDisplay = true } } }
    var pointerNote = "" { didSet { if pointerNote != oldValue { needsDisplay = true } } }
    /// The cards the recorded keys show in, each of which can be hidden; with none, `keysNote` in their lane says why.
    var keyCards: [VideoKeyCard] = [] { didSet { if keyCards != oldValue { needsDisplay = true; updateElements() } } }
    /// The moments flagged while recording (`RecordingEvents.markers`), in order, flagged on the ruler.
    var markers: [TimeInterval] = [] { didSet { if markers != oldValue { needsDisplay = true } } }
    /// The cards left out, by their first key's time.
    var hiddenKeys: [TimeInterval] = [] { didSet { if hiddenKeys != oldValue { needsDisplay = true; updateElements() } } }
    var keysNote = "" { didSet { if keysNote != oldValue { needsDisplay = true } } }
    /// The captions' lines, in seconds of the recording: each can be moved, have its ends dragged, or be double-clicked
    /// to change its words. The one at the playhead is drawn chosen.
    var captionLines: [CaptionLine] = [] { didSet { if captionLines != oldValue { needsDisplay = true; updateElements() } } }
    var frameStep: TimeInterval = 1.0 / 30
    var hiddenLanes: Set<OptionalLane> = [] {
        didSet {
            guard hiddenLanes != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            updateElements()
            window?.invalidateCursorRects(for: self)
            onLanes?()
        }
    }
    /// The lanes shown changed, and with them the timeline's height.
    var onLanes: (() -> Void)?

    var onScrub: ((TimeInterval) -> Void)?
    /// start, end, and whether the drag ended.
    var onTrim: ((TimeInterval, TimeInterval, Bool) -> Void)?
    /// The zooms while one is moved or resized, and whether the drag ended.
    var onZooms: (([VideoZoom], Bool) -> Void)?
    /// A click on a zoom (nil: on nothing).
    var onSelectZoom: ((UUID?) -> Void)?
    /// A click on the empty zoom lane, at that time.
    var onAddZoom: ((TimeInterval) -> Void)?
    /// The cuts while one is moved, resized or drawn, and whether the drag ended.
    var onCuts: (([VideoCut], Bool) -> Void)?
    /// A click on a cut (nil: on nothing).
    var onSelectCut: ((UUID?) -> Void)?
    /// "Cut Here" from the menu, at that time.
    var onAddCut: ((TimeInterval) -> Void)?
    /// The speed-ups while one is moved or resized, and whether the drag ended.
    var onSpeeds: (([VideoSpeed], Bool) -> Void)?
    /// A click on a speed-up (nil: on nothing).
    var onSelectSpeed: ((UUID?) -> Void)?
    /// A click on the empty speed lane, or "Speed Up Here" from the menu, at that time.
    var onAddSpeed: ((TimeInterval) -> Void)?
    /// A speed-up's new rate: double-clicked, chosen from its menu or stepped by VoiceOver.
    var onSpeedRate: ((UUID, Double) -> Void)?
    /// The masks while one is moved or resized, and whether the drag ended.
    var onMasks: (([VideoMask], Bool) -> Void)?
    /// A click on a mask (nil: on nothing).
    var onSelectMask: ((UUID?) -> Void)?
    /// A click on the empty mask lane, or "Mask Here" from the menu, at that time.
    var onAddMask: ((TimeInterval) -> Void)?
    /// The parts with the pointer hidden while one is moved or resized, and whether the drag ended.
    var onPointerHides: (([VideoPointerHide], Bool) -> Void)?
    /// A click on a part with the pointer hidden (nil: on nothing).
    var onSelectPointerHide: ((UUID?) -> Void)?
    /// A click on the empty pointer lane, or "Hide Pointer Here" from the menu, at that time.
    var onAddPointerHide: ((TimeInterval) -> Void)?
    /// A key card clicked, by its first key's time: hidden, or shown again.
    var onToggleKey: ((TimeInterval) -> Void)?
    /// A caption's times while it's moved or an end dragged, by its index, and whether the drag ended.
    var onCaptionTimes: ((Int, TimeInterval, TimeInterval, Bool) -> Void)?
    /// A click on a caption: the playhead goes to it.
    var onChooseCaption: ((Int) -> Void)?
    /// A double-click on a caption, or Change Text from its menu.
    var onEditCaption: ((Int) -> Void)?
    /// Remove Caption from its menu.
    var onRemoveCaption: ((Int) -> Void)?
    /// Deletes the chosen zoom, speed-up or cut, from the menu.
    var onDelete: (() -> Void)?
    /// The part in view changed (zoomed or scrolled).
    var onView: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    private enum Drag: Equatable {
        case start, end, scrub
        case zoomMove(UUID, grab: TimeInterval)
        case zoomStart(UUID)
        case zoomEnd(UUID)
        case cutMove(UUID, grab: TimeInterval)
        case cutStart(UUID)
        case cutEnd(UUID)
        case speedMove(UUID, grab: TimeInterval)
        case speedStart(UUID)
        case speedEnd(UUID)
        case hideMove(UUID, grab: TimeInterval)
        case hideStart(UUID)
        case hideEnd(UUID)
        case maskMove(UUID, grab: TimeInterval)
        case maskStart(UUID)
        case maskEnd(UUID)
        case captionMove(Int, grab: TimeInterval)
        case captionStart(Int)
        case captionEnd(Int)
        /// ⌥-dragging across the filmstrip, from where it started.
        case cutRange(from: TimeInterval)
    }
    private var drag: Drag?
    /// Where the playhead was when the drag began: dragging a cut's edge moves the playhead, which mustn't then pull it.
    private var dragPlayhead: TimeInterval = 0
    /// Where the drag began, and whether it has gone far enough from there to move anything.
    private var dragOrigin = NSPoint.zero
    private var hasMoved = false
    /// From the pointer to the trim edge of the handle grabbed, so grabbing a handle off center doesn't move it.
    private var handleGrab: CGFloat = 0
    /// How far the pointer must go before a press on a handle, zoom, speed-up or cut becomes a drag.
    private static let dragThreshold: CGFloat = 3
    private var snaps = true
    /// The time the dragged edge snapped to, shown as a line while dragging.
    private(set) var snapGuide: TimeInterval?
    /// The part being marked with ⌥, until the drag ends.
    private var pendingCut: VideoCut?
    /// Where the pointer hovers over the empty zoom, speed or pointer lane, for the "add" ghost.
    private var hoverTime: TimeInterval?
    private var hoverSpeedTime: TimeInterval?
    private var hoverHideTime: TimeInterval?
    private var hoverMaskTime: TimeInterval?
    private lazy var startElement = TrimHandleElement(timeline: self, isStart: true)
    private lazy var endElement = TrimHandleElement(timeline: self, isStart: false)
    private var zoomElements: [ZoomSegmentElement] = []
    private var cutElements: [CutSegmentElement] = []
    private var speedElements: [SpeedSegmentElement] = []
    private var hideElements: [HideSegmentElement] = []
    private var maskElements: [MaskSegmentElement] = []
    private var keyElements: [KeySegmentElement] = []
    private var captionElements: [CaptionSegmentElement] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Timeline"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: contentHeight) }

    /// Where `lane` is with `hiddenLanes` left out: the lanes after a hidden one move up; a hidden one has no height.
    func laneRect(_ lane: OptionalLane) -> NSRect {
        var y = Self.speedRect.maxY
        for each in OptionalLane.allCases {
            let full = each.fullRect, hidden = hiddenLanes.contains(each)
            if each == lane { return NSRect(x: 0, y: y + (hidden ? 0 : 6), width: 0, height: hidden ? 0 : full.height) }
            if !hidden { y += 6 + full.height }
        }
        return .zero
    }

    /// The timeline's height with the lanes shown.
    var contentHeight: CGFloat {
        OptionalLane.allCases.filter { !hiddenLanes.contains($0) }.reduce(Self.speedRect.maxY) { $0 + 6 + $1.fullRect.height }
    }

    /// Where time runs: inside the handles.
    var trackRect: NSRect { NSRect(x: Self.handleWidth, y: 0, width: max(1, bounds.width - Self.handleWidth * 2), height: bounds.height) }
    var lanesRect: NSRect { NSRect(x: trackRect.minX, y: Self.filmRect.minY, width: trackRect.width, height: contentHeight - Self.filmRect.minY) }
    var zoomLane: NSRect { lane(Self.zoomRect) }
    var speedLane: NSRect { lane(Self.speedRect) }
    var maskLane: NSRect { lane(laneRect(.masks)) }
    var pointerLane: NSRect { lane(laneRect(.pointer)) }
    var keysLane: NSRect { lane(laneRect(.keys)) }
    var captionsLane: NSRect { lane(laneRect(.captions)) }
    var microphoneLane: NSRect { lane(laneRect(.microphone)) }
    var systemLane: NSRect { lane(laneRect(.system)) }

    func x(for time: TimeInterval) -> CGFloat {
        guard duration > 0 else { return trackRect.minX }
        return trackRect.minX + CGFloat((min(max(0, time), duration) - visibleStart) / shownLength) * trackRect.width
    }

    func time(for x: CGFloat) -> TimeInterval {
        guard duration > 0 else { return 0 }
        return min(max(0, visibleStart + Double((x - trackRect.minX) / trackRect.width) * shownLength), duration)
    }

    private var shownLength: TimeInterval { visibleLength > 0 ? visibleLength : max(duration, 0.001) }

    // MARK: Zooming the timeline

    /// How many times closer than the whole recording the timeline is: 1 shows all of it.
    var magnification: Double { duration > 0 ? duration / shownLength : 1 }
    var maximumMagnification: Double { max(1, duration / Self.shortestView) }

    /// Zooms the timeline, keeping `time` where it is on screen.
    func setMagnification(_ value: Double, around time: TimeInterval) {
        guard duration > 0, value.isFinite else { return }
        let length = duration / min(max(1, value), maximumMagnification)
        let fraction = (time - visibleStart) / shownLength
        visibleLength = length
        visibleStart = clampedStart(time - fraction * length)
        viewChanged()
    }

    /// Moves along the recording by `seconds` (earlier when negative).
    func scroll(by seconds: TimeInterval) {
        let start = clampedStart(visibleStart + seconds)
        guard start != visibleStart else { return }
        visibleStart = start
        viewChanged()
    }

    /// Scrolls so `time` is in view; `paging` turns a whole view at once, as playback reaches the edge.
    func reveal(_ time: TimeInterval, paging: Bool = false) {
        guard magnification > 1.0001 else { return }
        let end = visibleStart + shownLength
        if paging {
            if time > end - shownLength * 0.02 || time < visibleStart { scroll(by: time - shownLength * 0.05 - visibleStart) }
        } else if time < visibleStart || time > end {
            scroll(by: time - shownLength / 2 - visibleStart)
        }
    }

    private func clampedStart(_ start: TimeInterval) -> TimeInterval { min(max(0, start), max(0, duration - shownLength)) }

    private func viewChanged() {
        hoverTime = nil
        needsDisplay = true
        updateElements()
        window?.invalidateCursorRects(for: self)
        onView?()
    }

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setMagnification(magnification * (1 + Double(event.magnification)), around: time(for: point.x))
    }

    override func scrollWheel(with event: NSEvent) {
        guard duration > 0 else { super.scrollWheel(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        let precise = event.hasPreciseScrollingDeltas
        if !event.modifierFlags.intersection([.command, .option]).isEmpty {
            let delta = Double(event.scrollingDeltaY) * (precise ? 1 : 12)
            setMagnification(magnification * exp(delta / 160), around: time(for: point.x))
            return
        }
        guard magnification > 1.0001 else { super.scrollWheel(with: event); return }
        // Sideways scrolling moves along; a plain wheel does too.
        let delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        scroll(by: -Double(delta) * (precise ? 1 : 12) / Double(trackRect.width) * shownLength)
    }

    /// The zoom drawn at `zoom`'s times, inset into its lane.
    func rect(of zoom: VideoZoom) -> NSRect {
        let lane = zoomLane
        return NSRect(x: x(for: zoom.start), y: lane.minY + 2, width: max(2, x(for: zoom.end) - x(for: zoom.start)), height: lane.height - 4)
    }

    /// The speed-up drawn at `speed`'s times, inset into its lane.
    func rect(of speed: VideoSpeed) -> NSRect {
        let lane = speedLane
        return NSRect(x: x(for: speed.start), y: lane.minY + 2, width: max(2, x(for: speed.end) - x(for: speed.start)), height: lane.height - 4)
    }

    /// The mask drawn at its times, inset into its lane, in its row when masks overlap.
    func rect(of mask: VideoMask) -> NSRect {
        let lane = maskLane, count = CGFloat(maskRows.count), row = CGFloat(maskRows.rows[mask.id] ?? 0)
        let height = max(0, (lane.height - 4 - (count - 1) * 2) / count)
        return NSRect(x: x(for: mask.start), y: lane.minY + 2 + row * (height + 2), width: max(2, x(for: mask.end) - x(for: mask.start)), height: height)
    }

    /// Rows for `masks` so that none in a row overlap, the earliest first; three at most, past which they share the last.
    private static func rows(of masks: [VideoMask]) -> (rows: [UUID: Int], count: Int) {
        var ends: [TimeInterval] = [], rows: [UUID: Int] = [:]
        for mask in masks.sorted(by: { $0.start < $1.start }) {
            if let free = ends.firstIndex(where: { $0 <= mask.start + 0.0001 }) { ends[free] = mask.end; rows[mask.id] = free }
            else if ends.count < 3 { ends.append(mask.end); rows[mask.id] = ends.count - 1 }
            else { ends[2] = max(ends[2], mask.end); rows[mask.id] = 2 }
        }
        return (rows, max(1, ends.count))
    }

    /// The part with the pointer hidden drawn at `hide`'s times, inset into its lane.
    func rect(of hide: VideoPointerHide) -> NSRect {
        let lane = pointerLane
        return NSRect(x: x(for: hide.start), y: lane.minY + 2, width: max(2, x(for: hide.end) - x(for: hide.start)), height: lane.height - 4)
    }

    /// The caption drawn at its line's times, inset into its lane.
    func rect(of line: CaptionLine) -> NSRect {
        let lane = captionsLane
        return NSRect(x: x(for: line.start), y: lane.minY + 2, width: max(2, x(for: line.end) - x(for: line.start)), height: lane.height - 4)
    }

    /// The caption at the playhead, or the one dragged.
    private var chosenCaption: Int? { Self.caption(of: drag) ?? RecordingCaptions.lineIndex(in: captionLines, at: playhead) }

    /// The caption a drag moves, if it moves one.
    private static func caption(of drag: Drag?) -> Int? {
        switch drag {
        case let .captionMove(index, _)?, let .captionStart(index)?, let .captionEnd(index)?: return index
        default: return nil
        }
    }

    /// A key card drawn from its first key to when it goes, inset into its lane; at least wide enough to click.
    func rect(of card: VideoKeyCard) -> NSRect {
        let lane = keysLane
        return NSRect(x: x(for: card.start), y: lane.minY + 2, width: max(6, x(for: card.end) - x(for: card.start)), height: lane.height - 4)
    }

    func isHidden(_ card: VideoKeyCard) -> Bool { hiddenKeys.contains { abs($0 - card.start) < 0.0005 } }

    /// The cut drawn over the filmstrip.
    func rect(of cut: VideoCut) -> NSRect {
        let film = lane(Self.filmRect)
        return NSRect(x: x(for: cut.start), y: film.minY, width: max(2, x(for: cut.end) - x(for: cut.start)), height: film.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        drawRuler()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: trackRect.minX, y: 0, width: trackRect.width, height: bounds.height)).addClip()
        let film = lane(Self.filmRect)
        let filmPath = NSBezierPath(roundedRect: film, xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall)
        VideoEditorStyle.raised.setFill()
        filmPath.fill()
        drawFrames(in: film.insetBy(dx: 3, dy: 3))
        drawZooms()
        drawSpeeds()
        if !hiddenLanes.contains(.masks) { drawMasks() }
        if !hiddenLanes.contains(.pointer) { drawPointerHides() }
        if !hiddenLanes.contains(.keys) { drawKeyCards() }
        if !hiddenLanes.contains(.captions) { drawCaptions() }
        if !hiddenLanes.contains(.microphone) {
            drawWave(microphone, present: hasMicrophone, muted: mutesMicrophone, in: microphoneLane, empty: L("No microphone in this recording"))
        }
        if !hiddenLanes.contains(.system) {
            drawWave(systemAudio, present: hasSystemAudio, muted: mutesSystemAudio, in: systemLane, empty: L("No system sound in this recording"))
        }
        if duration > 0 { drawCuts(in: lanesRect) }
        NSGraphicsContext.restoreGraphicsState()
        guard duration > 0 else { return }

        let lanes = lanesRect
        let startX = x(for: start), endX = x(for: end)
        NSColor(hex: 0x0B0C0E, alpha: 0.62).setFill()
        if startX > lanes.minX { NSBezierPath(rect: NSRect(x: lanes.minX, y: lanes.minY, width: startX - lanes.minX, height: lanes.height)).fill() }
        if endX < lanes.maxX { NSBezierPath(rect: NSRect(x: endX, y: lanes.minY, width: lanes.maxX - endX, height: lanes.height)).fill() }
        Theme.brandMark.setFill()
        NSBezierPath(rect: NSRect(x: startX, y: lanes.minY, width: endX - startX, height: 2)).fill()
        NSBezierPath(rect: NSRect(x: startX, y: lanes.maxY - 2, width: endX - startX, height: 2)).fill()
        drawHandle(NSRect(x: startX - Self.handleWidth, y: lanes.minY, width: Self.handleWidth, height: lanes.height), leading: true)
        drawHandle(NSRect(x: endX, y: lanes.minY, width: Self.handleWidth, height: lanes.height), leading: false)

        if let snapGuide, drag != nil {
            VideoEditorStyle.snap.setFill()
            NSBezierPath(rect: NSRect(x: x(for: snapGuide) - 0.5, y: lanes.minY - 4, width: 1, height: lanes.height + 4)).fill()
        }

        let playX = x(for: playhead)
        guard playX >= trackRect.minX - 1, playX <= trackRect.maxX + 1 else { return }
        VideoEditorStyle.playhead.setFill()
        NSBezierPath(rect: NSRect(x: playX - 1, y: lanes.minY - 8, width: 2, height: lanes.height + 8)).fill()
        NSBezierPath(roundedRect: NSRect(x: playX - 6, y: lanes.minY - 12, width: 12, height: 10), xRadius: 3, yRadius: 3).fill()
    }

    private func lane(_ rect: NSRect) -> NSRect { NSRect(x: trackRect.minX, y: rect.minY, width: trackRect.width, height: rect.height) }

    private func drawRuler() {
        guard duration > 0 else { return }
        let steps: [TimeInterval] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let step = steps.first { CGFloat($0 / shownLength) * trackRect.width >= 64 } ?? 3600
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(10), .foregroundColor: Theme.secondaryText]
        // Counted in steps, not added up, so a tenth's error never shows in a label.
        var index = (visibleStart / step).rounded(.down)
        while index * step <= min(duration, visibleStart + shownLength) + 0.0001 {
            let time = index * step
            let x = self.x(for: time)
            let label = VideoEditorFormat.rulerLabel(time, step: step) as NSString
            let size = label.size(withAttributes: attributes)
            let labelX = min(max(0, x - size.width / 2), bounds.width - size.width)
            label.draw(at: NSPoint(x: labelX, y: 0), withAttributes: attributes)
            Theme.tertiaryText.setFill()
            NSBezierPath(rect: NSRect(x: x - 0.5, y: Self.rulerRect.maxY - 4, width: 1, height: 4)).fill()
            index += 1
        }
        // A flag pointing down at each moment flagged while recording.
        VideoEditorStyle.marker.setFill()
        for marker in markers where marker >= visibleStart - 0.5 && marker <= visibleStart + shownLength + 0.5 {
            let x = self.x(for: marker)
            let flag = NSBezierPath()
            flag.move(to: NSPoint(x: x - 4.5, y: Self.rulerRect.maxY - 7))
            flag.line(to: NSPoint(x: x + 4.5, y: Self.rulerRect.maxY - 7))
            flag.line(to: NSPoint(x: x, y: Self.rulerRect.maxY))
            flag.close()
            flag.fill()
        }
    }

    // MARK: Filmstrip detail

    private var filmRect: NSRect { lane(Self.filmRect).insetBy(dx: 3, dy: 3) }

    private func tileWidth(_ frame: CGImage) -> CGFloat {
        max(24, filmRect.height * CGFloat(frame.width) / CGFloat(max(1, frame.height)))
    }

    /// The frames the strip in view lacks for a frame of its own in each tile: their step and indexes, nearest the
    /// middle of the view first. Steps halve the overview's, so zooming a little reuses frames. nil: the overview will do.
    func neededDetail() -> (step: TimeInterval, indexes: [Int])? {
        guard duration > 0, let first = frames.first, trackRect.width > 0 else { return nil }
        let tileTime = Double(tileWidth(first) / trackRect.width) * shownLength
        let overview = duration / Double(frames.count)
        guard tileTime < overview * 0.75 else { return nil }
        let step = overview / pow(2, (log2(overview / tileTime) - 0.001).rounded(.up))
        let last = Int((duration / step).rounded(.up)) - 1
        let lower = max(0, Int(visibleStart / step) - 1), upper = min(last, Int((visibleStart + shownLength) / step) + 1)
        guard lower <= upper else { return nil }
        let middle = (visibleStart + shownLength / 2) / step
        let have = step == detailStep ? detailFrames : [:]
        let indexes = (lower...upper).filter { have[$0] == nil }.sorted { abs(Double($0) + 0.5 - middle) < abs(Double($1) + 0.5 - middle) }
        return (step, indexes)
    }

    /// A frame for the zoomed-in strip. The first of a new step replaces the frames of the last one, which show till then.
    func addDetailFrame(_ image: CGImage, at index: Int, step: TimeInterval) {
        if step != detailStep {
            detailStep = step
            detailFrames.removeAll()
        }
        detailFrames[index] = image
        if detailFrames.count > Self.maximumDetailFrames {
            let middle = (visibleStart + shownLength / 2) / step
            let far = detailFrames.keys.sorted { abs(Double($0) - middle) > abs(Double($1) - middle) }
            for key in far.prefix(detailFrames.count - Self.maximumDetailFrames) { detailFrames[key] = nil }
        }
        needsDisplay = true
    }

    #if DEBUG
    /// The filmstrip's track, and how many tiles the last draw filled across which part of it.
    var filmTrackForTesting: NSRect { filmRect }
    private(set) var filmTilesForTesting: (count: Int, from: CGFloat, to: CGFloat) = (0, 0, 0)
    #endif

    func clearDetailFrames() {
        guard detailStep != 0 || !detailFrames.isEmpty else { return }
        detailStep = 0
        detailFrames.removeAll()
        needsDisplay = true
    }

    /// Frames in tiles of the frames' own shape, each showing the frame loaded nearest its time (a detail frame when
    /// zoomed in), so the strip reads at any zoom. Tiles are counted from the recording's start, so they don't swim
    /// while scrolling.
    private func drawFrames(in rect: NSRect) {
        guard let first = frames.first, duration > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let tile = tileWidth(first)
        let origin = x(for: 0), last = min(rect.maxX, x(for: duration))
        var left = origin + max(0, ((rect.minX - origin) / tile).rounded(.down)) * tile
        #if DEBUG
        filmTilesForTesting = (0, max(rect.minX, left), max(rect.minX, left))
        #endif
        context.saveGState()
        NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: max(0, last - rect.minX), height: rect.height)).addClip()
        defer { context.restoreGState() }
        while left < last {
            let slot = NSRect(x: left, y: rect.minY, width: tile, height: rect.height).insetBy(dx: 1, dy: 0)
            left += tile
            #if DEBUG
            filmTilesForTesting.count += 1
            filmTilesForTesting.to = min(last, left)
            #endif
            let time = min(max(0, visibleStart + Double((slot.midX - trackRect.minX) / trackRect.width) * shownLength), duration)
            let detail = detailStep > 0 ? detailFrames[Int(time / detailStep)] : nil
            let image = detail ?? frames[min(frames.count - 1, max(0, Int(time / duration * Double(frames.count))))]
            context.saveGState()
            NSBezierPath(roundedRect: slot, xRadius: 3, yRadius: 3).addClip()
            // Aspect fill, drawn upright in the flipped view.
            let scale = max(slot.width / CGFloat(image.width), slot.height / CGFloat(image.height))
            let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            let drawRect = NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
            context.translateBy(x: 0, y: drawRect.maxY + drawRect.minY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: drawRect)
            context.restoreGState()
        }
    }

    private func drawZooms() {
        let lane = zoomLane
        drawLane(lane, hint: zooms.isEmpty && hoverTime == nil ? L("Click to add a zoom") : nil)
        guard duration > 0 else { return }
        if let hoverTime, drag == nil {
            drawGhost(rect(of: VideoZoom(start: hoverTime, end: hoverTime + min(VideoZoom.defaultLength, duration))).intersection(lane.insetBy(dx: 0, dy: 2)),
                      color: VideoEditorStyle.zoomMark)
        }
        for zoom in zooms {
            let rect = rect(of: zoom), chosen = zoom.id == selectedZoom
            drawSegment(rect, fill: chosen ? VideoEditorStyle.zoomChosen : VideoEditorStyle.zoomFill, mark: VideoEditorStyle.zoomMark, chosen: chosen)
            drawLabel(VideoEditorFormat.zoomScale(zoom.scale), in: rect.insetBy(dx: 8, dy: 0), color: .white, symbol: zoom.focus == nil ? "cursorarrow" : "plus.magnifyingglass")
        }
    }

    private func drawSpeeds() {
        let lane = speedLane
        drawLane(lane, hint: speeds.isEmpty && hoverSpeedTime == nil ? L("Click to speed up a part") : nil)
        guard duration > 0 else { return }
        if let hoverSpeedTime, drag == nil {
            drawGhost(rect(of: VideoSpeed(start: hoverSpeedTime, end: hoverSpeedTime + min(VideoSpeed.defaultLength, duration))).intersection(lane.insetBy(dx: 0, dy: 2)),
                      color: VideoEditorStyle.speedMark)
        }
        for speed in speeds {
            let rect = rect(of: speed), chosen = speed.id == selectedSpeed
            drawSegment(rect, fill: chosen ? VideoEditorStyle.speedChosen : VideoEditorStyle.speedFill, mark: VideoEditorStyle.speedMark, chosen: chosen)
            drawLabel(VideoEditorFormat.zoomScale(speed.rate), in: rect.insetBy(dx: 8, dy: 0), color: .white, symbol: "hare.fill")
        }
    }

    private func drawMasks() {
        let lane = maskLane
        drawLane(lane, hint: masks.isEmpty && hoverMaskTime == nil ? L("Click to blur, pixelate or highlight part of the picture") : nil)
        guard duration > 0 else { return }
        if let hoverMaskTime, drag == nil {
            let length = min(VideoMask.defaultLength, duration)
            drawGhost(NSRect(x: x(for: hoverMaskTime), y: lane.minY + 2, width: max(2, x(for: hoverMaskTime + length) - x(for: hoverMaskTime)),
                             height: lane.height - 4).intersection(lane.insetBy(dx: 0, dy: 2)), color: VideoEditorStyle.maskMark)
        }
        // The chosen one on top.
        for mask in masks.filter({ $0.id != selectedMask }) + masks.filter({ $0.id == selectedMask }) {
            let rect = rect(of: mask), chosen = mask.id == selectedMask
            drawSegment(rect, fill: chosen ? VideoEditorStyle.maskChosen : VideoEditorStyle.maskFill, mark: VideoEditorStyle.maskMark, chosen: chosen)
            if rect.height >= 14 { drawLabel(mask.kind.name, in: rect.insetBy(dx: 8, dy: 0), color: .white, symbol: mask.kind.symbol) }
        }
    }

    private func drawPointerHides() {
        let lane = pointerLane
        let hint = canHidePointer ? L("Click to hide the pointer for a part") : pointerNote
        drawLane(lane, hint: pointerHides.isEmpty && hoverHideTime == nil ? hint : nil)
        guard duration > 0 else { return }
        if let hoverHideTime, drag == nil {
            drawGhost(rect(of: VideoPointerHide(start: hoverHideTime, end: hoverHideTime + min(VideoPointerHide.defaultLength, duration))).intersection(lane.insetBy(dx: 0, dy: 2)),
                      color: VideoEditorStyle.hideMark)
        }
        for hide in pointerHides {
            let rect = rect(of: hide), chosen = hide.id == selectedPointerHide
            drawSegment(rect, fill: chosen ? VideoEditorStyle.hideChosen : VideoEditorStyle.hideFill, mark: VideoEditorStyle.hideMark, chosen: chosen)
            drawLabel(L("Hidden"), in: rect.insetBy(dx: 8, dy: 0), color: .white, symbol: "eye.slash")
        }
    }

    private func drawKeyCards() {
        drawLane(keysLane, hint: keyCards.isEmpty ? keysNote : nil)
        guard duration > 0 else { return }
        for card in keyCards {
            let rect = rect(of: card), hidden = isHidden(card)
            drawSegment(rect, fill: hidden ? VideoEditorStyle.raised : VideoEditorStyle.keyFill, mark: hidden ? Theme.tertiaryText : VideoEditorStyle.keyMark, chosen: false)
            drawLabel(card.text, in: rect.insetBy(dx: 6, dy: 0), color: hidden ? Theme.tertiaryText : .white, symbol: hidden ? "eye.slash" : nil)
        }
    }

    /// Each caption's words from its start, cut short with "…" where they don't fit.
    private func drawCaptions() {
        drawLane(captionsLane, hint: nil)
        guard duration > 0 else { return }
        let chosen = chosenCaption
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let font = Theme.font(11, .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
        let shown = visibleStart...(visibleStart + shownLength)
        for (index, line) in captionLines.enumerated() where line.end >= shown.lowerBound && line.start <= shown.upperBound {
            let rect = rect(of: line), isChosen = index == chosen
            drawSegment(rect, fill: isChosen ? VideoEditorStyle.captionChosen : VideoEditorStyle.captionFill, mark: VideoEditorStyle.captionMark, chosen: isChosen)
            let text = rect.insetBy(dx: isChosen ? 9 : 6, dy: 0)
            guard text.width >= 14 else { continue }
            let height = ceil(font.ascender - font.descender)
            (line.text as NSString).draw(with: NSRect(x: text.minX, y: rect.midY - height / 2, width: text.width, height: height),
                                         options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        }
    }

    /// An empty lane, with `hint` in it.
    private func drawLane(_ lane: NSRect, hint: String?) {
        let path = NSBezierPath(roundedRect: lane.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall)
        VideoEditorStyle.raised.setFill(); path.fill()
        Theme.line.setStroke(); path.lineWidth = 1; path.stroke()
        guard duration > 0, let hint else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: Theme.tertiaryText]
        let size = (hint as NSString).size(withAttributes: attributes)
        (hint as NSString).draw(at: NSPoint(x: lane.minX + 10, y: lane.midY - size.height / 2), withAttributes: attributes)
    }

    /// Where a click would add a segment: dashed, with a plus.
    private func drawGhost(_ rect: NSRect, color: NSColor) {
        let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        outline.setLineDash([4, 3], count: 2, phase: 0)
        color.withAlphaComponent(0.7).setStroke()
        outline.lineWidth = 1; outline.stroke()
        drawLabel("+", in: rect, color: color, symbol: nil)
    }

    /// A zoom or speed-up; the chosen one outlined in white with grips at its ends.
    private func drawSegment(_ rect: NSRect, fill: NSColor, mark: NSColor, chosen: Bool) {
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        fill.setFill(); shape.fill()
        (chosen ? NSColor.white.withAlphaComponent(0.9) : mark.withAlphaComponent(0.55)).setStroke()
        shape.lineWidth = chosen ? 1.5 : 1; shape.stroke()
        guard chosen else { return }
        NSColor.white.withAlphaComponent(0.85).setFill()
        for x in [rect.minX + 4, rect.maxX - 6] where rect.width > 16 {
            NSBezierPath(roundedRect: NSRect(x: x, y: rect.midY - 6, width: 2, height: 12), xRadius: 1, yRadius: 1).fill()
        }
    }

    /// Centered text with an optional symbol before it, left out when it doesn't fit.
    private func drawLabel(_ text: String, in rect: NSRect, color: NSColor, symbol: String?) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .semibold), .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        let image = symbol.flatMap { NSImage.symbol($0, size: 10, weight: .semibold)?.tinted(color) }
        let width = size.width + (image.map { $0.size.width + 4 } ?? 0)
        guard width <= rect.width else {
            if size.width <= rect.width { (text as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes) }
            return
        }
        var x = rect.midX - width / 2
        if let image {
            image.draw(in: NSRect(x: x, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += image.size.width + 4
        }
        (text as NSString).draw(at: NSPoint(x: x, y: rect.midY - size.height / 2), withAttributes: attributes)
    }

    /// Cut parts: struck through on every lane, the chosen one outlined with grips on the filmstrip.
    private func drawCuts(in lanes: NSRect) {
        for cut in cuts + (pendingCut.map { [$0] } ?? []) {
            let rect = NSRect(x: x(for: cut.start), y: lanes.minY, width: max(1, x(for: cut.end) - x(for: cut.start)), height: lanes.height)
            let chosen = cut.id == selectedCut || cut.id == pendingCut?.id
            (chosen ? VideoEditorStyle.cutFill.withAlphaComponent(0.34) : VideoEditorStyle.cutFill).setFill(); rect.fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            VideoEditorStyle.cutMark.withAlphaComponent(0.35).setStroke()
            let stripes = NSBezierPath()
            var x = rect.minX - lanes.height
            while x < rect.maxX { stripes.move(to: NSPoint(x: x, y: rect.maxY)); stripes.line(to: NSPoint(x: x + lanes.height, y: rect.minY)); x += 8 }
            stripes.lineWidth = 1; stripes.stroke()
            NSGraphicsContext.restoreGraphicsState()
            VideoEditorStyle.cutMark.setFill()
            let edge: CGFloat = chosen ? 2 : 1
            NSRect(x: rect.minX, y: rect.minY, width: edge, height: rect.height).fill()
            NSRect(x: rect.maxX - edge, y: rect.minY, width: edge, height: rect.height).fill()
            let film = self.rect(of: cut)
            if chosen, film.width > 16 {
                NSColor.white.withAlphaComponent(0.9).setFill()
                for x in [film.minX + 4, film.maxX - 6] {
                    NSBezierPath(roundedRect: NSRect(x: x, y: film.midY - 8, width: 2, height: 16), xRadius: 1, yRadius: 1).fill()
                }
            }
            if let symbol = NSImage.symbol("scissors", size: 11, weight: .semibold)?.tinted(.white), film.width > symbol.size.width + 18 {
                symbol.draw(in: NSRect(x: film.midX - symbol.size.width / 2, y: film.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height),
                            from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
            }
        }
    }

    private func drawWave(_ peaks: [Float]?, present: Bool, muted: Bool, in rect: NSRect, empty: String) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall)
        VideoEditorStyle.raised.setFill(); path.fill()
        Theme.line.setStroke(); path.lineWidth = 1; path.stroke()
        guard present else {
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: Theme.tertiaryText]
            let size = (empty as NSString).size(withAttributes: attributes)
            (empty as NSString).draw(at: NSPoint(x: rect.minX + 10, y: rect.midY - size.height / 2), withAttributes: attributes)
            return
        }
        guard let peaks, !peaks.isEmpty, duration > 0 else { return }
        let inner = rect.insetBy(dx: 4, dy: 4)
        let bar: CGFloat = 2, gap: CGFloat = 1
        let count = max(1, Int(inner.width / (bar + gap)))
        // Each bar shows the loudest moment of the time it covers on screen.
        let perBar = shownLength * Double(inner.width / CGFloat(count)) / Double(trackRect.width)
        let first = visibleStart + Double((inner.minX - trackRect.minX) / trackRect.width) * shownLength
        for index in 0..<count {
            let from = first + Double(index) * perBar
            guard from < duration else { break }
            let lower = max(0, Int(from / duration * Double(peaks.count)))
            let upper = max(lower + 1, Int(((from + perBar) / duration * Double(peaks.count)).rounded(.up)))
            guard lower < peaks.count else { break }
            let peak = peaks[lower..<min(upper, peaks.count)].max() ?? 0
            // Sound is left out where the video is sped up.
            let silent = muted || speeds.contains { $0.start < from + perBar && from < $0.end }
            (silent ? Theme.strongLine : Theme.brandText).setFill()
            let height = max(2, CGFloat(peak) * inner.height)
            NSBezierPath(roundedRect: NSRect(x: inner.minX + CGFloat(index) * (bar + gap), y: inner.midY - height / 2, width: bar, height: height),
                         xRadius: 1, yRadius: 1).fill()
        }
    }

    private func drawHandle(_ rect: NSRect, leading: Bool) {
        let path = NSBezierPath()
        let radius: CGFloat = 6
        if leading {
            path.appendRoundedRect(rect, xRadius: radius, yRadius: radius)
            path.append(NSBezierPath(rect: NSRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)))
        } else {
            path.appendRoundedRect(rect, xRadius: radius, yRadius: radius)
            path.append(NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)))
        }
        Theme.brandMark.setFill()
        path.windingRule = .nonZero
        path.fill()
        Theme.onBrand.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.midX - 1, y: rect.midY - 11, width: 2, height: 22), xRadius: 1, yRadius: 1).fill()
    }

    // MARK: Mouse

    private func handleHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, point.y >= lanesRect.minY - 4, point.y <= lanesRect.maxY + 4 else { return nil }
        let startHandle = x(for: start) - Self.handleWidth / 2, endHandle = x(for: end) + Self.handleWidth / 2
        let toStart = abs(point.x - startHandle), toEnd = abs(point.x - endHandle)
        if min(toStart, toEnd) > Self.handleWidth { return nil }
        return toStart <= toEnd ? .start : .end
    }

    /// The zoom under `point` and what grabbing it there does.
    private func zoomHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, zoomLane.insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        // The chosen zoom wins where zooms touch.
        let ordered = zooms.filter { $0.id == selectedZoom } + zooms.filter { $0.id != selectedZoom }
        for zoom in ordered {
            let rect = rect(of: zoom)
            guard point.x >= rect.minX - 3, point.x <= rect.maxX + 3 else { continue }
            if rect.width > Self.edgeGrab * 3 {
                if point.x <= rect.minX + Self.edgeGrab { return .zoomStart(zoom.id) }
                if point.x >= rect.maxX - Self.edgeGrab { return .zoomEnd(zoom.id) }
            } else if point.x >= rect.maxX - 2 { return .zoomEnd(zoom.id) }
            return .zoomMove(zoom.id, grab: time(for: point.x) - zoom.start)
        }
        return nil
    }

    /// The speed-up under `point` and what grabbing it there does.
    private func speedHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, speedLane.insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        let ordered = speeds.filter { $0.id == selectedSpeed } + speeds.filter { $0.id != selectedSpeed }
        for speed in ordered {
            let rect = rect(of: speed)
            guard point.x >= rect.minX - 3, point.x <= rect.maxX + 3 else { continue }
            if rect.width > Self.edgeGrab * 3 {
                if point.x <= rect.minX + Self.edgeGrab { return .speedStart(speed.id) }
                if point.x >= rect.maxX - Self.edgeGrab { return .speedEnd(speed.id) }
            } else if point.x >= rect.maxX - 2 { return .speedEnd(speed.id) }
            return .speedMove(speed.id, grab: time(for: point.x) - speed.start)
        }
        return nil
    }

    /// The mask under `point` and what grabbing it there does.
    private func maskHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, !hiddenLanes.contains(.masks), maskLane.insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        let ordered = masks.filter { $0.id == selectedMask } + masks.filter { $0.id != selectedMask }.reversed()
        for mask in ordered {
            let rect = rect(of: mask)
            guard point.x >= rect.minX - 3, point.x <= rect.maxX + 3, point.y >= rect.minY - 1, point.y <= rect.maxY + 1 else { continue }
            if rect.width > Self.edgeGrab * 3 {
                if point.x <= rect.minX + Self.edgeGrab { return .maskStart(mask.id) }
                if point.x >= rect.maxX - Self.edgeGrab { return .maskEnd(mask.id) }
            } else if point.x >= rect.maxX - 2 { return .maskEnd(mask.id) }
            return .maskMove(mask.id, grab: time(for: point.x) - mask.start)
        }
        return nil
    }

    /// The part with the pointer hidden under `point` and what grabbing it there does.
    private func hideHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, pointerLane.insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        let ordered = pointerHides.filter { $0.id == selectedPointerHide } + pointerHides.filter { $0.id != selectedPointerHide }
        for hide in ordered {
            let rect = rect(of: hide)
            guard point.x >= rect.minX - 3, point.x <= rect.maxX + 3 else { continue }
            if rect.width > Self.edgeGrab * 3 {
                if point.x <= rect.minX + Self.edgeGrab { return .hideStart(hide.id) }
                if point.x >= rect.maxX - Self.edgeGrab { return .hideEnd(hide.id) }
            } else if point.x >= rect.maxX - 2 { return .hideEnd(hide.id) }
            return .hideMove(hide.id, grab: time(for: point.x) - hide.start)
        }
        return nil
    }

    /// The cut under `point` on the filmstrip and what grabbing it there does.
    private func cutHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, lane(Self.filmRect).insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        let ordered = cuts.filter { $0.id == selectedCut } + cuts.filter { $0.id != selectedCut }
        for cut in ordered {
            let rect = rect(of: cut)
            guard point.x >= rect.minX - 3, point.x <= rect.maxX + 3 else { continue }
            if rect.width > Self.edgeGrab * 3 {
                if point.x <= rect.minX + Self.edgeGrab { return .cutStart(cut.id) }
                if point.x >= rect.maxX - Self.edgeGrab { return .cutEnd(cut.id) }
            } else if point.x >= rect.maxX - 2 { return .cutEnd(cut.id) }
            return .cutMove(cut.id, grab: time(for: point.x) - cut.start)
        }
        return nil
    }

    /// The caption under `point` and what grabbing it there does.
    private func captionHit(_ point: NSPoint) -> Drag? {
        guard duration > 0, !hiddenLanes.contains(.captions), captionsLane.insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        // Lines never overlap, but often touch: the one under the pointer, else the nearest within reach, so a line
        // too short to hit can still be grabbed.
        let boxes = captionLines.map { self.rect(of: $0) }
        let near = boxes.indices.filter { point.x >= boxes[$0].minX - 3 && point.x <= boxes[$0].maxX + 3 }
        guard let index = near.first(where: { boxes[$0].minX <= point.x && point.x <= boxes[$0].maxX })
                ?? near.min(by: { abs(boxes[$0].midX - point.x) < abs(boxes[$1].midX - point.x) }) else { return nil }
        let box = boxes[index]
        if box.width > Self.edgeGrab * 3 {
            if point.x <= box.minX + Self.edgeGrab { return .captionStart(index) }
            if point.x >= box.maxX - Self.edgeGrab { return .captionEnd(index) }
        } else if point.x >= box.maxX - 2 { return .captionEnd(index) }
        return .captionMove(index, grab: time(for: point.x) - captionLines[index].start)
    }

    /// The key card at `point`, the latest when they overlap.
    func keyHit(_ point: NSPoint) -> VideoKeyCard? {
        guard duration > 0, keysLane.contains(point) else { return nil }
        return keyCards.last { rect(of: $0).insetBy(dx: -2, dy: 0).contains(point) }
    }

    override func resetCursorRects() {
        guard duration > 0 else { return }
        for center in [x(for: start) - Self.handleWidth / 2, x(for: end) + Self.handleWidth / 2] {
            addCursorRect(NSRect(x: center - Self.handleWidth, y: lanesRect.minY, width: Self.handleWidth * 2, height: lanesRect.height), cursor: .resizeLeftRight)
        }
        for rect in zooms.map(rect(of:)) + speeds.map(rect(of:)) + (hiddenLanes.contains(.masks) ? [] : masks.map(rect(of:))) + pointerHides.map(rect(of:))
                        + cuts.map(rect(of:)) + (hiddenLanes.contains(.captions) ? [] : captionLines.map(rect(of:))) {
            guard rect.width > Self.edgeGrab * 3 else { continue }
            addCursorRect(NSRect(x: rect.minX - 3, y: rect.minY, width: Self.edgeGrab + 3, height: rect.height), cursor: .resizeLeftRight)
            addCursorRect(NSRect(x: rect.maxX - Self.edgeGrab, y: rect.minY, width: Self.edgeGrab + 3, height: rect.height), cursor: .resizeLeftRight)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let overZoom = duration > 0 && zoomLane.contains(point) && zoomHit(point) == nil
        let zoomTime: TimeInterval? = overZoom ? ghostStart(at: self.time(for: point.x)) : nil
        let overSpeed = duration > 0 && speedLane.contains(point) && speedHit(point) == nil
        let speedTime: TimeInterval? = overSpeed ? speedGhostStart(at: self.time(for: point.x)) : nil
        let overHide = duration > 0 && canHidePointer && pointerLane.contains(point) && hideHit(point) == nil
        let hideTime: TimeInterval? = overHide ? hideGhostStart(at: self.time(for: point.x)) : nil
        let overMask = duration > 0 && !hiddenLanes.contains(.masks) && maskLane.contains(point) && maskHit(point) == nil
        let maskTime: TimeInterval? = overMask ? maskGhostStart(at: self.time(for: point.x)) : nil
        if zoomTime != hoverTime || speedTime != hoverSpeedTime || hideTime != hoverHideTime || maskTime != hoverMaskTime {
            hoverTime = zoomTime; hoverSpeedTime = speedTime; hoverHideTime = hideTime; hoverMaskTime = maskTime; needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverTime != nil || hoverSpeedTime != nil || hoverHideTime != nil || hoverMaskTime != nil {
            hoverTime = nil; hoverSpeedTime = nil; hoverHideTime = nil; hoverMaskTime = nil; needsDisplay = true
        }
    }

    /// Where a mask added at `time` starts: centered there, inside the recording. Masks may overlap.
    func maskGhostStart(at time: TimeInterval) -> TimeInterval {
        let length = min(VideoMask.defaultLength, duration)
        return min(max(time - length / 2, 0), max(0, duration - length))
    }

    /// Where a zoom added at `time` starts: centered there, inside the free gap around it.
    func ghostStart(at time: TimeInterval) -> TimeInterval? {
        freeStart(at: time, length: VideoZoom.defaultLength, minimum: VideoZoom.minimumLength, taken: zooms.map { ($0.start, $0.end) })
    }

    /// Where a speed-up added at `time` starts: centered there, inside the free gap around it.
    func speedGhostStart(at time: TimeInterval) -> TimeInterval? {
        freeStart(at: time, length: VideoSpeed.defaultLength, minimum: VideoSpeed.minimumLength, taken: speeds.map { ($0.start, $0.end) })
    }

    /// Where a part with the pointer hidden added at `time` starts: centered there, inside the free gap around it.
    func hideGhostStart(at time: TimeInterval) -> TimeInterval? {
        freeStart(at: time, length: VideoPointerHide.defaultLength, minimum: VideoPointerHide.minimumLength, taken: pointerHides.map { ($0.start, $0.end) })
    }

    private func freeStart(at time: TimeInterval, length: TimeInterval, minimum: TimeInterval, taken: [(start: TimeInterval, end: TimeInterval)]) -> TimeInterval? {
        let before = taken.filter { $0.end <= time }.map(\.end).max() ?? 0
        let after = taken.filter { $0.start >= time }.map(\.start).min() ?? duration
        guard after - before >= minimum else { return nil }
        let fitted = min(length, duration, after - before)
        return min(max(time - fitted / 2, before), after - fitted)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        hoverTime = nil
        hoverSpeedTime = nil
        hoverHideTime = nil
        hoverMaskTime = nil
        dragPlayhead = playhead
        dragOrigin = point
        hasMoved = false
        snaps = !event.modifierFlags.contains(.command)
        if let hit = zoomHit(point) {
            drag = hit
            switch hit {
            case .zoomMove(let id, _), .zoomStart(let id), .zoomEnd(let id): onSelectZoom?(id)
            default: break
            }
            return
        }
        if zoomLane.contains(point), duration > 0 {
            drag = nil
            onAddZoom?(time(for: point.x))
            return
        }
        if let hit = speedHit(point) {
            switch hit {
            case .speedMove(let id, _), .speedStart(let id), .speedEnd(let id):
                onSelectSpeed?(id)
                // A double-click goes on to the next rate.
                if event.clickCount == 2, let speed = speeds.first(where: { $0.id == id }) {
                    drag = nil
                    onSpeedRate?(id, VideoSpeed.rates.first { $0 > speed.rate + 0.001 } ?? VideoSpeed.rates[0])
                    return
                }
            default: break
            }
            drag = hit
            return
        }
        if speedLane.contains(point), duration > 0 {
            drag = nil
            onAddSpeed?(time(for: point.x))
            return
        }
        if let hit = maskHit(point) {
            drag = hit
            switch hit {
            case .maskMove(let id, _), .maskStart(let id), .maskEnd(let id): onSelectMask?(id)
            default: break
            }
            return
        }
        if !hiddenLanes.contains(.masks), maskLane.contains(point), duration > 0 {
            drag = nil
            onAddMask?(time(for: point.x))
            return
        }
        if let hit = hideHit(point) {
            drag = hit
            switch hit {
            case .hideMove(let id, _), .hideStart(let id), .hideEnd(let id): onSelectPointerHide?(id)
            default: break
            }
            return
        }
        if pointerLane.contains(point), duration > 0 {
            drag = nil
            if canHidePointer { onAddPointerHide?(time(for: point.x)) }
            return
        }
        if keysLane.contains(point), duration > 0 {
            drag = nil
            if let card = keyHit(point) { onToggleKey?(card.start) }
            return
        }
        if let hit = captionHit(point), let index = Self.caption(of: hit) {
            if event.clickCount == 2 {
                drag = nil
                onEditCaption?(index)
                return
            }
            onChooseCaption?(index)
            drag = hit
            // Choosing it moved the playhead; edges snap to where it was.
            dragPlayhead = playhead
            needsDisplay = true
            return
        }
        if let hit = handleHit(point) {
            drag = hit
            handleGrab = x(for: hit == .start ? start : end) - point.x
            // The preview shows the frame at the edge grabbed.
            dragged(to: point, finished: false)
            return
        }
        if let hit = cutHit(point) {
            drag = hit
            switch hit {
            case .cutMove(let id, _), .cutStart(let id), .cutEnd(let id): onSelectCut?(id)
            default: break
            }
            return
        }
        if event.modifierFlags.contains(.option), lane(Self.filmRect).contains(point), duration > 0 {
            drag = .cutRange(from: time(for: point.x))
            return
        }
        drag = .scrub
        if selectedZoom != nil { onSelectZoom?(nil) }
        if selectedCut != nil { onSelectCut?(nil) }
        if selectedSpeed != nil { onSelectSpeed?(nil) }
        if selectedPointerHide != nil { onSelectPointerHide?(nil) }
        if selectedMask != nil { onSelectMask?(nil) }
        dragged(to: point, finished: false)
    }

    override func mouseDragged(with event: NSEvent) {
        snaps = !event.modifierFlags.contains(.command)
        let point = convert(event.locationInWindow, from: nil)
        if !hasMoved { hasMoved = hypot(point.x - dragOrigin.x, point.y - dragOrigin.y) >= Self.dragThreshold }
        guard hasMoved || drag == .scrub else { return }
        dragged(to: point, finished: false)
    }

    override func mouseUp(with event: NSEvent) {
        // A press that didn't move only chose what it pressed (or scrubbed to it).
        if hasMoved || drag == .scrub { dragged(to: convert(event.locationInWindow, from: nil), finished: true) }
        drag = nil
        snapGuide = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func dragged(to point: NSPoint, finished: Bool) {
        guard duration > 0, let drag else { return }
        let minimum = min(Self.minimumLength, duration)
        let guide = snapGuide
        snapGuide = nil
        defer {
            if snapGuide != guide {
                needsDisplay = true
                if snapGuide != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            }
        }
        let at = time(for: point.x)
        switch drag {
        case .start:
            let time = hasMoved ? snapped(self.time(for: point.x + handleGrab), to: snapTargets(trim: false)) : start
            onTrim?(min(time, end - minimum), end, finished)
        case .end:
            let time = hasMoved ? snapped(self.time(for: point.x + handleGrab), to: snapTargets(trim: false)) : end
            onTrim?(start, max(time, start + minimum), finished)
        case .scrub: if !finished { onScrub?(at) }
        case let .zoomMove(id, grab): moveZoom(id, finished: finished) { zoom, lower, upper in
            let length = zoom.end - zoom.start
            let start = min(max(self.snappedMove(at - grab, length: length, to: self.snapTargets(zoom: id)), lower), upper - length)
            return (start, start + length)
        }
        case .zoomStart(let id): moveZoom(id, finished: finished) { zoom, lower, _ in
            (min(max(self.snapped(at, to: self.snapTargets(zoom: id)), lower), zoom.end - VideoZoom.minimumLength), zoom.end)
        }
        case .zoomEnd(let id): moveZoom(id, finished: finished) { zoom, _, upper in
            (zoom.start, max(min(self.snapped(at, to: self.snapTargets(zoom: id)), upper), zoom.start + VideoZoom.minimumLength))
        }
        case let .cutMove(id, grab): moveCut(id, finished: finished, follow: nil) { cut, lower, upper in
            let length = cut.end - cut.start
            let start = min(max(self.snappedMove(at - grab, length: length, to: self.snapTargets(cut: id)), lower), upper - length)
            return (start, start + length)
        }
        case .cutStart(let id): moveCut(id, finished: finished, follow: \.start) { cut, lower, _ in
            (min(max(self.snapped(at, to: self.snapTargets(cut: id)), lower), cut.end - VideoCut.minimumLength), cut.end)
        }
        case .cutEnd(let id): moveCut(id, finished: finished, follow: \.end) { cut, _, upper in
            (cut.start, max(min(self.snapped(at, to: self.snapTargets(cut: id)), upper), cut.start + VideoCut.minimumLength))
        }
        case let .speedMove(id, grab): moveSpeed(id, finished: finished) { speed, lower, upper in
            let length = speed.end - speed.start
            let start = min(max(self.snappedMove(at - grab, length: length, to: self.snapTargets(speed: id)), lower), upper - length)
            return (start, start + length)
        }
        case .speedStart(let id): moveSpeed(id, finished: finished) { speed, lower, _ in
            (min(max(self.snapped(at, to: self.snapTargets(speed: id)), lower), speed.end - VideoSpeed.minimumLength), speed.end)
        }
        case .speedEnd(let id): moveSpeed(id, finished: finished) { speed, _, upper in
            (speed.start, max(min(self.snapped(at, to: self.snapTargets(speed: id)), upper), speed.start + VideoSpeed.minimumLength))
        }
        case let .hideMove(id, grab): moveHide(id, finished: finished) { hide, lower, upper in
            let length = hide.end - hide.start
            let start = min(max(self.snappedMove(at - grab, length: length, to: self.snapTargets(hide: id)), lower), upper - length)
            return (start, start + length)
        }
        case .hideStart(let id): moveHide(id, finished: finished) { hide, lower, _ in
            (min(max(self.snapped(at, to: self.snapTargets(hide: id)), lower), hide.end - VideoPointerHide.minimumLength), hide.end)
        }
        case .hideEnd(let id): moveHide(id, finished: finished) { hide, _, upper in
            (hide.start, max(min(self.snapped(at, to: self.snapTargets(hide: id)), upper), hide.start + VideoPointerHide.minimumLength))
        }
        case let .maskMove(id, grab): moveMask(id, finished: finished) { mask in
            let length = mask.end - mask.start
            let start = min(max(self.snappedMove(at - grab, length: length, to: self.snapTargets(mask: id)), 0), self.duration - length)
            return (start, start + length)
        }
        case .maskStart(let id): moveMask(id, finished: finished) { mask in
            (min(max(self.snapped(at, to: self.snapTargets(mask: id)), 0), mask.end - VideoMask.minimumLength), mask.end)
        }
        case .maskEnd(let id): moveMask(id, finished: finished) { mask in
            (mask.start, max(min(self.snapped(at, to: self.snapTargets(mask: id)), self.duration), mask.start + VideoMask.minimumLength))
        }
        case let .captionMove(index, grab): moveCaption(index, finished: finished) { line, lower, upper in
            let length = line.end - line.start
            let start = min(max(self.snappedMove(at - grab, length: length, to: self.snapTargets(caption: index)), lower), max(lower, upper - length))
            return (start, start + length)
        }
        case .captionStart(let index): moveCaption(index, finished: finished) { line, lower, _ in
            (min(max(self.snapped(at, to: self.snapTargets(caption: index)), lower), line.end - Self.minimumCaptionLength), line.end)
        }
        case .captionEnd(let index): moveCaption(index, finished: finished) { line, _, upper in
            (line.start, max(min(self.snapped(at, to: self.snapTargets(caption: index)), upper), line.start + Self.minimumCaptionLength))
        }
        case .cutRange(let from): markCut(from: from, to: snapped(at, to: snapTargets()), finished: finished)
        }
    }

    /// The shortest a caption's ends can be dragged to (`RecordingCaptions.setTimes` keeps the same).
    static let minimumCaptionLength: TimeInterval = 0.1

    /// Changes one caption's times between the lines beside it (they never overlap) and reports them.
    private func moveCaption(_ index: Int, finished: Bool, _ change: (CaptionLine, TimeInterval, TimeInterval) -> (TimeInterval, TimeInterval)) {
        guard captionLines.indices.contains(index) else { return }
        let lower = index > 0 ? captionLines[index - 1].end : 0
        let upper = index + 1 < captionLines.count ? captionLines[index + 1].start : duration
        guard upper - lower >= Self.minimumCaptionLength else { return }
        let (start, end) = change(captionLines[index], lower, upper)
        var next = captionLines
        next[index].start = min(max(start, lower), upper - Self.minimumCaptionLength)
        next[index].end = min(max(end, next[index].start + Self.minimumCaptionLength), upper)
        captionLines = next
        onCaptionTimes?(index, next[index].start, next[index].end, finished)
    }

    // MARK: Snapping

    /// What a dragged edge snaps to: the playhead as the drag began, the trim (unless a trim handle is dragged) and
    /// the edges of the zooms, speed-ups, masks, hidden parts and cuts other than the one dragged.
    private func snapTargets(trim: Bool = true, zoom: UUID? = nil, speed: UUID? = nil, mask: UUID? = nil, hide: UUID? = nil, cut: UUID? = nil,
                             caption: Int? = nil) -> [TimeInterval] {
        var targets = [dragPlayhead] + markers
        // A caption also snaps to the others' ends.
        if let caption { for (index, other) in captionLines.enumerated() where index != caption { targets += [other.start, other.end] } }
        if trim { targets += [start, end] }
        for other in zooms where other.id != zoom { targets += [other.start, other.end] }
        for other in speeds where other.id != speed { targets += [other.start, other.end] }
        for other in masks where other.id != mask { targets += [other.start, other.end] }
        for other in pointerHides where other.id != hide { targets += [other.start, other.end] }
        for other in cuts where other.id != cut { targets += [other.start, other.end] }
        return targets
    }

    /// The target within `snapDistance` points of `time`, nearest first.
    private func snap(_ time: TimeInterval, to targets: [TimeInterval]) -> TimeInterval? {
        guard snaps, trackRect.width > 0 else { return nil }
        let reach = Double(Self.snapDistance / trackRect.width) * shownLength
        guard let nearest = targets.min(by: { abs($0 - time) < abs($1 - time) }), abs(nearest - time) <= reach else { return nil }
        return nearest
    }

    private func snapped(_ time: TimeInterval, to targets: [TimeInterval]) -> TimeInterval {
        guard let target = snap(time, to: targets) else { return time }
        snapGuide = target
        return target
    }

    /// Where a segment `length` long, dragged to start at `start`, starts once whichever of its edges is nearer a
    /// target snaps to it.
    private func snappedMove(_ start: TimeInterval, length: TimeInterval, to targets: [TimeInterval]) -> TimeInterval {
        let leading = snap(start, to: targets), trailing = snap(start + length, to: targets)
        if let leading, trailing.map({ abs(leading - start) <= abs($0 - start - length) }) ?? true {
            snapGuide = leading
            return leading
        }
        if let trailing {
            snapGuide = trailing
            return trailing - length
        }
        return start
    }

    /// Changes one cut's times within the gap its neighbors leave and reports all of them; the playhead follows the
    /// edge being dragged, so the preview shows where the cut falls.
    private func moveCut(_ id: UUID, finished: Bool, follow edge: KeyPath<VideoCut, TimeInterval>?,
                         _ change: (VideoCut, TimeInterval, TimeInterval) -> (TimeInterval, TimeInterval)) {
        guard let index = cuts.firstIndex(where: { $0.id == id }) else { return }
        let cut = cuts[index]
        let lower = cuts.filter { $0.id != id && $0.end <= cut.start + 0.0001 }.map(\.end).max() ?? 0
        let upper = cuts.filter { $0.id != id && $0.start >= cut.end - 0.0001 }.map(\.start).min() ?? duration
        let (start, end) = change(cut, lower, upper)
        var next = cuts
        next[index].start = start
        next[index].end = end
        cuts = next
        if let edge, !finished { onScrub?(next[index][keyPath: edge]) }
        onCuts?(next, finished)
    }

    /// The part between `from` and `to`, kept out of the other cuts, becomes a cut when the drag ends.
    private func markCut(from: TimeInterval, to: TimeInterval, finished: Bool) {
        let lower = cuts.filter { $0.end <= from + 0.0001 }.map(\.end).max() ?? 0
        let upper = cuts.filter { $0.start >= from - 0.0001 }.map(\.start).min() ?? duration
        let clamped = min(max(to, lower), upper)
        let cut = VideoCut(id: pendingCut?.id ?? UUID(), start: min(from, clamped), end: max(from, clamped))
        if !finished {
            pendingCut = cut
            needsDisplay = true
            onScrub?(clamped)
            return
        }
        pendingCut = nil
        needsDisplay = true
        guard cut.end - cut.start >= VideoCut.minimumLength else { return }
        onCuts?(cuts + [cut], true)
        onSelectCut?(cut.id)
    }

    /// Changes one zoom's times within the gap its neighbors leave (`lower`…`upper`) and reports all of them.
    private func moveZoom(_ id: UUID, finished: Bool, _ change: (VideoZoom, TimeInterval, TimeInterval) -> (TimeInterval, TimeInterval)) {
        guard let index = zooms.firstIndex(where: { $0.id == id }) else { return }
        let zoom = zooms[index]
        let lower = zooms.filter { $0.id != id && $0.end <= zoom.start + 0.0001 }.map(\.end).max() ?? 0
        let upper = zooms.filter { $0.id != id && $0.start >= zoom.end - 0.0001 }.map(\.start).min() ?? duration
        let (start, end) = change(zoom, lower, upper)
        var next = zooms
        next[index].start = start
        next[index].end = end
        zooms = next
        onZooms?(next, finished)
    }

    /// Changes one speed-up's times within the gap its neighbors leave and reports all of them.
    private func moveSpeed(_ id: UUID, finished: Bool, _ change: (VideoSpeed, TimeInterval, TimeInterval) -> (TimeInterval, TimeInterval)) {
        guard let index = speeds.firstIndex(where: { $0.id == id }) else { return }
        let speed = speeds[index]
        let lower = speeds.filter { $0.id != id && $0.end <= speed.start + 0.0001 }.map(\.end).max() ?? 0
        let upper = speeds.filter { $0.id != id && $0.start >= speed.end - 0.0001 }.map(\.start).min() ?? duration
        let (start, end) = change(speed, lower, upper)
        var next = speeds
        next[index].start = start
        next[index].end = end
        speeds = next
        onSpeeds?(next, finished)
    }

    /// Changes one hidden part's times within the gap its neighbors leave and reports all of them.
    private func moveHide(_ id: UUID, finished: Bool, _ change: (VideoPointerHide, TimeInterval, TimeInterval) -> (TimeInterval, TimeInterval)) {
        guard let index = pointerHides.firstIndex(where: { $0.id == id }) else { return }
        let hide = pointerHides[index]
        let lower = pointerHides.filter { $0.id != id && $0.end <= hide.start + 0.0001 }.map(\.end).max() ?? 0
        let upper = pointerHides.filter { $0.id != id && $0.start >= hide.end - 0.0001 }.map(\.start).min() ?? duration
        let (start, end) = change(hide, lower, upper)
        var next = pointerHides
        next[index].start = start
        next[index].end = end
        pointerHides = next
        onPointerHides?(next, finished)
    }

    /// Changes one mask's times inside the recording (masks may overlap) and reports all of them.
    private func moveMask(_ id: UUID, finished: Bool, _ change: (VideoMask) -> (TimeInterval, TimeInterval)) {
        guard let index = masks.firstIndex(where: { $0.id == id }) else { return }
        let (start, end) = change(masks[index])
        var next = masks
        next[index].start = start
        next[index].end = end
        masks = next
        onMasks?(next, finished)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard duration > 0, point.y >= Self.filmRect.minY else { return nil }
        let menu = MainUI.ActionMenu()
        switch zoomHit(point) ?? speedHit(point) ?? maskHit(point) ?? hideHit(point) ?? cutHit(point) {
        case .zoomMove(let id, _)?, .zoomStart(let id)?, .zoomEnd(let id)?:
            onSelectZoom?(id)
            menu.add(L("Delete Zoom"), symbol: "trash") { [weak self] in self?.onDelete?() }
        case .speedMove(let id, _)?, .speedStart(let id)?, .speedEnd(let id)?:
            onSelectSpeed?(id)
            let current = speeds.first { $0.id == id }?.rate
            for rate in VideoSpeed.rates {
                let item = menu.add(VideoEditorFormat.zoomScale(rate)) { [weak self] in self?.onSpeedRate?(id, rate) }
                item.state = current.map { abs($0 - rate) < 0.001 } == true ? .on : .off
            }
            menu.addItem(.separator())
            menu.add(L("Remove Speed-Up"), symbol: "trash") { [weak self] in self?.onDelete?() }
        case .maskMove(let id, _)?, .maskStart(let id)?, .maskEnd(let id)?:
            onSelectMask?(id)
            menu.add(L("Delete Mask"), symbol: "trash") { [weak self] in self?.onDelete?() }
        case .hideMove(let id, _)?, .hideStart(let id)?, .hideEnd(let id)?:
            onSelectPointerHide?(id)
            menu.add(L("Show Pointer Here"), symbol: "eye") { [weak self] in self?.onDelete?() }
        case .cutMove(let id, _)?, .cutStart(let id)?, .cutEnd(let id)?:
            onSelectCut?(id)
            menu.add(L("Restore Cut"), symbol: "arrow.uturn.backward") { [weak self] in self?.onDelete?() }
        case nil where captionHit(point) != nil:
            guard let index = Self.caption(of: captionHit(point)) else { return nil }
            onChooseCaption?(index)
            menu.add(L("Change Text…"), symbol: "character.cursor.ibeam") { [weak self] in self?.onEditCaption?(index) }
            menu.add(L("Remove Caption"), symbol: "trash") { [weak self] in self?.onRemoveCaption?(index) }
        case nil where keyHit(point) != nil:
            guard let card = keyHit(point) else { return nil }
            menu.add(isHidden(card) ? L("Show Keys Here") : L("Hide Keys Here"), symbol: isHidden(card) ? "eye" : "eye.slash") { [weak self] in
                self?.onToggleKey?(card.start)
            }
        default:
            let time = self.time(for: point.x)
            menu.add(L("Add Zoom Here"), symbol: "plus.magnifyingglass") { [weak self] in self?.onAddZoom?(time) }
            menu.add(L("Speed Up Here"), symbol: "hare") { [weak self] in self?.onAddSpeed?(time) }
            menu.add(L("Mask Here"), symbol: "eye.slash.circle") { [weak self] in self?.onAddMask?(time) }
            if canHidePointer { menu.add(L("Hide Pointer Here"), symbol: "eye.slash") { [weak self] in self?.onAddPointerHide?(time) } }
            menu.add(L("Cut Here"), symbol: "scissors") { [weak self] in self?.onAddCut?(time) }
        }
        return menu
    }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: lanesRect, xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall).fill() }
    override var focusRingMaskBounds: NSRect { lanesRect }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        guard duration > 0 else { return [] }
        let masks: [NSAccessibilityElement] = hiddenLanes.contains(.masks) ? [] : maskElements
        let captions: [NSAccessibilityElement] = hiddenLanes.contains(.captions) ? [] : captionElements
        let segments: [NSAccessibilityElement] = zoomElements + speedElements + masks + hideElements + keyElements
        return [startElement, endElement] + segments + captions + cutElements
    }

    private func updateElements() {
        guard duration > 0 else { return }
        for element in [startElement, endElement] { element.refresh() }
        if zoomElements.count != zooms.count { zoomElements = zooms.map { _ in ZoomSegmentElement(timeline: self) } }
        for (element, zoom) in zip(zoomElements, zooms) { element.refresh(zoom, chosen: zoom.id == selectedZoom) }
        if cutElements.count != cuts.count { cutElements = cuts.map { _ in CutSegmentElement(timeline: self) } }
        for (element, cut) in zip(cutElements, cuts) { element.refresh(cut, chosen: cut.id == selectedCut) }
        if speedElements.count != speeds.count { speedElements = speeds.map { _ in SpeedSegmentElement(timeline: self) } }
        for (element, speed) in zip(speedElements, speeds) { element.refresh(speed, chosen: speed.id == selectedSpeed) }
        if maskElements.count != masks.count { maskElements = masks.map { _ in MaskSegmentElement(timeline: self) } }
        for (element, mask) in zip(maskElements, masks) { element.refresh(mask, chosen: mask.id == selectedMask) }
        if hideElements.count != pointerHides.count { hideElements = pointerHides.map { _ in HideSegmentElement(timeline: self) } }
        for (element, hide) in zip(hideElements, pointerHides) { element.refresh(hide, chosen: hide.id == selectedPointerHide) }
        if keyElements.count != keyCards.count { keyElements = keyCards.map { _ in KeySegmentElement(timeline: self) } }
        for (element, card) in zip(keyElements, keyCards) { element.refresh(card, hidden: isHidden(card)) }
        if captionElements.count != captionLines.count { captionElements = captionLines.map { _ in CaptionSegmentElement(timeline: self) } }
        for (index, element) in captionElements.enumerated() { element.refresh(captionLines[index], index: index) }
    }

    /// Moves a handle from VoiceOver: a frame per step.
    fileprivate func nudge(isStart: Bool, by delta: TimeInterval) {
        let minimum = min(Self.minimumLength, duration)
        if isStart { onTrim?(min(max(0, start + delta), end - minimum), end, true) }
        else { onTrim?(start, max(min(duration, end + delta), start + minimum), true) }
    }

    fileprivate func chooseZoom(_ id: UUID) { onSelectZoom?(id) }
    fileprivate func chooseCut(_ id: UUID) { onSelectCut?(id) }
    fileprivate func chooseSpeed(_ id: UUID) { onSelectSpeed?(id) }
    fileprivate func choosePointerHide(_ id: UUID) { onSelectPointerHide?(id) }
    fileprivate func chooseMask(_ id: UUID) { onSelectMask?(id) }
    fileprivate func toggleKey(_ start: TimeInterval) { onToggleKey?(start) }
    fileprivate func chooseCaption(_ index: Int) { onChooseCaption?(index) }
    fileprivate func editCaption(_ index: Int) { onEditCaption?(index) }

    /// Steps a speed-up to the next rate offered, faster or slower.
    fileprivate func stepRate(_ id: UUID, faster: Bool) {
        guard let rate = speeds.first(where: { $0.id == id })?.rate else { return }
        let next = faster ? VideoSpeed.rates.first { $0 > rate + 0.001 } : VideoSpeed.rates.last { $0 < rate - 0.001 }
        if let next { onSpeedRate?(id, next) }
    }
}

/// One trim handle as an adjustable VoiceOver element.
private final class TrimHandleElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private let isStart: Bool

    init(timeline: VideoTimelineView, isStart: Bool) {
        self.timeline = timeline
        self.isStart = isStart
        super.init()
        setAccessibilityRole(.slider)
        setAccessibilityLabel(isStart ? L("Trim Start") : L("Trim End"))
        setAccessibilityParent(timeline)
    }

    func refresh() {
        guard let timeline else { return }
        let time = isStart ? timeline.start : timeline.end
        setAccessibilityValue(VideoEditorFormat.clock(time, digits: 1))
        let x = timeline.x(for: time) + (isStart ? -VideoTimelineView.handleWidth : 0)
        setAccessibilityFrameInParentSpace(NSRect(x: x, y: VideoTimelineView.filmRect.minY, width: VideoTimelineView.handleWidth,
                                                  height: timeline.lanesRect.height))
    }

    override func accessibilityPerformIncrement() -> Bool { timeline?.nudge(isStart: isStart, by: timeline?.frameStep ?? 0.1); return true }
    override func accessibilityPerformDecrement() -> Bool { timeline?.nudge(isStart: isStart, by: -(timeline?.frameStep ?? 0.1)); return true }
}

/// A zoom on the timeline as a VoiceOver button that chooses it (its settings are then in the inspector).
private final class ZoomSegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var id: UUID?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(timeline)
    }

    func refresh(_ zoom: VideoZoom, chosen: Bool) {
        guard let timeline else { return }
        id = zoom.id
        setAccessibilityLabel(L("Zoom %@", VideoEditorFormat.zoomScale(zoom.scale)))
        setAccessibilityValue(VideoEditorFormat.clock(zoom.start, digits: 1) + " – " + VideoEditorFormat.clock(zoom.end, digits: 1) + (chosen ? ", " + L("Selected") : ""))
        setAccessibilityFrameInParentSpace(timeline.rect(of: zoom))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id else { return false }
        timeline?.chooseZoom(id)
        return true
    }
}

/// A speed-up on the timeline as an adjustable VoiceOver element: pressing chooses it, incrementing makes it faster.
private final class SpeedSegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var id: UUID?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.slider)
        setAccessibilityParent(timeline)
    }

    func refresh(_ speed: VideoSpeed, chosen: Bool) {
        guard let timeline else { return }
        id = speed.id
        setAccessibilityLabel(L("Speed-Up %@", VideoEditorFormat.zoomScale(speed.rate)))
        setAccessibilityValue(VideoEditorFormat.zoomScale(speed.rate) + ", " + VideoEditorFormat.clock(speed.start, digits: 1) + " – "
                              + VideoEditorFormat.clock(speed.end, digits: 1) + (chosen ? ", " + L("Selected") : ""))
        setAccessibilityFrameInParentSpace(timeline.rect(of: speed))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id else { return false }
        timeline?.chooseSpeed(id)
        return true
    }
    override func accessibilityPerformIncrement() -> Bool {
        guard let id else { return false }
        timeline?.stepRate(id, faster: true)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard let id else { return false }
        timeline?.stepRate(id, faster: false)
        return true
    }
}

/// A part with the pointer hidden as a VoiceOver button that chooses it (⌫ then shows the pointer there again).
private final class HideSegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var id: UUID?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Pointer Hidden"))
        setAccessibilityParent(timeline)
    }

    func refresh(_ hide: VideoPointerHide, chosen: Bool) {
        guard let timeline else { return }
        id = hide.id
        setAccessibilityValue(VideoEditorFormat.clock(hide.start, digits: 1) + " – " + VideoEditorFormat.clock(hide.end, digits: 1) + (chosen ? ", " + L("Selected") : ""))
        setAccessibilityFrameInParentSpace(timeline.rect(of: hide))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id else { return false }
        timeline?.choosePointerHide(id)
        return true
    }
}

/// A mask as a VoiceOver button that chooses it (⌫ then deletes it).
private final class MaskSegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var id: UUID?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(timeline)
    }

    func refresh(_ mask: VideoMask, chosen: Bool) {
        guard let timeline else { return }
        id = mask.id
        setAccessibilityLabel(L("Mask: %@", mask.kind.name))
        setAccessibilityValue(VideoEditorFormat.clock(mask.start, digits: 1) + " – " + VideoEditorFormat.clock(mask.end, digits: 1) + (chosen ? ", " + L("Selected") : ""))
        setAccessibilityFrameInParentSpace(timeline.rect(of: mask))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id else { return false }
        timeline?.chooseMask(id)
        return true
    }
}

/// A caption as a VoiceOver button that goes to it, with an action that changes its words.
private final class CaptionSegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var index: Int?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(timeline)
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: L("Change Text…")) { [weak self] in
            guard let self, let index = self.index else { return false }
            self.timeline?.editCaption(index)
            return true
        }])
    }

    func refresh(_ line: CaptionLine, index: Int) {
        guard let timeline else { return }
        self.index = index
        setAccessibilityLabel(L("Caption: %@", line.text))
        setAccessibilityValue(VideoEditorFormat.clock(line.start, digits: 1) + " – " + VideoEditorFormat.clock(line.end, digits: 1))
        setAccessibilityFrameInParentSpace(timeline.rect(of: line))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let index else { return false }
        timeline?.chooseCaption(index)
        return true
    }
}

/// A key card as a VoiceOver button that hides it, or shows it again.
private final class KeySegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var start: TimeInterval?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(timeline)
    }

    func refresh(_ card: VideoKeyCard, hidden: Bool) {
        guard let timeline else { return }
        start = card.start
        setAccessibilityLabel(L("Keys: %@", card.text))
        setAccessibilityValue(VideoEditorFormat.clock(card.start, digits: 1) + (hidden ? ", " + L("Hidden") : ""))
        setAccessibilityHelp(hidden ? L("Shows these keys in the video again") : L("Leaves these keys out of the video"))
        setAccessibilityFrameInParentSpace(timeline.rect(of: card))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let start else { return false }
        timeline?.toggleKey(start)
        return true
    }
}

/// A cut on the timeline as a VoiceOver button that chooses it (⌫ then restores the part).
private final class CutSegmentElement: NSAccessibilityElement {
    private weak var timeline: VideoTimelineView?
    private var id: UUID?

    init(timeline: VideoTimelineView) {
        self.timeline = timeline
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Cut [video]"))
        setAccessibilityParent(timeline)
    }

    func refresh(_ cut: VideoCut, chosen: Bool) {
        guard let timeline else { return }
        id = cut.id
        setAccessibilityValue(VideoEditorFormat.clock(cut.start, digits: 1) + " – " + VideoEditorFormat.clock(cut.end, digits: 1) + (chosen ? ", " + L("Selected") : ""))
        setAccessibilityFrameInParentSpace(timeline.rect(of: cut))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let id else { return false }
        timeline?.chooseCut(id)
        return true
    }
}

// MARK: - Media for the timeline

enum VideoEditorMedia {
    /// Makes filmstrip frames about 96 px high, within `tolerance` seconds of the times asked for; an `hdr` recording's
    /// as they are, for `VideoHDR.standard` to bring into range as the preview does.
    static func frameGenerator(url: URL, aspect: CGSize, tolerance: TimeInterval, hdr: Bool = false) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        if hdr { VideoHDR.keepsRange(generator) }
        let height: CGFloat = 96
        generator.maximumSize = CGSize(width: max(16, height * aspect.width / max(1, aspect.height)), height: height)
        let tolerance = CMTime(seconds: tolerance, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return generator
    }

    /// `count` frames spread over the recording, about 96 px high.
    static func filmstrip(url: URL, duration: TimeInterval, aspect: CGSize, count: Int, hdr: Bool = false) async -> [CGImage] {
        guard duration > 0, count > 0 else { return [] }
        let generator = frameGenerator(url: url, aspect: aspect, tolerance: duration / Double(count) / 2, hdr: hdr)
        var images: [CGImage] = []
        for index in 0..<count {
            if Task.isCancelled { generator.cancelAllCGImageGeneration(); return images }
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { images.append(VideoHDR.standard(image)) }
        }
        return images
    }

    /// Peak level (0…1) of an audio track in `buckets` equal slices of time.
    static func waveform(url: URL, trackIndex: Int, duration: TimeInterval, buckets: Int) async -> [Float]? {
        guard !Task.isCancelled, trackIndex >= 0 else { return nil }
        let worker = Task.detached(priority: .utility) { () -> [Float]? in
            guard !Task.isCancelled else { return nil }
            let asset = AVURLAsset(url: url)
            guard duration > 0, buckets > 0, let tracks = try? await asset.loadTracks(withMediaType: .audio), trackIndex < tracks.count,
                  let reader = try? AVAssetReader(asset: asset) else { return nil }
            let rate = 8_000.0
            let output = AVAssetReaderTrackOutput(track: tracks[trackIndex], outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }
            var peaks = [Float](repeating: 0, count: buckets)
            let samplesPerBucket = max(1, duration * rate / Double(buckets))
            while let sample = output.copyNextSampleBuffer() {
                if Task.isCancelled { reader.cancelReading(); return nil }
                guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
                let first = Int(CMSampleBufferGetPresentationTimeStamp(sample).seconds * rate)
                // The samples in one run: a buffer in pieces is copied together first.
                let total = CMBlockBufferGetDataLength(block)
                let byteCount = total / MemoryLayout<Float>.size * MemoryLayout<Float>.size
                var values = [Float](repeating: 0, count: byteCount / MemoryLayout<Float>.size)
                guard byteCount > 0, values.withUnsafeMutableBytes({ bytes in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: bytes.baseAddress!)
                }) == kCMBlockBufferNoErr else { continue }
                for (index, value) in values.enumerated() {
                    let bucket = min(buckets - 1, max(0, Int(Double(first + index) / samplesPerBucket)))
                    peaks[bucket] = max(peaks[bucket], abs(value))
                }
            }
            guard reader.status == .completed else { return nil }
            // Quiet recordings still show their shape; silence stays flat.
            let loudest = max(peaks.max() ?? 0, 0.05)
            return peaks.map { min(1, $0 / loudest) }
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }
}

// MARK: - Small views

enum VideoEditorFormat {
    /// "01:36.08" (or "1:02:03.40"), with `digits` digits after the second.
    static func clock(_ seconds: TimeInterval, digits: Int = 2) -> String {
        let scale = digits == 1 ? 10 : 100
        let units = Int((max(0, seconds.isFinite ? seconds : 0) * Double(scale)).rounded())
        let fraction = units % scale, total = units / scale
        let tail = digits == 1 ? String(format: ".%01d", fraction) : String(format: ".%02d", fraction)
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) + tail }
        return String(format: "%02d:%02d", total / 60, total % 60) + tail
    }

    /// "0:15", or "0:01.5" for half-second steps.
    static func rulerLabel(_ seconds: TimeInterval, step: TimeInterval) -> String {
        if step < 1 {
            let tenths = Int((max(0, seconds) * 10).rounded()), total = tenths / 10
            return String(format: "%d:%02d.%d", total / 60, total % 60, tenths % 10)
        }
        let total = Int(seconds.rounded())
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "2×", "1.5×", "1.25×": a zoom's level or a speed-up's rate.
    static func zoomScale(_ scale: Double) -> String {
        let rounded = (scale * 100).rounded() / 100
        if rounded == rounded.rounded() { return "\(Int(rounded))×" }
        if (rounded * 10).rounded() == rounded * 10 { return String(format: "%.1f×", rounded) }
        return String(format: "%.2f×", rounded)
    }
}

/// Handles the editor's keys when no control takes them.
final class VideoEditorRootView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    override func draw(_ dirtyRect: NSRect) {
        VideoEditorStyle.panel.setFill()
        bounds.fill()
    }
}

/// A filled band with an optional line below or before it.
final class VideoEditorPane: NSView {
    private let fill: NSColor
    private let bottomLine: Bool
    private let leadingLine: Bool
    private let topLine: Bool

    init(fill: NSColor, bottomLine: Bool, leadingLine: Bool = false, topLine: Bool = false) {
        self.fill = fill; self.bottomLine = bottomLine; self.leadingLine = leadingLine; self.topLine = topLine
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill(); bounds.fill()
        Theme.line.setFill()
        if bottomLine { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if topLine { NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
        if leadingLine { NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill() }
    }
}

/// A one-point line between groups.
final class VideoEditorDivider: NSView {
    init() {
        super.init(frame: .zero)
        size(height: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) { Theme.line.setFill(); bounds.fill() }
}

/// The round play / pause button of the transport.
final class VideoPlayButton: NSButton {
    var isPlaying = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        title = ""; isBordered = false; bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 36).isActive = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? (isHighlighted ? 0.75 : 1) : 0.35
        RecordingBarStyle.text.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        guard let image = NSImage.symbol(isPlaying ? "pause.fill" : "play.fill", size: 13, weight: .bold) else { return }
        let size = image.size
        let offset: CGFloat = isPlaying ? 0 : 1
        image.tinted(VideoEditorStyle.panel).draw(in: NSRect(x: (bounds.width - size.width) / 2 + offset, y: (bounds.height - size.height) / 2,
                                                             width: size.width, height: size.height))
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill() }
}
