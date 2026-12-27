import Cocoa
import AVFoundation

// Spoken labels ("Speak After Each Shape"): once an arrow, line, rectangle,
// ellipse or step is drawn (a pen mark once the pen rests), the microphone listens, and what is said lands beside
// the shape as an ordinary text annotation. There is nothing to press: a pause ends the label, and drawing on skips
// it. The policies and the geometry here are pure; the key, the microphone and the stream to Soniox are in
// SonioxStream.swift, this Mac's own recognizer for when Soniox can't be reached in LocalSpeechStream.swift, the
// capsule, the notes and the toolbar switch in SpokenLabelViews.swift.

// MARK: - Placement

/// Where a spoken label goes beside the annotation it describes. Document coordinates, y-up; origins are a label's
/// bottom-left corner.
enum SpokenLabelPlacement {
    /// An arrowhead: how far it reaches back from its tip, and to each side.
    struct Head: Equatable {
        var length: CGFloat
        var halfWidth: CGFloat
        /// A double arrow has one at each end.
        var atBothEnds = false
    }

    enum Anchor: Equatable {
        /// An arrow or line from `start` to `end`: the label sits beside the middle, as its caption.
        case segment(start: CGPoint, end: CGPoint, lineWidth: CGFloat, head: Head?)
        /// A curved arrow through `middle`: beside the middle, outside the bend.
        case curve(start: CGPoint, middle: CGPoint, end: CGPoint, lineWidth: CGFloat, head: Head)
        /// A rectangle or ellipse: below, left-aligned, or above when there's no room.
        case box(CGRect, lineWidth: CGFloat)
        /// A pen stroke: past its end, continuing from `previous`.
        case strokeEnd(point: CGPoint, previous: CGPoint, lineWidth: CGFloat)
        /// A step: to its right, vertically centered.
        case counter(center: CGPoint, radius: CGFloat)
    }

    static let gap: CGFloat = 8
    /// How far a shaft turns from level (as the sine of its normal) before a label beside it slides all the way to
    /// hug the middle with a corner.
    static let cornerTurn: CGFloat = 0.5
    /// A shaft steeper than about 15° from upright gets its label on the right, not above.
    static let uprightNormal: CGFloat = 0.26
    /// Between a label and an earlier one it stacks against.
    static let labelSpacing: CGFloat = 2
    /// Longer labels wrap at this width.
    static let maxWidth: CGFloat = 320
    static let edgeInset: CGFloat = 4

    /// Where a label of `size` goes, clear of the earlier `labels`.
    static func origin(for size: CGSize, anchor: Anchor, within bounds: CGRect, avoiding labels: [CGRect] = []) -> CGPoint {
        let area = bounds.insetBy(dx: edgeInset, dy: edgeInset)
        let proposed: CGPoint
        switch anchor {
        case .segment, .curve:
            return besideShaft(shaft(anchor)!, size: size, area: area, avoiding: labels)
        case let .strokeEnd(point, previous, lineWidth):
            proposed = stacked(beyond(point, awayFrom: previous, size: size, lineWidth: lineWidth, area: area),
                               size: size, down: true, avoiding: labels)
        case let .box(rect, lineWidth):
            let below = stacked(CGPoint(x: rect.minX, y: rect.minY - gap - lineWidth / 2 - size.height), size: size, down: true, avoiding: labels)
            proposed = below.y >= area.minY ? below
                : stacked(CGPoint(x: rect.minX, y: rect.maxY + gap + lineWidth / 2), size: size, down: false, avoiding: labels)
        case let .counter(center, radius):
            let right = CGPoint(x: center.x + radius + gap, y: center.y - size.height / 2)
            proposed = stacked(right.x + size.width <= area.maxX ? right : CGPoint(x: center.x - radius - gap - size.width, y: right.y),
                               size: size, down: true, avoiding: labels)
        }
        return clamp(proposed, size: size, area: area)
    }

    /// The stretch of an arrow or line a label is written beside: through its middle, in its direction there.
    private struct Shaft {
        var tail: CGPoint
        var head: CGPoint
        /// The stroke, which the label stays off.
        var path: [CGPoint]
        /// Outside a curve's bend, where the stroke falls away from the label.
        var outside: CGVector?
        var lineWidth: CGFloat
        var arrowHead: Head?
    }

    private static func shaft(_ anchor: Anchor) -> Shaft? {
        switch anchor {
        case let .segment(start, end, lineWidth, head):
            return Shaft(tail: start, head: end, path: [start, end], lineWidth: lineWidth, arrowHead: head)
        case let .curve(start, middle, end, lineWidth, head):
            // Halfway along a quadratic curve it runs the way its chord does: the chord moved onto the middle.
            let shift = CGVector(dx: middle.x - (start.x + end.x) / 2, dy: middle.y - (start.y + end.y) / 2)
            let bend = hypot(shift.dx, shift.dy)
            return Shaft(tail: CGPoint(x: start.x + shift.dx, y: start.y + shift.dy), head: CGPoint(x: end.x + shift.dx, y: end.y + shift.dy),
                         path: curvePoints(start: start, middle: middle, end: end),
                         outside: bend > 0.5 ? CGVector(dx: shift.dx / bend, dy: shift.dy / bend) : nil, lineWidth: lineWidth, arrowHead: head)
        case .box, .strokeEnd, .counter:
            return nil
        }
    }

    /// Points along the quadratic curve from `start` through `middle` to `end`.
    static func curvePoints(start: CGPoint, middle: CGPoint, end: CGPoint) -> [CGPoint] {
        let control = CGPoint(x: 2 * middle.x - (start.x + end.x) / 2, y: 2 * middle.y - (start.y + end.y) / 2)
        return (0...16).map { step in
            let t = CGFloat(step) / 16, u = 1 - t
            return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x, y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
        }
    }

    /// An arrow's caption, the way it's written by hand: beside the middle of the shaft, as close as it gets without
    /// touching. Over the shaft (right of an upright one, outside a curve), else the other side, else stacked on past
    /// earlier labels; with no room by the middle, past the tail. Across a slanted shaft the label slides along it
    /// until its nearest corner sits by the middle, so it reads as pointing at that spot rather than at either end.
    private static func besideShaft(_ shaft: Shaft, size: CGSize, area: CGRect, avoiding labels: [CGRect]) -> CGPoint {
        let tail = shaft.tail, head = shaft.head, lineWidth = shaft.lineWidth
        let length = hypot(head.x - tail.x, head.y - tail.y)
        let along = length > 0.5 ? CGVector(dx: (head.x - tail.x) / length, dy: (head.y - tail.y) / length) : CGVector(dx: 1, dy: 0)
        let middle = CGPoint(x: (tail.x + head.x) / 2, y: (tail.y + head.y) / 2)
        let normal = CGVector(dx: -along.dy, dy: along.dx)
        let opposite = CGVector(dx: along.dy, dy: -along.dx)
        let over = shaft.outside.map { normal.dx * $0.dx + normal.dy * $0.dy >= 0 }
            ?? (abs(normal.dy) >= uprightNormal ? normal.dy > 0 : normal.dx > 0)
        let normals = over ? [normal, opposite] : [opposite, normal]
        let spots = normals.map { normal -> (origin: CGPoint, down: Bool) in
            let turnX = min(max(normal.dx / cornerTurn, -1), 1)
            let turnY = min(max(normal.dy / cornerTurn, -1), 1)
            let slide = turnX * along.dx * size.width / 2 + turnY * along.dy * size.height / 2
            let span = abs(along.dx) * size.width / 2 + abs(along.dy) * size.height / 2
            // By the head, the arrow is wider than its shaft.
            var clearance = gap + lineWidth / 2
            if let arrowHead = shaft.arrowHead {
                let headStart = length / 2 - arrowHead.length
                if slide + span > headStart || (arrowHead.atBothEnds && span - slide > headStart) {
                    clearance = max(clearance, arrowHead.halfWidth + 2)
                }
            }
            let reach = clearance + abs(normal.dx) * size.width / 2 + abs(normal.dy) * size.height / 2
            let center = CGPoint(x: middle.x + normal.dx * reach + along.dx * slide, y: middle.y + normal.dy * reach + along.dy * slide)
            return (CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), normal.dy <= 0)
        }
        func offLabels(_ origin: CGPoint) -> Bool { !labels.contains { $0.intersects(CGRect(origin: origin, size: size)) } }
        // Each spot as it is, then pushed past earlier labels: the first inside wins.
        for spot in spots where area.contains(CGRect(origin: spot.origin, size: size)) && offLabels(spot.origin) { return spot.origin }
        for spot in spots {
            let origin = stacked(spot.origin, size: size, down: spot.down, avoiding: labels)
            if area.contains(CGRect(origin: origin, size: size)) && offLabels(origin) { return origin }
        }
        // Near an edge: pulled inside, if that leaves it off the stroke.
        let clearance = lineWidth / 2 + 1
        for spot in spots {
            let origin = clamp(stacked(spot.origin, size: size, down: spot.down, avoiding: labels), size: size, area: area)
            if !path(shaft.path, hits: CGRect(origin: origin, size: size).insetBy(dx: -clearance, dy: -clearance)), offLabels(origin) { return origin }
        }
        let past = beyond(shaft.path[0], awayFrom: shaft.path[1], size: size, lineWidth: lineWidth, area: area)
        return clamp(stacked(past, size: size, down: true, avoiding: labels), size: size, area: area)
    }

    /// Moves a label at `origin` on past each earlier label it would overlap: down, or up when `down` is false.
    private static func stacked(_ origin: CGPoint, size: CGSize, down: Bool, avoiding labels: [CGRect]) -> CGPoint {
        var rect = CGRect(origin: origin, size: size)
        for _ in labels.indices {
            guard let label = labels.first(where: { $0.intersects(rect) }) else { break }
            rect.origin.y = down ? label.minY - labelSpacing - size.height : label.maxY + labelSpacing
        }
        return rect.origin
    }

    /// Tries straight past `point`, then either side of it, each kept inside `area`; the first spot clear of the
    /// stroke from `point` toward `other` wins, else the straight one.
    private static func beyond(_ point: CGPoint, awayFrom other: CGPoint, size: CGSize, lineWidth: CGFloat, area: CGRect) -> CGPoint {
        let dx = point.x - other.x, dy = point.y - other.y
        let length = hypot(dx, dy)
        let unit = length > 0.5 ? CGVector(dx: dx / length, dy: dy / length) : CGVector(dx: -1, dy: 0)
        let directions = [unit, CGVector(dx: -unit.dy, dy: unit.dx), CGVector(dx: unit.dy, dy: -unit.dx)]
        let candidates = directions.map { direction -> CGPoint in
            let reach = gap + lineWidth / 2 + abs(direction.dx) * size.width / 2 + abs(direction.dy) * size.height / 2
            let origin = CGPoint(x: point.x + direction.dx * reach - size.width / 2, y: point.y + direction.dy * reach - size.height / 2)
            return clamp(origin, size: size, area: area)
        }
        let clearance = gap / 2 + lineWidth / 2
        return candidates.first { origin in
            !segment(from: point, to: length > 0.5 ? other : point, hits: CGRect(origin: origin, size: size).insetBy(dx: -clearance, dy: -clearance))
        } ?? candidates[0]
    }

    /// Liang–Barsky: whether the segment from `a` to `b` touches `rect`.
    static func segment(from a: CGPoint, to b: CGPoint, hits rect: CGRect) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var enter: CGFloat = 0, exit: CGFloat = 1
        for (p, q) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x), (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
            if p == 0 {
                if q < 0 { return false }
                continue
            }
            let t = q / p
            if p < 0 { enter = max(enter, t) } else { exit = min(exit, t) }
            if enter > exit { return false }
        }
        return true
    }

    private static func path(_ points: [CGPoint], hits rect: CGRect) -> Bool {
        zip(points, points.dropFirst()).contains { segment(from: $0, to: $1, hits: rect) }
    }

    static func clamp(_ origin: CGPoint, size: CGSize, area: CGRect) -> CGPoint {
        let x = size.width >= area.width ? area.minX : min(max(origin.x, area.minX), area.maxX - size.width)
        let y = size.height >= area.height ? area.maxY - size.height : min(max(origin.y, area.minY), area.maxY - size.height)
        return CGPoint(x: x, y: y)
    }

    /// Whether `rect` lies over the annotation itself.
    static func covers(_ anchor: Anchor, _ rect: CGRect) -> Bool {
        switch anchor {
        case let .segment(start, end, lineWidth, _):
            return segment(from: start, to: end, hits: rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2))
        case let .curve(start, middle, end, lineWidth, _):
            return path(curvePoints(start: start, middle: middle, end: end), hits: rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2))
        case let .strokeEnd(point, previous, lineWidth):
            return segment(from: point, to: previous, hits: rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2))
        case let .box(box, lineWidth):
            return rect.intersects(box.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2))
        case let .counter(center, radius):
            return rect.intersects(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
    }

    /// Around the annotation, near enough: its stroke, its head and its box.
    static func extent(of anchor: Anchor) -> CGRect {
        func around(_ points: [CGPoint], _ reach: CGFloat) -> CGRect {
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).insetBy(dx: -reach, dy: -reach)
        }
        switch anchor {
        case let .segment(start, end, lineWidth, head): return around([start, end], max(lineWidth / 2, head?.halfWidth ?? 0))
        case let .curve(start, middle, end, lineWidth, head): return around([start, middle, end], max(lineWidth / 2, head.halfWidth))
        case let .strokeEnd(point, previous, lineWidth): return around([point, previous], lineWidth / 2)
        case let .box(box, lineWidth): return box.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        case let .counter(center, radius): return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
    }
}

extension SpokenLabelPlacement.Anchor {
    /// The same anchor after `transform`, a uniform scale and a move: from document points to the screen's.
    func applying(_ transform: CGAffineTransform) -> Self {
        let scale = transform.a
        func point(_ point: CGPoint) -> CGPoint { point.applying(transform) }
        func head(_ head: SpokenLabelPlacement.Head) -> SpokenLabelPlacement.Head {
            .init(length: head.length * scale, halfWidth: head.halfWidth * scale, atBothEnds: head.atBothEnds)
        }
        switch self {
        case let .segment(start, end, lineWidth, arrowHead):
            return .segment(start: point(start), end: point(end), lineWidth: lineWidth * scale, head: arrowHead.map(head))
        case let .curve(start, middle, end, lineWidth, arrowHead):
            return .curve(start: point(start), middle: point(middle), end: point(end), lineWidth: lineWidth * scale, head: head(arrowHead))
        case let .box(rect, lineWidth):
            return .box(rect.applying(transform), lineWidth: lineWidth * scale)
        case let .strokeEnd(end, previous, lineWidth):
            return .strokeEnd(point: point(end), previous: point(previous), lineWidth: lineWidth * scale)
        case let .counter(center, radius):
            return .counter(center: point(center), radius: radius * scale)
        }
    }
}

extension SpokenLabelPlacement.Anchor {
    /// The anchor as the host app's placement takes it.
    var hostAnchor: SpokenLabelHostAnchor {
        switch self {
        case let .segment(start, end, lineWidth, _): return .segment(start: start, end: end, lineWidth: lineWidth)
        case let .curve(start, _, end, lineWidth, _): return .segment(start: start, end: end, lineWidth: lineWidth)
        case let .box(rect, lineWidth): return .box(rect, lineWidth: lineWidth)
        case let .strokeEnd(point, previous, lineWidth): return .strokeEnd(point: point, previous: previous, lineWidth: lineWidth)
        case let .counter(center, _): return .counter(center: center)
        }
    }
}

extension AnnotationItem {
    /// What a spoken label goes beside, measured as `AnnotationRenderer` draws it; nil for annotations no label
    /// describes.
    var spokenLabelAnchor: SpokenLabelPlacement.Anchor? {
        switch tool {
        case .arrow, .line:
            var head: SpokenLabelPlacement.Head?
            if tool == .arrow {
                if arrowStyle == .tapered {
                    let length = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
                    head = .init(length: min([14, 20, 28][size.rawValue], length * 0.45), halfWidth: segmentReach)
                } else {
                    let arrowHead = AnnotationRenderer.arrowHead(for: size)
                    head = .init(length: arrowHead.length, halfWidth: arrowHead.halfWidth, atBothEnds: arrowStyle == .double)
                }
            }
            if effectiveCurve != 0, let head {
                return .curve(start: startPoint, middle: curveMidpoint, end: endPoint, lineWidth: strokeWidth, head: head)
            }
            return .segment(start: startPoint, end: endPoint, lineWidth: strokeWidth, head: head)
        case .rectangle, .ellipse:
            return .box(boundingRect, lineWidth: strokeWidth)
        case .brush:
            guard let last = points.last else { return nil }
            // The way the pen was going at the end, over the last stretch long enough to tell.
            let previous = points.reversed().first { hypot($0.x - last.x, $0.y - last.y) >= 12 } ?? points.first ?? last
            return .strokeEnd(point: last, previous: previous, lineWidth: strokeWidth)
        case .step:
            let label = (stepLabel as NSString).size(withAttributes: [.font: Theme.digits(size.fontSize, .semibold)])
            return .counter(center: startPoint, radius: max(size.fontSize + 14, label.width + 14) / 2)
        default:
            return nil
        }
    }
}

enum SpokenLabels {
    /// The text annotation `words` become beside `shape`: its color, opaque, and its size, in the canvas's text
    /// `style`, wrapped past `SpokenLabelPlacement.maxWidth`, clear of the text already in `labels`.
    /// `placement`: the host app's (`SpokenLabelHost.placement`), in place of NeatShot's.
    static func label(_ words: String, for shape: AnnotationItem, style: TextStyle, area: CGRect, avoiding labels: [CGRect],
                      placement: ((CGSize, SpokenLabelHostAnchor, CGRect, [CGRect]) -> CGPoint)? = nil) -> AnnotationItem {
        var item = AnnotationItem(tool: .text, color: shape.color.withAlphaComponent(1), size: shape.size, text: words, textStyle: style)
        let wrap = SpokenLabelPlacement.maxWidth + item.textInset.width * 2
        if item.textSize.width > wrap { item.textWidth = wrap }
        if let anchor = shape.spokenLabelAnchor {
            if let placement {
                item.startPoint = placement(item.textSize, anchor.hostAnchor, area, labels)
            } else {
                item.startPoint = SpokenLabelPlacement.origin(for: item.textSize, anchor: anchor, within: area, avoiding: labels)
            }
        }
        return item
    }

    /// Where text already is, so a new label stacks beside it instead of over it.
    static func textRects(_ annotations: [AnnotationItem]) -> [CGRect] {
        annotations.filter { $0.tool == .text }.map { CGRect(origin: $0.startPoint, size: $0.textSize) }
    }
}

// MARK: - Capsule

/// The listening capsule, like Dictation's: ✕ drops the label, the level shows in the middle, ✓ stops and places what
/// was heard. It sits where the label will go, then beside the words once they show. Screen points.
enum SpokenLabelControls {
    enum Hit: Equatable {
        case cancel
        case stop
        /// The capsule between the buttons: swallowed, so no shape starts there.
        case capsule
    }

    static let size = CGSize(width: 104, height: 30)
    static let buttonSide: CGFloat = 21
    static let inset: CGFloat = 5
    static let textGap: CGFloat = 6
    /// A click just outside a button still counts.
    static let buttonSlop: CGFloat = 3

    static func cancelRect(in capsule: CGRect) -> CGRect {
        CGRect(x: capsule.minX + inset, y: capsule.midY - buttonSide / 2, width: buttonSide, height: buttonSide)
    }

    static func stopRect(in capsule: CGRect) -> CGRect {
        CGRect(x: capsule.maxX - inset - buttonSide, y: capsule.midY - buttonSide / 2, width: buttonSide, height: buttonSide)
    }

    static func levelRect(in capsule: CGRect) -> CGRect { capsule.insetBy(dx: inset + buttonSide + 6, dy: 4) }

    static func hit(_ point: CGPoint, capsule: CGRect) -> Hit? {
        if cancelRect(in: capsule).insetBy(dx: -buttonSlop, dy: -buttonSlop).contains(point) { return .cancel }
        if stopRect(in: capsule).insetBy(dx: -buttonSlop, dy: -buttonSlop).contains(point) { return .stop }
        return capsule.contains(point) ? .capsule : nil
    }

    // MARK: Level bars

    static let barCount = 5
    static let barWidth: CGFloat = 3
    static let barSpacing: CGFloat = 3
    static var barsWidth: CGFloat { CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing }
    /// How much of the level each bar shows: the middle one all of it.
    static let barShares: [CGFloat] = [0.55, 0.8, 1, 0.8, 0.55]

    /// The bars' left edges, centered in the capsule in both phases.
    static func barXs(in capsule: CGRect) -> [CGFloat] {
        let start = capsule.midX - barsWidth / 2
        return (0..<barCount).map { start + CGFloat($0) * (barWidth + barSpacing) }
    }

    /// A listening bar's height at `level` (0…1, as `displayLevel` shows it).
    static func barHeight(index: Int, level: Double, in capsule: CGRect) -> CGFloat {
        let room = levelRect(in: capsule).height
        return min(room, max(3, 3 + (room - 3) * CGFloat(level) * barShares[min(max(index, 0), barCount - 1)]))
    }

    /// The microphone's level as the bars show it: a quiet room at the bottom, talking near the top.
    static func displayLevel(_ level: Double) -> Double { min(1, max(0, (level - 0.3) / 0.45)) }

    // MARK: Finishing

    /// Space between the bars and the walls of the finishing pill.
    static let finishingPadding: CGFloat = 13
    /// One pass of the light through the bars.
    static let finishingPeriod: CFTimeInterval = 1.2
    /// Bar heights while the light runs: resting, and at its brightest.
    static let finishingRestHeight: CGFloat = 4
    static let finishingPeakHeight: CGFloat = 14
    /// The heights the bars hold under Reduce Motion.
    static let finishingStillHeights: [CGFloat] = [6, 9, 12, 9, 6]

    /// Once ✓ is pressed (or the pause is heard) the buttons go and the capsule draws in around its bars, which stay
    /// where they were.
    static func finishingFrame(around capsule: CGRect) -> CGRect {
        let width = barsWidth + 2 * finishingPadding
        return CGRect(x: capsule.midX - width / 2, y: capsule.minY, width: width, height: capsule.height)
    }

    /// One finishing bar at `time`: its height and how lit it is (0 resting, 1 brightest). A light runs left to right
    /// through still bars, entering and leaving outside the row, so the loop has no seam. Under Reduce Motion the bars
    /// hold still and half lit.
    static func finishingBar(index: Int, time: CFTimeInterval, reduceMotion: Bool) -> (height: CGFloat, glow: CGFloat) {
        guard !reduceMotion else { return (finishingStillHeights[min(max(index, 0), finishingStillHeights.count - 1)], 0.35) }
        let phase = time.truncatingRemainder(dividingBy: finishingPeriod) / finishingPeriod
        let center = -0.5 + 2 * phase
        let distance = (Double(index) / Double(barCount - 1) - center) / 0.24
        let glow = CGFloat(exp(-distance * distance))
        return (finishingRestHeight + (finishingPeakHeight - finishingRestHeight) * glow, glow)
    }

    /// At the label's spot until words show; then below them, above, right or left, the first side inside `bounds`
    /// that's clear of the words, the annotation and the earlier `labels`.
    static func frame(anchor: SpokenLabelPlacement.Anchor, words: CGRect?, within bounds: CGRect, avoiding labels: [CGRect] = []) -> CGRect {
        typealias Placement = SpokenLabelPlacement
        guard let words, !words.isEmpty else {
            return CGRect(origin: Placement.origin(for: size, anchor: anchor, within: bounds, avoiding: labels), size: size)
        }
        let area = bounds.insetBy(dx: Placement.edgeInset, dy: Placement.edgeInset)
        let candidates = [
            CGPoint(x: words.minX, y: words.minY - textGap - size.height),
            CGPoint(x: words.minX, y: words.maxY + textGap),
            CGPoint(x: words.maxX + textGap, y: words.midY - size.height / 2),
            CGPoint(x: words.minX - textGap - size.width, y: words.midY - size.height / 2)
        ].map { CGRect(origin: Placement.clamp($0, size: size, area: area), size: size) }
        return candidates.first { candidate in
            !candidate.intersects(words) && !Placement.covers(anchor, candidate) && !labels.contains { $0.intersects(candidate) }
        } ?? candidates[0]
    }

    /// The guide of the first labels: right of the capsule, then left, below or above, the first side inside `bounds`
    /// that's clear of the capsule, the annotation and the earlier `labels`.
    static func guideFrame(size guideSize: CGSize, capsule: CGRect, anchor: SpokenLabelPlacement.Anchor, within bounds: CGRect,
                           avoiding labels: [CGRect] = []) -> CGRect {
        typealias Placement = SpokenLabelPlacement
        let area = bounds.insetBy(dx: Placement.edgeInset, dy: Placement.edgeInset)
        let candidates = [
            CGPoint(x: capsule.maxX + textGap, y: capsule.midY - guideSize.height / 2),
            CGPoint(x: capsule.minX - textGap - guideSize.width, y: capsule.midY - guideSize.height / 2),
            CGPoint(x: capsule.minX, y: capsule.minY - textGap - guideSize.height),
            CGPoint(x: capsule.minX, y: capsule.maxY + textGap)
        ].map { CGRect(origin: $0, size: guideSize) }
        let fits = candidates.first { candidate in
            area.contains(candidate) && !Placement.covers(anchor, candidate) && !labels.contains { $0.intersects(candidate) }
        }
        return fits ?? CGRect(origin: Placement.clamp(candidates[2].origin, size: guideSize, area: area), size: guideSize)
    }

    /// The tip offering the microphone, or a note, by the shape it's about and never over it: where the shape's label
    /// would go, else below, above, right or left of the shape, else the corner of `bounds` farthest from it. `stroke`
    /// is a pen mark's extent, which its anchor (the pen's last stretch) leaves out; `obstacles` are labels, bars and
    /// other shapes, kept clear of where there's room.
    static func tipFrame(size tipSize: CGSize, anchor: SpokenLabelPlacement.Anchor, stroke: CGRect? = nil, within bounds: CGRect,
                         avoiding obstacles: [CGRect] = []) -> CGRect {
        typealias Placement = SpokenLabelPlacement
        let area = bounds.insetBy(dx: Placement.edgeInset, dy: Placement.edgeInset)
        let shape = Placement.extent(of: anchor).union(stroke ?? .null), gap = Placement.gap
        func across(_ y: CGFloat) -> CGPoint { CGPoint(x: min(max(shape.minX, area.minX), area.maxX - tipSize.width), y: y) }
        func beside(_ x: CGFloat) -> CGPoint { CGPoint(x: x, y: min(max(shape.midY - tipSize.height / 2, area.minY), area.maxY - tipSize.height)) }
        // The label's own spot, not moved past labels and bars: past the capture toolbar it would be cut off from the shape.
        let candidates = [Placement.origin(for: tipSize, anchor: anchor, within: bounds),
                          across(shape.minY - gap - tipSize.height), across(shape.maxY + gap),
                          beside(shape.maxX + gap), beside(shape.minX - gap - tipSize.width)].map { CGRect(origin: $0, size: tipSize) }
        func clear(_ frame: CGRect) -> Bool {
            !Placement.covers(anchor, frame.insetBy(dx: -gap / 2, dy: -gap / 2)) && stroke?.intersects(frame) != true
        }
        if let fits = candidates.first(where: { area.contains($0) && clear($0) && !obstacles.contains(where: $0.intersects) })
            ?? candidates.first(where: { area.contains($0) && clear($0) }) {
            return fits
        }
        // No room beside it.
        let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX - tipSize.width, y: area.minY),
                       CGPoint(x: area.minX, y: area.maxY - tipSize.height), CGPoint(x: area.maxX - tipSize.width, y: area.maxY - tipSize.height)]
            .map { CGRect(origin: $0, size: tipSize) }
        func distance(_ frame: CGRect) -> CGFloat { hypot(frame.midX - shape.midX, frame.midY - shape.midY) }
        return corners.filter(clear).max { distance($0) < distance($1) } ?? corners.max { distance($0) < distance($1) }!
    }
}

// MARK: - When to stop

/// No key is held, so a label ends on its own: after speech and a pause, or without a label when nothing is said.
struct SpokenLabelAutoStop: Equatable {
    enum Decision: Equatable {
        case keep
        case finish
        /// Nothing was said.
        case giveUp
    }

    static let endSilence: TimeInterval = 1.2
    static let noSpeechTimeout: TimeInterval = 5
    static let maxDuration: TimeInterval = 30
    static let minSpeech: TimeInterval = 0.2
    /// Levels run from 0 at -60 dBFS to 1 at 0 dBFS; speech is at least this loud, and this much above the room.
    static let speechLevel: Double = 0.3
    static let speechMargin: Double = 0.15
    /// A pen mark often takes several strokes, so it starts listening once the pen has rested this long.
    static let penRest: TimeInterval = 0.5

    /// Shapes and pen strokes start listening; highlighter strokes, text, mosaics and the like don't.
    static func startsListening(after tool: AnnotationTool) -> Bool {
        [.arrow, .line, .rectangle, .ellipse, .step, .brush].contains(tool)
    }

    /// How long after the annotation listening starts: a pen stroke waits for the pen to rest, so the next stroke of
    /// the same mark skips it.
    static func listeningDelay(after tool: AnnotationTool) -> TimeInterval { tool == .brush ? penRest : 0 }

    private(set) var noiseFloor: Double = 0.15
    private(set) var elapsed: TimeInterval = 0
    private(set) var speech: TimeInterval = 0
    private(set) var silence: TimeInterval = 0
    /// Since the last piece loud enough to be speech: unlike `silence`, words coming back don't start it over.
    private(set) var quiet: TimeInterval = 0
    private(set) var heardWords = false

    var heardSpeech: Bool { heardWords || speech >= Self.minSpeech }

    var decision: Decision {
        if heardSpeech { return silence >= Self.endSilence || elapsed >= Self.maxDuration ? .finish : .keep }
        return elapsed >= Self.noSpeechTimeout ? .giveUp : .keep
    }

    /// One piece of audio: its level and how long it lasts.
    mutating func ingest(level: Double, seconds: TimeInterval) -> Decision {
        elapsed += seconds
        if level >= max(Self.speechLevel, noiseFloor + Self.speechMargin) {
            speech += seconds
            silence = 0
            quiet = 0
        } else {
            silence += seconds
            quiet += seconds
            // Drops quickly to a quiet room, rises slowly with steady noise.
            noiseFloor = level < noiseFloor ? (noiseFloor + level) / 2 : noiseFloor * 0.95 + level * 0.05
        }
        return decision
    }

    /// The recognizer returned words: speech for sure, and the pause starts over.
    mutating func recognizedWords() {
        heardWords = true
        silence = 0
    }
}

// MARK: - Failures

/// Why a label wasn't added, as the note beside the shape says it.
enum SpokenLabelFailure: Equatable {
    case microphoneUnavailable
    /// Speech was heard but no words came back, or the recognizer failed.
    case notHeard
    case offline
    /// 401 unauthenticated: user's Soniox API key was rejected.
    case invalidAPIKey
    /// 403 permission_denied: key lacks real-time transcription permission.
    case permissionDenied
    /// 402: user's Soniox account balance or monthly budget exhausted.
    case accountBilling
    /// 429: Soniox rate or concurrency limit.
    case rateLimited
    /// 5xx: Soniox temporarily unavailable.
    case unavailable
    /// Keychain could not be read.
    case keychainUnavailable
    /// No Soniox key is configured and on-device recognition isn't available on this Mac.
    case onDeviceUnavailable(LocalSpeechAvailability)
    /// The host app's recognizer failed (`EmbeddedCapture.spokenLabelHost`).
    case host(SpokenLabelHostFailure)

    init(_ failure: SonioxFailure) {
        switch failure {
        case .invalidKey: self = .invalidAPIKey
        case .permissionDenied: self = .permissionDenied
        case .billing: self = .accountBilling
        case .rateLimited: self = .rateLimited
        case .serverError: self = .unavailable
        case .connection: self = .offline
        case .timeout, .maxDuration, .refused: self = .notHeard
        }
    }

    init?(_ state: CloudSpeechState) {
        switch state {
        case .invalidKey: self = .invalidAPIKey
        case .permissionDenied: self = .permissionDenied
        case .billingExhausted: self = .accountBilling
        case .rateLimited: self = .rateLimited
        case .serverUnavailable: self = .unavailable
        case .offline: self = .offline
        case .keyStoreError: self = .keychainUnavailable
        case .unconfigured, .loading, .ready: return nil
        }
    }

    var message: String {
        switch self {
        case .microphoneUnavailable: return L("The microphone isn't available right now.")
        case .notHeard: return L("Couldn't hear that. Try again.")
        case .offline: return L("Couldn't connect. Check your internet connection.")
        case .invalidAPIKey: return L("Your Soniox API key wasn't accepted. Check it in Settings › Annotation.")
        case .permissionDenied: return L("Your Soniox API key doesn't allow real-time transcription. Check it in Settings › Annotation.")
        case .accountBilling: return L("Your Soniox account is out of credit or reached its budget. Check Soniox or Settings › Annotation.")
        case .rateLimited: return L("Soniox rate limit reached. Try again in a minute.")
        case .unavailable: return L("Soniox isn't available right now. Try again in a minute.")
        case .keychainUnavailable: return L("Couldn't read your Soniox API key from Keychain. Check Settings › Annotation.")
        case .onDeviceUnavailable(.requiresMacOS26):
            return L("On-device labels need macOS 26. Add a Soniox API key in Settings › Annotation.")
        case .onDeviceUnavailable:
            return L("No on-device speech model for this language. Add a Soniox API key in Settings › Annotation.")
        case .host(.microphoneDenied): return L("Allow the microphone in System Settings to speak labels.")
        case .host(.notSignedIn): return L("Sign in to speak labels.")
        case .host(.insufficientPoints): return L("Not enough points to transcribe this label.")
        case .host(.transcriptionFailed): return L("Couldn't hear that. Try again.")
        }
    }

    /// Account/key issues that should still be pointed out once even if on-device recognition handles the label.
    var needsUserAction: Bool {
        switch self {
        case .invalidAPIKey, .permissionDenied, .accountBilling, .keychainUnavailable: return true
        default: return false
        }
    }
}

// MARK: - Settings

/// Whether shapes listen for a label: the setting, and the microphone it needs.
enum SpokenLabelAvailability: Equatable {
    case on
    /// The setting is off.
    case off
    /// On, but macOS hasn't asked about the microphone yet. Only a click asks.
    case needsMicrophone
    /// On, but the microphone is off for NeatShot in System Settings.
    case microphoneDenied

    init(setting: Bool, microphone: AVAuthorizationStatus) {
        guard setting else { self = .off; return }
        switch microphone {
        case .authorized: self = .on
        case .notDetermined: self = .needsMicrophone
        default: self = .microphoneDenied
        }
    }
}

extension AppSettings {
    /// A spoken label has landed: the guide beside the capsule stops.
    fileprivate var spokenLabelSucceeded: Bool {
        get { defaults.bool(forKey: "ENShot.SpokenLabelSucceeded") }
        set { defaults.set(newValue, forKey: "ENShot.SpokenLabelSucceeded") }
    }
    /// How many canvases showed the guide.
    fileprivate var spokenLabelGuideCanvases: Int {
        get { defaults.integer(forKey: "ENShot.SpokenLabelGuideCanvases") }
        set { defaults.set(newValue, forKey: "ENShot.SpokenLabelGuideCanvases") }
    }
    /// The tip offering the microphone was shown.
    fileprivate var spokenLabelTipShown: Bool {
        get { defaults.bool(forKey: "ENShot.SpokenLabelTipShown") }
        set { defaults.set(newValue, forKey: "ENShot.SpokenLabelTipShown") }
    }
}

#if DEBUG
extension AppSettings {
    /// Runtime checks start from a first launch's guide and tip; the closure puts back what was there.
    func resetSpokenLabelTipsForTesting() -> () -> Void {
        let kept = (spokenLabelSucceeded, spokenLabelGuideCanvases, spokenLabelTipShown)
        (spokenLabelSucceeded, spokenLabelGuideCanvases, spokenLabelTipShown) = (false, 0, false)
        return { [self] in (spokenLabelSucceeded, spokenLabelGuideCanvases, spokenLabelTipShown) = kept }
    }
}
#endif

// MARK: - Session

/// What spoken labels record and transcribe with. Checks put fakes in, so nothing reaches the microphone, Keychain or network.
struct SpokenLabelServices {
    var microphoneStatus: () -> AVAuthorizationStatus
    /// Asks macOS for the microphone; the answer comes on the main thread.
    var requestMicrophone: (@escaping (Bool) -> Void) -> Void
    var makeMicrophone: () -> SpeechMicrophone
    /// Optional cloud speech engine (user's own Soniox API key in NeatShot; local-only default in NeatShotKit).
    var cloud: CloudSpeechProvider
    /// The languages to listen for, as Soniox codes.
    var languages: () -> [String]
    /// Words as the Mac writes them (Traditional Chinese for a Mac set to it).
    var script: (String) -> String
    /// This Mac's recognizer, used by default when no key is set or when cloud fails.
    var local: LocalSpeechSource? = nil
    /// Suppresses listening and unavailability notes in unrelated checks (`quietSpokenLabelServices`).
    var isQuiet: Bool = false

    /// No cloud service: each label is heard by this Mac's recognizer. The app sets its own (`live` in NeatShot).
    static let onDevice = SpokenLabelServices(
        microphoneStatus: { AVCaptureDevice.authorizationStatus(for: .audio) },
        requestMicrophone: { Permissions.requestAccess(.microphone, completion: $0) },
        makeMicrophone: { MicrophoneCapture() },
        cloud: LocalOnlySpeechProvider(),
        languages: { SonioxConfig.preferredLanguages },
        script: { SonioxConfig.inScript($0, traditional: SonioxConfig.writesTraditionalChinese) },
        local: LocalSpeech.shared)
}

/// One spoken label, from its shape to its words. The microphone records into it while the stream opens (or on-device
/// lookup finishes), so nothing said in the first moment is lost; if cloud fails, everything captured so far is replayed
/// once to this Mac's recognizer when available. Soniox gets the audio only once this Mac hears speech in it, so a shape
/// nobody speaks to sends nothing.
/// Main thread.
final class SpokenLabelSession {
    enum Phase: Equatable { case listening, transcribing, ended }
    enum Outcome: Equatable {
        case heard(String)
        /// Nothing was said.
        case empty
        case cancelled
        case failed(SpokenLabelFailure)
    }

    /// After the pause, how long the microphone's last buffers may still come.
    static var tailDelay: TimeInterval = 0.1
    /// How long the last words may take once the audio ends.
    static var transcribeTimeout: TimeInterval = 20
    /// Once the stream knows the audio ended, how long it may go without a word before the words that showed land:
    /// a connection that dropped without saying so.
    static var quietTimeout: TimeInterval = 6
    /// Once the audio ends, how long cloud may go without a word before this Mac's recognizer, when there is one, takes over.
    static var networkGrace: TimeInterval = 2.5
    /// How long a first shape waits if the background on-device model lookup is still running.
    static var localLookupTimeout: TimeInterval = 3
    /// Soniox hearing the speech end lands the label once it has been quiet this long: people pause to think in the
    /// middle of a label ("click here… then save"), and Soniox can hear the end of it there.
    static let endpointQuiet: TimeInterval = 1.0
    /// Audio goes to Soniox a second at most at a time.
    static let chunkBytes = SonioxConfig.sampleRate * 2
    /// Hard PCM cap: 30 seconds of 16 kHz mono Int16 (960,000 bytes).
    static let maxAudioBytes = SonioxConfig.maxAudioBytes

    /// The shape the label describes.
    let shapeID: UUID
    private(set) var phase = Phase.listening
    private(set) var autoStop = SpokenLabelAutoStop()
    /// Everything heard so far.
    private(set) var words = ""
    /// The microphone's latest level, 0…1.
    private(set) var level: Double = 0
    /// What the first labels say beside the capsule until words come.
    var guide: String?
    /// What started it, for the host's analytics: auto (a finished shape), left_option or dictation_hotkey.
    var trigger = "auto"
    let startedAt = Date()
    /// The words or the phase changed.
    var onChange: (() -> Void)?
    /// A piece of audio came: the level changed.
    var onLevel: (() -> Void)?
    /// Cloud failed with an actionable key/account error, even if local fallback continues the label.
    var onCloudFailure: ((SpokenLabelFailure) -> Void)?
    var onEnd: ((Outcome) -> Void)?

    private let services: SpokenLabelServices
    private var microphone: SpeechMicrophone?
    private var stream: SpeechStream?
    /// Generation of `services.cloud` this session belongs to while using cloud; nil for local or host sessions.
    private(set) var cloudGeneration: Int?
    /// Every piece of audio so far, in order (bounded by `maxAudioBytes`).
    private var recorded = Data()
    /// How much of `recorded` the stream has.
    private var sentBytes = 0
    /// The tail after the pause has come: no more audio, and the stream is told so.
    private var audioEnded = false
    private var waitingForLocal = false
    private var quietGeneration = 0
    /// This Mac's recognizer hears the label, not Soniox.
    private(set) var isLocal = false
    /// Soniox heard the speech end, and nothing has been said since.
    private var endpointHeard = false
    /// Seconds recorded, and how far into them the last piece loud enough to be speech ended.
    private var recordedSeconds: TimeInterval = 0
    private var speechEnd: TimeInterval = 0

    /// The host app's recognizer (`EmbeddedCapture.spokenLabelHost`), which records and transcribes in place of the
    /// microphone and Soniox above. Its levels still drive the bars and `autoStop`.
    private var host: SpokenLabelRecognizer?

    var usesCloud: Bool { host == nil && !isLocal && cloudGeneration != nil }

    init(shapeID: UUID, services: SpokenLabelServices, host: SpokenLabelRecognizer? = nil) {
        self.shapeID = shapeID
        self.services = services
        self.host = host
    }

    deinit {
        microphone?.stop()
        stream?.cancel()
        host?.cancel()
    }

    func start() {
        if let host { return startHost(host) }
        let microphone = services.makeMicrophone()
        do {
            try microphone.start { [weak self] audio, level, seconds in self?.heard(audio, level: level, seconds: seconds) }
        } catch {
            return end(.failed(.microphoneUnavailable))
        }
        self.microphone = microphone
        // Backstops for a microphone that stops sending audio.
        DispatchQueue.main.asyncAfter(deadline: .now() + SpokenLabelAutoStop.noSpeechTimeout + 1.5) { [weak self] in
            guard let self, self.phase == .listening, !self.autoStop.heardSpeech else { return }
            self.end(.empty)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SpokenLabelAutoStop.maxDuration + 1) { [weak self] in
            guard let self, self.phase == .listening else { return }
            self.finish()
        }
        connect()
    }

    /// Stops listening and waits for the words: after the pause, ✓, or the user moving on.
    func finish() {
        guard phase == .listening else { return }
        if let host {
            phase = .transcribing
            onChange?()
            host.finish()
            return
        }
        // Nothing said that Soniox would get: no label, and nothing sent.
        guard autoStop.heardSpeech || isLocal else { return end(.empty) }
        phase = .transcribing
        microphone?.stop()
        microphone = nil
        onChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tailDelay) { [weak self] in
            guard let self, self.phase == .transcribing else { return }
            self.audioEnded = true
            self.finishStream()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tailDelay + Self.networkGrace) { [weak self] in
            guard let self, self.phase == .transcribing, self.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            _ = self.transcribeLocally()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tailDelay + Self.transcribeTimeout) { [weak self] in
            guard let self, self.phase == .transcribing else { return }
            self.endWithWordsShown(otherwise: .failed(.notHeard))
        }
    }

    /// A label the host's recognizer hears: its levels end it on a pause (or give up after silence), its words land.
    private func startHost(_ recognizer: SpokenLabelRecognizer) {
        recognizer.onLevel = { [weak self] level, seconds in
            guard let self, self.phase == .listening else { return }
            self.level = level
            // The host reports seconds recorded so far; `autoStop` takes each piece's length.
            let piece = max(0, seconds - self.recordedSeconds)
            self.recordedSeconds = max(self.recordedSeconds, seconds)
            let decision = self.autoStop.ingest(level: level, seconds: piece)
            self.onLevel?()
            switch decision {
            case .keep: break
            case .finish: self.finish()
            case .giveUp: self.end(.empty)
            }
        }
        recognizer.onPartial = { [weak self] text in
            guard let self, self.phase != .ended, text != self.words else { return }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.autoStop.recognizedWords() }
            self.words = text
            self.onChange?()
        }
        recognizer.onFinal = { [weak self] result in
            guard let self, self.phase != .ended else { return }
            switch result {
            case .success(let text):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.words = text
                self.end(words.isEmpty ? .empty : .heard(words))
            case .failure(let failure):
                self.end(.failed(.host(failure)))
            }
        }
        recognizer.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + SpokenLabelAutoStop.maxDuration + 1) { [weak self] in
            guard let self, self.phase == .listening else { return }
            self.finish()
        }
    }

    /// The user moved on (clicked, typed, started the next shape): keeps what was heard, or ends if nothing was said.
    func moveOn() {
        guard phase == .listening else { return }
        if autoStop.heardSpeech { finish() } else { cancel() }
    }

    func cancel() { end(.cancelled) }

    /// Listening with a cloud stream: stops sending if the saved key changed or was removed.
    private func connect() {
        guard phase != .ended, !isLocal else { return }
        switch services.cloud.state {
        case .loading:
            let gen = services.cloud.generation
            cloudGeneration = gen
            services.cloud.prepare { [weak self] in
                guard let self, self.phase != .ended, !self.isLocal, self.services.cloud.generation == gen else { return }
                self.connect()
            }
        case .ready:
            let gen = services.cloud.generation
            let languages = services.languages()
            if let stream = services.cloud.makeStream(languages: languages, generation: gen) {
                cloudGeneration = gen
                attach(stream, config: SonioxConfig.payload(model: SonioxConfig.defaultModel, languages: languages))
                return
            }
            cloudGeneration = nil
            connectLocally(cloudFailure: SpokenLabelFailure(services.cloud.state))
        case .unconfigured:
            cloudGeneration = nil
            connectLocally(cloudFailure: nil)
        default:
            cloudGeneration = nil
            connectLocally(cloudFailure: SpokenLabelFailure(services.cloud.state))
        }
    }

    /// Routes to on-device recognition; if the first model lookup is still running, waits for it without dropping speech.
    private func connectLocally(cloudFailure: SpokenLabelFailure?) {
        guard phase != .ended, !isLocal else { return }
        if transcribeLocally() { return }
        guard let local = services.local else {
            let fallback = cloudFailure ?? .onDeviceUnavailable(.requiresMacOS26)
            return endWithWordsShown(otherwise: .failed(fallback))
        }
        switch local.availability {
        case .available:
            if !transcribeLocally() {
                let fallback = cloudFailure ?? .onDeviceUnavailable(.modelNotInstalled)
                endWithWordsShown(otherwise: .failed(fallback))
            }
        case .checking:
            guard !waitingForLocal else { return }
            waitingForLocal = true
            let resolve: () -> Void = { [weak self] in
                guard let self, self.waitingForLocal, self.phase != .ended, !self.isLocal else { return }
                self.waitingForLocal = false
                if self.transcribeLocally() { return }
                let reason = self.services.local?.availability ?? .modelNotInstalled
                let fallback = cloudFailure ?? .onDeviceUnavailable(reason == .checking ? .modelNotInstalled : reason)
                self.endWithWordsShown(otherwise: .failed(fallback))
            }
            local.prepare(resolve)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.localLookupTimeout, execute: resolve)
        case .modelNotInstalled, .requiresMacOS26:
            let fallback = cloudFailure ?? .onDeviceUnavailable(local.availability)
            endWithWordsShown(otherwise: .failed(fallback))
        }
    }

    /// The stream the label is heard through from now on, given everything recorded so far.
    private func attach(_ stream: SpeechStream, config: Data) {
        self.stream?.cancel()
        quietGeneration += 1
        stream.onEvent = { [weak self, weak stream] event in
            guard let self, let stream, stream === self.stream else { return }
            self.handle(event)
        }
        self.stream = stream
        stream.open(config: config)
        sentBytes = 0
        sendRecorded()
        if audioEnded { finishStream() }
    }

    /// This Mac's recognizer takes over and hears everything again, from the first word. False when there's none.
    private func transcribeLocally() -> Bool {
        guard !isLocal, phase != .ended, let stream = services.local?.makeStream() else { return false }
        isLocal = true
        cloudGeneration = nil
        waitingForLocal = false
        attach(stream, config: Data())
        return true
    }

    /// Asks the open stream for its last words, and waits for them only while it keeps answering.
    private func finishStream() {
        guard let stream else { return }
        if let gen = cloudGeneration, !isLocal, gen != services.cloud.generation { return cancel() }
        stream.finish()
        expectWords()
    }

    private func expectWords() {
        quietGeneration += 1
        let generation = quietGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietTimeout) { [weak self] in
            guard let self, self.phase == .transcribing, generation == self.quietGeneration else { return }
            self.endWithWordsShown(otherwise: .failed(.notHeard))
        }
    }

    /// The words that showed are better than none.
    private func endWithWordsShown(otherwise outcome: Outcome) {
        let words = self.words.trimmingCharacters(in: .whitespacesAndNewlines)
        end(words.isEmpty ? outcome : .heard(words))
    }

    /// Soniox gets the audio once this Mac has heard speech in it, all of it from the first piece; this Mac's
    /// recognizer gets it as it comes. Never sends past `maxAudioBytes` or after key removal/change.
    private func sendRecorded() {
        guard let stream, isLocal || autoStop.heardSpeech else { return }
        if let gen = cloudGeneration, !isLocal, gen != services.cloud.generation { return cancel() }
        let limit = min(recorded.count, Self.maxAudioBytes)
        while sentBytes < limit {
            let end = min(limit, sentBytes + Self.chunkBytes)
            stream.send(recorded.subdata(in: sentBytes..<end))
            sentBytes = end
        }
    }

    private func heard(_ audio: Data, level: Double, seconds: TimeInterval) {
        guard phase != .ended, !audioEnded else { return }
        let frameBytes = MemoryLayout<Int16>.size
        let remaining = Self.maxAudioBytes - recorded.count
        guard remaining >= frameBytes else {
            if phase == .listening { finish() }
            return
        }
        let allowedBytes = min(audio.count, (remaining / frameBytes) * frameBytes)
        guard allowedBytes > 0 else {
            if phase == .listening { finish() }
            return
        }
        let trimmed = allowedBytes < audio.count
        let chunk = trimmed ? audio.prefix(allowedBytes) : audio
        let chunkSeconds = trimmed && audio.count > 0 ? seconds * Double(allowedBytes) / Double(audio.count) : seconds
        recorded.append(chunk)
        recordedSeconds += chunkSeconds
        let reachedLimit = recorded.count >= Self.maxAudioBytes
        guard phase == .listening else { return sendRecorded() }
        self.level = level
        let decision = autoStop.ingest(level: level, seconds: chunkSeconds)
        onLevel?()
        if autoStop.quiet == 0 { speechEnd = recordedSeconds }
        sendRecorded()
        if reachedLimit { return finish() }
        // After Soniox heard the speech end, speaking again carries the label on, and enough quiet lands it.
        if endpointHeard, autoStop.quiet == 0 { endpointHeard = false }
        if endpointHeard, autoStop.quiet >= Self.endpointQuiet { return endWithWordsShown(otherwise: .empty) }
        switch decision {
        case .keep: break
        case .finish: finish()
        case .giveUp: end(.empty)
        }
    }

    private func handle(_ event: SpeechStreamEvent) {
        switch event {
        case .words(let text):
            let text = services.script(text)
            guard text != words else { return }
            words = text
            endpointHeard = false
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { autoStop.recognizedWords() }
            if audioEnded { expectWords() }
            onChange?()
        case .endpoint(_, let heard):
            // Every word so far is final, but an end heard before Soniox has heard all the speech (a stream catching up
            // on what was recorded before it opened) is a pause in it, not the label's end; within a piece of audio.
            guard heard >= speechEnd - 0.1 else { return }
            // Once the audio has ended that's the label; while listening, it is once the quiet has lasted long enough
            // not to be a pause to think.
            guard phase == .listening else { return endWithWordsShown(otherwise: .failed(.notHeard)) }
            endpointHeard = true
            if autoStop.quiet >= Self.endpointQuiet { endWithWordsShown(otherwise: .empty) }
        case .finished(let text):
            let text = services.script(text).trimmingCharacters(in: .whitespacesAndNewlines)
            let nothing: Outcome = autoStop.heardSpeech ? .failed(.notHeard) : .empty
            // This Mac's recognizer hearing nothing leaves what Soniox showed before it failed.
            if !text.isEmpty { end(.heard(text)) } else if isLocal { endWithWordsShown(otherwise: nothing) } else { end(nothing) }
        case .failed where isLocal:
            // This Mac's recognizer failed: what showed is the label.
            endWithWordsShown(otherwise: .failed(.notHeard))
        case .failed(let sonioxFailure):
            // Record provider failure FIRST before choosing local fallback or partial results.
            let failure = SpokenLabelFailure(sonioxFailure)
            let generation = cloudGeneration
            cloudGeneration = nil
            stream?.cancel()
            stream = nil
            if let generation {
                services.cloud.recordFailure(sonioxFailure, for: generation)
            }
            if transcribeLocally() {
                if failure.needsUserAction { onCloudFailure?(failure) }
                return
            }
            if services.local?.availability == .checking {
                if failure.needsUserAction { onCloudFailure?(failure) }
                connectLocally(cloudFailure: failure)
                return
            }
            endWithWordsShown(otherwise: .failed(failure))
        }
    }

    private func end(_ outcome: Outcome) {
        guard phase != .ended else { return }
        phase = .ended
        waitingForLocal = false
        cloudGeneration = nil
        if let host {
            self.host = nil
            host.onLevel = nil
            host.onPartial = nil
            host.onFinal = nil
            if outcome == .cancelled || outcome == .empty { host.cancel() }
        }
        microphone?.stop()
        microphone = nil
        stream?.cancel()
        stream = nil
        recorded = Data()
        onEnd?(outcome)
    }
}

// MARK: - Controller

/// A canvas spoken labels listen on. Points are its document's, y-up.
protocol SpokenLabelCanvas: NSView {
    /// Called with each annotation the user finishes drawing.
    var onShapeFinished: ((AnnotationItem) -> Void)? { get set }
    var spokenLabelAnnotations: [AnnotationItem] { get }
    /// Where labels may go: what is exported.
    var spokenLabelArea: CGRect { get }
    /// A document rectangle in the canvas's own coordinates.
    func spokenLabelViewRect(_ rect: CGRect) -> CGRect
    /// The style new text takes.
    var textStyle: TextStyle { get }
    var isEditingText: Bool { get }
    /// Adds a finished label as an undo step of its own.
    func addSpokenLabel(_ item: AnnotationItem)
    /// Bars over the canvas, in its coordinates, the tip keeps clear of.
    var spokenLabelChrome: [CGRect] { get }
}

extension SpokenLabelCanvas {
    var spokenLabelChrome: [CGRect] { [] }
}

/// Spoken labels on one canvas: listens after each finished shape, shows the capsule while it does, and lands what
/// was said beside the shape. One label listens at a time in the whole app; earlier ones may still be transcribing.
/// Main thread.
final class SpokenLabelController: NSObject {
    static var services = SpokenLabelServices.onDevice
    /// How long a note beside a shape stays.
    static let noteDuration: TimeInterval = 4
    /// How long the tip offering the microphone stays.
    static let tipDuration: TimeInterval = 10
    /// The guide shows beside the capsule on this many canvases, until a label lands.
    static let guideCanvases = 3
    /// Copy, export, pin and save wait this long for labels still transcribing.
    static var exportWait: TimeInterval = 3
    /// The label listening now, on any canvas: the microphone is for one at a time.
    private static weak var listening: SpokenLabelSession?

    private weak var canvas: SpokenLabelCanvas?
    let settings: AppSettings
    private let services: SpokenLabelServices
    private(set) var sessions: [SpokenLabelSession] = []
    private var notes: [(text: String, anchor: SpokenLabelPlacement.Anchor, until: Date)] = []
    /// The tip offering the microphone, beside the shape that brought it up (`stroke`: a pen mark's extent).
    private var tip: (shapeID: UUID, anchor: SpokenLabelPlacement.Anchor, stroke: CGRect?, until: Date)?
    /// This canvas guides its labels (`guideCanvases`).
    private var guides = false
    /// A pen stroke waiting to rest; a new stroke or any other input moves it on.
    private var restGeneration = 0
    private var resting = false
    private var monitor: Any?
    /// The last status note shown on this canvas, so we say why shapes can't listen once per state.
    private var saidStatusKey: String?
    private var observers: [NSObjectProtocol] = []
    private var overlayObservers: [NSObjectProtocol] = []
    private(set) var overlay: SpokenLabelOverlayView?
    private var pendingExports: [() -> Void] = []
    /// The canvas closed (`end()`): shapes no longer listen.
    private var closed = false
    private var exportGeneration = 0
    private var exportBypass = false
    /// The setting or the microphone changed: for a switch of the canvas's own, such as the capture overlay's.
    var onAvailabilityChange: ((SpokenLabelAvailability) -> Void)?
    /// Inside a host app (`EmbeddedCapture`): its recognizer, its switch and hint, and its analytics, in place of
    /// NeatShot's settings and speech service.
    var embedded: EmbeddedSpokenLabels? { didSet { availabilityChanged() } }
    private(set) lazy var toggleButton: SpokenLabelToggle = {
        let toggle = SpokenLabelToggle(target: self, action: #selector(toggle))
        toggle.show(availability, warning: statusWarning)
        return toggle
    }()

    init(canvas: SpokenLabelCanvas, settings: AppSettings = .shared, services: SpokenLabelServices = SpokenLabelController.services) {
        self.canvas = canvas
        self.settings = settings
        self.services = services
        super.init()
        // Whatever heard about shapes before still does.
        let earlier = canvas.onShapeFinished
        canvas.onShapeFinished = { [weak self] item in
            earlier?(item)
            self?.shapeFinished(item)
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.settingsChanged, .permissionsChanged, NSApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.availabilityChanged() })
        }
        observers.append(center.addObserver(forName: .spokenLabelServiceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.serviceChanged()
        })
        if !services.isQuiet, availability == .on || availability == .needsMicrophone {
            services.cloud.prepare()
            services.local?.look()
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        overlayObservers.forEach(NotificationCenter.default.removeObserver)
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    var availability: SpokenLabelAvailability {
        if let embedded { return embedded.microphoneDenied ? .microphoneDenied : embedded.speaksAfterEachShape ? .on : .off }
        return SpokenLabelAvailability(setting: settings.speaksAfterEachShape, microphone: services.microphoneStatus())
    }

    /// Labels still being transcribed.
    var isTranscribing: Bool { sessions.contains { $0.phase == .transcribing } }

    /// A shape was finished: it listens for its label, after the pen rests for a pen mark.
    func shapeFinished(_ item: AnnotationItem) {
        restGeneration += 1
        resting = false
        defer { removeMonitorIfIdle() }
        guard !closed, let canvas, SpokenLabelAutoStop.startsListening(after: item.tool), let anchor = item.spokenLabelAnchor, !canvas.isEditingText else { return }
        if embedded == nil && services.isQuiet { return }
        switch availability {
        case .on: break
        case .needsMicrophone: return offerMicrophone(for: item, beside: anchor)
        case .off, .microphoneDenied: return
        }
        guard listens else { return sayUnavailable(beside: anchor) }
        let delay = SpokenLabelAutoStop.listeningDelay(after: item.tool)
        guard delay > 0 else { return start(item.id) }
        let generation = restGeneration
        resting = true
        installMonitor()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.restGeneration == generation else { return }
            self.resting = false
            self.start(item.id)
        }
    }

    private func start(_ id: UUID, trigger: String = "auto") {
        // A label asked for by a key listens whether or not shapes do on their own.
        let allowed = trigger == "auto" ? availability == .on : availability != .microphoneDenied
        guard !closed, let canvas, allowed, listens, !canvas.isEditingText,
              canvas.spokenLabelAnnotations.contains(where: { $0.id == id }) else { return removeMonitorIfIdle() }
        // The label listening before keeps what it heard.
        Self.listening?.moveOn()
        let session = SpokenLabelSession(shapeID: id, services: services, host: embedded?.makeRecognizer())
        session.trigger = trigger
        if claimGuide() { session.guide = L("Speak to label it, or keep drawing to skip") }
        session.onChange = { [weak self] in self?.layout() }
        session.onLevel = { [weak self, weak session] in
            guard let self, let session else { return }
            self.overlay?.setLevel(session.level, for: session)
        }
        session.onCloudFailure = { [weak self, weak session] failure in
            guard let self, let session else { return }
            let key = self.statusKey(for: failure)
            guard self.saidStatusKey != key else { return }
            self.saidStatusKey = key
            if let anchor = self.canvas?.spokenLabelAnnotations.first(where: { $0.id == session.shapeID })?.spokenLabelAnchor {
                self.show(failure.message, beside: anchor)
                self.layout()
            }
        }
        session.onEnd = { [weak self, weak session] outcome in
            guard let self, let session else { return }
            self.ended(session, outcome)
        }
        sessions.append(session)
        notes.removeAll()
        tip = nil
        Self.listening = session
        installMonitor()
        layout()
        session.start()
    }

    /// Shapes listen unless no cloud engine can run now and this Mac has no recognizer available or being checked.
    private var listens: Bool {
        if embedded?.hasRecognizer == true { return true }
        if services.isQuiet { return false }
        switch services.cloud.state {
        case .ready, .loading: return true
        default:
            guard let local = services.local else { return false }
            return local.availability == .available || local.availability == .checking
        }
    }

    /// Why shapes can't listen (or why the configured key needs attention) right now; nil when healthy.
    private var currentFailure: SpokenLabelFailure? {
        guard embedded == nil, !services.isQuiet else { return nil }
        if let cloudFailure = SpokenLabelFailure(services.cloud.state) {
            // Transient cloud pauses aren't an error while on-device recognition is working.
            if !cloudFailure.needsUserAction, services.local?.isAvailable == true { return nil }
            return cloudFailure
        }
        if services.cloud.state == .unconfigured {
            let local = services.local?.availability ?? .requiresMacOS26
            if local == .requiresMacOS26 || local == .modelNotInstalled { return .onDeviceUnavailable(local) }
        }
        return nil
    }

    private var statusWarning: String? {
        guard availability == .on else { return nil }
        return currentFailure?.message
    }

    private func statusKey(for failure: SpokenLabelFailure) -> String {
        "\(services.cloud.generation):\(failure)"
    }

    /// A label for `shape` started by a key (left Option, the host's Dictation key) rather than by finishing it.
    /// Returns the session, or nil when it can't listen now.
    @discardableResult
    func startLabel(for shape: UUID, trigger: String) -> SpokenLabelSession? {
        restGeneration += 1
        resting = false
        start(shape, trigger: trigger)
        return sessions.last { $0.shapeID == shape && $0.phase == .listening }
    }

    /// The label listening now, on this canvas.
    var listeningSession: SpokenLabelSession? { sessions.last { $0.phase == .listening } }

    /// A shape finished while shapes can't listen: the first on this canvas says why, once per status.
    private func sayUnavailable(beside anchor: SpokenLabelPlacement.Anchor) {
        guard let failure = currentFailure else { return }
        let key = statusKey(for: failure)
        guard saidStatusKey != key else { return }
        saidStatusKey = key
        show(failure.message, beside: anchor)
        layout()
    }

    /// Whether this canvas guides its labels: on at most `guideCanvases` canvases, until a label lands.
    private func claimGuide() -> Bool {
        if let embedded {
            guard embedded.showsHint else { return false }
            if !guides { guides = true; embedded.onHintShown() }
            return true
        }
        guard !settings.spokenLabelSucceeded else { return false }
        if guides { return true }
        guard settings.spokenLabelGuideCanvases < Self.guideCanvases else { return false }
        settings.spokenLabelGuideCanvases += 1
        guides = true
        return true
    }

    private func ended(_ session: SpokenLabelSession, _ outcome: SpokenLabelSession.Outcome) {
        sessions.removeAll { $0 === session }
        let shape = canvas?.spokenLabelAnnotations.first { $0.id == session.shapeID }
        embedded?.ended(session, outcome, shape)
        switch outcome {
        case .heard(let words):
            // A shape removed meanwhile (undo, delete) takes its label with it.
            if let canvas, let shape {
                canvas.addSpokenLabel(SpokenLabels.label(words, for: shape, style: canvas.textStyle, area: canvas.spokenLabelArea,
                                                         avoiding: SpokenLabels.textRects(canvas.spokenLabelAnnotations),
                                                         placement: embedded?.placement))
                if embedded == nil { settings.spokenLabelSucceeded = true }
            }
        case .failed(let failure):
            if let anchor = shape?.spokenLabelAnchor { show(failure.message, beside: anchor) }
            if currentFailure == failure { saidStatusKey = statusKey(for: failure) }
        case .empty, .cancelled:
            break
        }
        removeMonitorIfIdle()
        layout()
        if !pendingExports.isEmpty, !isTranscribing { DispatchQueue.main.async { [weak self] in self?.runPendingExports() } }
    }

    private func show(_ text: String, beside anchor: SpokenLabelPlacement.Anchor) {
        notes = [(text, anchor, Date(timeIntervalSinceNow: Self.noteDuration))]
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.noteDuration) { [weak self] in self?.layout() }
    }

    /// Whether the microphone tip should describe Soniox (a key is configured) or on-device recognition.
    private var tipUsesCloud: Bool {
        switch services.cloud.state {
        case .unconfigured: return false
        default: return true
        }
    }

    /// The first shape drawn before macOS has asked about the microphone: once, a tip offers to turn labels on.
    /// If neither a Soniox key nor on-device recognition is available, explains what is needed instead of prompting for the mic.
    private func offerMicrophone(for shape: AnnotationItem, beside anchor: SpokenLabelPlacement.Anchor) {
        if !listens {
            sayUnavailable(beside: anchor)
            return
        }
        guard !settings.spokenLabelTipShown else { return }
        settings.spokenLabelTipShown = true
        var stroke: CGRect?
        if shape.tool == .brush, let first = shape.points.first {
            stroke = shape.points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                .insetBy(dx: -shape.size.lineWidth / 2, dy: -shape.size.lineWidth / 2)
        }
        tip = (shape.id, anchor, stroke, Date(timeIntervalSinceNow: Self.tipDuration))
        // Esc closes it.
        installMonitor()
        layout()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tipDuration) { [weak self] in self?.layout() }
    }

    // MARK: Input

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func removeMonitorIfIdle() {
        guard sessions.isEmpty, !resting, tip == nil, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// Esc goes to a label being spoken or to the microphone tip before the overlay (`handle`).
    var takesEscape: Bool { canvas?.isEditingText != true && (!sessions.isEmpty || tip != nil) }

    /// Esc drops the label in progress, or closes the tip; any other key or click moves on. Returns true when the
    /// event is used up.
    func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 53, event.window === canvas?.window {
            // While text is typed, Esc is the text's.
            guard canvas?.isEditingText != true else { return false }
            if let session = sessions.last {
                session.cancel()
                return true
            }
            guard tip != nil else { return false }
            dismissTip()
            return true
        }
        // The capsule's buttons and the tip take their own clicks.
        if event.type != .keyDown, let overlay, event.window === overlay.window, overlay.takesClick(at: event.locationInWindow) { return false }
        moveOn()
        return false
    }

    /// The user moved on (clicked, typed, started the next shape): a listening label keeps what it heard, or ends if
    /// nothing was said, and a pen stroke stops waiting to rest.
    private func moveOn() {
        restGeneration += 1
        resting = false
        sessions.filter { $0.phase == .listening }.forEach { $0.moveOn() }
        removeMonitorIfIdle()
    }

    // MARK: Export

    /// Finishes labels still listening and holds an export (Copy, Export, Pin, Save, Share) until the transcribing ones
    /// land, for at most `exportWait`. Returns true when `action` runs later: once, after any held before it, unless the
    /// canvas closes first.
    func deferUntilLabelsLand(_ action: @escaping () -> Void) -> Bool {
        guard !exportBypass else { return false }
        sessions.filter { $0.phase == .listening }.forEach { $0.finish() }
        guard isTranscribing else { return false }
        pendingExports.append(action)
        // A second export waits with the first, no longer.
        guard pendingExports.count == 1 else { return true }
        exportGeneration += 1
        let generation = exportGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.exportWait) { [weak self] in
            guard let self, generation == self.exportGeneration else { return }
            self.runPendingExports()
        }
        return true
    }

    private func runPendingExports() {
        let actions = pendingExports
        guard !actions.isEmpty else { return }
        pendingExports = []
        exportGeneration += 1
        exportBypass = true
        defer { exportBypass = false }
        actions.forEach { $0() }
    }

    /// The canvas is closing: every label is dropped.
    func end() {
        closed = true
        pendingExports = []
        exportGeneration += 1
        restGeneration += 1
        resting = false
        sessions.forEach { $0.cancel() }
        notes = []
        tip = nil
        removeMonitorIfIdle()
        layout()
    }

    // MARK: Switch

    private func availabilityChanged() {
        let availability = self.availability
        toggleButton.show(availability, warning: statusWarning)
        onAvailabilityChange?(availability)
        if !services.isQuiet, availability == .on || availability == .needsMicrophone {
            services.cloud.prepare()
            services.local?.look()
        }
        if availability != .on {
            restGeneration += 1
            resting = false
            if embedded == nil {
                // Switching labels off cancels both listening and transcribing streams so nothing more is sent (V09).
                sessions.forEach { $0.cancel() }
            } else if availability == .microphoneDenied {
                sessions.forEach { $0.cancel() }
            } else {
                sessions.filter { $0.phase == .listening && $0.trigger == "auto" }.forEach { $0.cancel() }
            }
            removeMonitorIfIdle()
        }
    }

    private func serviceChanged() {
        guard embedded == nil else { return }
        let generation = services.cloud.generation
        // Key saved, replaced or removed: cancel in-flight cloud streams from the old generation immediately.
        sessions.filter { $0.usesCloud && $0.cloudGeneration != generation }.forEach { $0.cancel() }
        if currentFailure == nil { saidStatusKey = nil }
        toggleButton.show(availability, warning: statusWarning)
        if tip != nil { layout() }
    }

    /// The toolbar's mic: turns labels off, or on, asking for the microphone when macOS hasn't yet.
    @objc func toggle() {
        if let embedded {
            embedded.toggle()
            availabilityChanged()
            return
        }
        switch availability {
        case .on:
            settings.speaksAfterEachShape = false
            Toast.show(L("Speak After Each Shape: Off"), detail: L("Shapes won't listen for a label."), symbol: "mic.slash.fill")
        case .off:
            settings.speaksAfterEachShape = true
            turnOn()
        case .needsMicrophone:
            turnOn()
        case .microphoneDenied:
            showMicrophoneOff()
        }
    }

    /// The setting is on: asks macOS for the microphone if it hasn't yet, and says so. Turned on from the tip, the
    /// shape it came up for listens once macOS allows it.
    func turnOn() {
        let offered = tip?.shapeID
        dismissTip()
        switch services.microphoneStatus() {
        case .authorized:
            announceOn()
        case .notDetermined:
            // macOS asks in a window under a capture overlay's: the overlay steps down until it's answered.
            let window = canvas?.window, level = window?.level ?? .normal
            if level > .floating { window?.level = .floating }
            services.requestMicrophone { [weak self] granted in
                if let window, window.level != level { window.level = level }
                // The prompt took the keyboard; it comes back to the canvas.
                if let window, window.isVisible, NSApp.keyWindow == nil { window.makeKey() }
                guard let self else { return }
                self.availabilityChanged()
                guard granted else { return self.showMicrophoneOff() }
                if let offered, self.canvas?.spokenLabelAnnotations.contains(where: { $0.id == offered }) == true {
                    self.start(offered)
                } else {
                    self.announceOn()
                }
            }
        default:
            showMicrophoneOff()
        }
    }

    private func announceOn() {
        Toast.show(L("Speak After Each Shape: On"), detail: L("Draw a shape, then speak to label it."), symbol: "mic.fill")
    }

    private func showMicrophoneOff() { Self.showMicrophoneOff(settings) }

    /// The setting was turned on away from a canvas (Settings): asks macOS for the microphone if it hasn't yet.
    static func askForMicrophone(_ settings: AppSettings) {
        switch services.microphoneStatus() {
        case .authorized: break
        case .notDetermined: services.requestMicrophone { granted in if !granted { showMicrophoneOff(settings) } }
        default: showMicrophoneOff(settings)
        }
    }

    private static func showMicrophoneOff(_ settings: AppSettings) {
        NoticeCenter.shared.show(Notice(
            style: .permission, title: L("Microphone access needed"),
            message: L("Speak After Each Shape turns what you say into labels. Turn on NeatShot's microphone in System Settings, or turn the feature off."),
            actions: [NoticeAction(title: L("Turn Off"), handler: { settings.speaksAfterEachShape = false }),
                      NoticeAction(title: L("Open System Settings"), isPrimary: true, handler: { Permissions.open(.microphone) })],
            key: "permission.spokenLabels"))
    }

    // MARK: Overlay

    /// Places the capsules, the words heard so far, the notes and the tip over the canvas.
    func layout() {
        let now = Date()
        notes.removeAll { $0.until <= now }
        if let until = tip?.until, until <= now {
            tip = nil
            removeMonitorIfIdle()
        }
        guard let canvas, !sessions.isEmpty || !notes.isEmpty || tip != nil else { return removeOverlay() }
        let overlay = self.overlay ?? makeOverlay(over: canvas)
        if let scroll = canvas.enclosingScrollView, overlay.superview === scroll.superview, overlay.frame != scroll.frame { overlay.frame = scroll.frame }
        // Document points to the overlay's, through the scroll view's zoom.
        let origin = overlay.convert(canvas.spokenLabelViewRect(.zero).origin, from: canvas)
        let unit = overlay.convert(canvas.spokenLabelViewRect(CGRect(x: 1, y: 1, width: 0, height: 0)).origin, from: canvas)
        let transform = CGAffineTransform(a: unit.x - origin.x, b: 0, c: 0, d: unit.y - origin.y, tx: origin.x, ty: origin.y)
        let area = canvas.spokenLabelArea, annotations = canvas.spokenLabelAnnotations
        let labels = SpokenLabels.textRects(annotations)
        let visible = area.applying(transform).intersection(overlay.bounds)
        let bounds = visible.isNull || visible.width < 40 || visible.height < 40 ? overlay.bounds : visible
        let placed = labels.map { $0.applying(transform) }
        var content = SpokenLabelOverlayView.Content(transform: transform)
        for session in sessions {
            guard let shape = annotations.first(where: { $0.id == session.shapeID }), let anchor = shape.spokenLabelAnchor?.applying(transform) else { continue }
            let words = session.words.trimmingCharacters(in: .whitespacesAndNewlines)
            var wordsRect: CGRect?
            if !words.isEmpty {
                let preview = SpokenLabels.label(words, for: shape, style: canvas.textStyle, area: area, avoiding: labels)
                content.previews.append(preview)
                wordsRect = CGRect(origin: preview.startPoint, size: preview.textSize).applying(transform)
            }
            let capsule = SpokenLabelControls.frame(anchor: anchor, words: wordsRect, within: bounds, avoiding: placed)
            content.capsules.append(.init(session: session, frame: capsule))
            if session.phase == .listening, words.isEmpty, let guide = session.guide {
                let size = SpokenLabelPillView.size(for: guide)
                content.pills.append(.init(text: guide, frame: SpokenLabelControls.guideFrame(size: size, capsule: capsule, anchor: anchor, within: bounds, avoiding: placed)))
            }
        }
        // Notes and the tip go anywhere over the canvas, not only over the image, as they aren't part of it.
        let chrome = canvas.spokenLabelChrome.map { overlay.convert($0, from: canvas) }
        let shapes = annotations.compactMap { $0.spokenLabelAnchor.map { SpokenLabelPlacement.extent(of: $0.applying(transform)) } }
        for note in notes {
            let size = SpokenLabelPillView.size(for: note.text), anchor = note.anchor.applying(transform)
            // Clear of the other shapes too, where there's room.
            let others = shapes.filter { $0 != SpokenLabelPlacement.extent(of: anchor) }
            content.pills.append(.init(text: note.text, frame: SpokenLabelControls.tipFrame(size: size, anchor: anchor, within: overlay.bounds,
                                                                                            avoiding: placed + chrome + others)))
        }
        if let tip {
            let detail = SpokenLabelTipView.detail(usesCloud: tipUsesCloud)
            let frame = SpokenLabelControls.tipFrame(size: SpokenLabelTipView.size(for: detail), anchor: tip.anchor.applying(transform),
                                                     stroke: tip.stroke?.applying(transform), within: overlay.bounds, avoiding: placed + chrome)
            content.tip = .init(frame: frame, detail: detail)
        }
        overlay.show(content)
    }

    private func makeOverlay(over canvas: NSView) -> SpokenLabelOverlayView {
        let overlay = SpokenLabelOverlayView()
        overlay.identifier = NSUserInterfaceItemIdentifier("spokenLabels.overlay")
        overlay.autoresizingMask = [.width, .height]
        overlay.onCancel = { [weak self] session in
            guard self?.sessions.contains(where: { $0 === session }) == true else { return }
            session.cancel()
        }
        overlay.onStop = { [weak self] session in
            guard self?.sessions.contains(where: { $0 === session }) == true else { return }
            session.finish()
        }
        overlay.onTurnOn = { [weak self] in self?.turnOn() }
        overlay.onDismissTip = { [weak self] in self?.dismissTip() }
        let center = NotificationCenter.default
        let relayout: (Notification) -> Void = { [weak self] _ in self?.layout() }
        // Above the scroll view, so the capsule keeps its size at any zoom.
        if let scroll = canvas.enclosingScrollView, let host = scroll.superview {
            overlay.frame = scroll.frame
            host.addSubview(overlay, positioned: .above, relativeTo: scroll)
            overlayObservers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main, using: relayout))
            overlayObservers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: scroll, queue: .main, using: relayout))
        } else {
            overlay.frame = canvas.bounds
            canvas.addSubview(overlay)
        }
        overlayObservers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: canvas, queue: .main, using: relayout))
        self.overlay = overlay
        return overlay
    }

    private func dismissTip() {
        tip = nil
        removeMonitorIfIdle()
        layout()
    }

    private func removeOverlay() {
        overlayObservers.forEach(NotificationCenter.default.removeObserver)
        overlayObservers = []
        overlay?.removeFromSuperview()
        overlay = nil
    }
}

extension ProjectCanvasView: SpokenLabelCanvas {
    var spokenLabelAnnotations: [AnnotationItem] { document.annotations }
    var spokenLabelArea: CGRect { document.contentRect }
    func spokenLabelViewRect(_ rect: CGRect) -> CGRect { viewRect(forDocument: rect) }
    func addSpokenLabel(_ item: AnnotationItem) { addAnnotation(item, actionName: L("Spoken Label")) }
}

/// The capture overlay: labels stay inside the selection, which is what's captured.
extension ScreenshotCanvasView: SpokenLabelCanvas {
    var spokenLabelAnnotations: [AnnotationItem] { annotations }
    var spokenLabelArea: CGRect { selectionRect }
    func spokenLabelViewRect(_ rect: CGRect) -> CGRect { rect }
    var textStyle: TextStyle { toolbar.textStyle }
    var isEditingText: Bool { textEditor != nil }
    func addSpokenLabel(_ item: AnnotationItem) { addAnnotation(item) }
    var spokenLabelChrome: [CGRect] { embedded?.chromeRects ?? (toolbar.isHidden ? [] : [toolbar.frame]) }
}
