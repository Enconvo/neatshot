import Cocoa
import AVFoundation

/// Spoken labels: the policies and geometry (with their expected numbers), the anchors of NeatShot's annotations,
/// Soniox's messages and `stt-rt-v6` config, the user's Soniox API key store (all states, Keychain error handling,
/// no secret leaks), on-device fallback & lookup handling (V03/V04), hard 30 s sample cap & live stream cancellation
/// (V09), Settings UI, and labels from shape to text with fakes for the microphone, Keychain and WebSocket.
/// Nothing reaches the microphone, real Keychain, or the network.
func runSpokenLabelChecks() throws {
    let previous = (SpokenLabelSession.tailDelay, SpokenLabelSession.transcribeTimeout, SpokenLabelSession.quietTimeout,
                    SpokenLabelSession.networkGrace, SpokenLabelSession.localLookupTimeout,
                    SpokenLabelController.exportWait, SpokenLabelController.services)
    SpokenLabelSession.tailDelay = 0.01
    defer {
        (SpokenLabelSession.tailDelay, SpokenLabelSession.transcribeTimeout, SpokenLabelSession.quietTimeout,
         SpokenLabelSession.networkGrace, SpokenLabelSession.localLookupTimeout,
         SpokenLabelController.exportWait, SpokenLabelController.services) = previous
        spokenLabelSuites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
    }
    spokenLabelPlacementChecks()
    spokenLabelAnchorChecks()
    spokenLabelControlsChecks()
    spokenLabelAutoStopChecks()
    spokenLabelFailureChecks()
    sonioxTranscriptChecks()
    sonioxConfigChecks()
    sonioxKeyStoreChecks()
    sonioxStreamChecks()
    spokenLabelSessionChecks()
    spokenLabelEndpointChecks()
    spokenLabelSpeechWaitChecks()
    spokenLabelTipTextChecks()
    spokenLabelLocalChecks()
    localSpeechStreamChecks()
    spokenLabelControllerChecks()
    spokenLabelSettingsRowChecks()
    try spokenLabelEditorChecks()
}

/// What editors opened by any check listen with (Tests/main.swift): the microphone allowed so the editor's mic shows
/// as a user's would, but `isQuiet: true` and `LocalOnlySpeechProvider()` so no shape listens and nothing touches
/// Keychain or the network.
let quietSpokenLabelServices = SpokenLabelServices(
    microphoneStatus: { .authorized }, requestMicrophone: { $0(false) },
    makeMicrophone: {
        let microphone = FakeMicrophone()
        microphone.fails = true
        return microphone
    },
    cloud: LocalOnlySpeechProvider(), languages: { ["en"] }, script: { $0 }, local: nil, isQuiet: true)

private typealias Placement = SpokenLabelPlacement
private typealias Controls = SpokenLabelControls
private typealias AutoStop = SpokenLabelAutoStop

private func near(_ a: CGPoint, _ b: CGPoint, _ accuracy: CGFloat = 0.001) -> Bool { abs(a.x - b.x) <= accuracy && abs(a.y - b.y) <= accuracy }
private func near(_ a: CGFloat, _ b: CGFloat, _ accuracy: CGFloat = 0.001) -> Bool { abs(a - b) <= accuracy }

private func spokenLabelWait(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    return condition()
}

private func spokenLabelSpin(_ seconds: TimeInterval) {
    let until = Date(timeIntervalSinceNow: seconds)
    while Date() < until { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
}

// MARK: - Placement (reference numbers)

private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
private let labelSize = CGSize(width: 100, height: 20)

/// The arrowhead the reference numbers are measured against: a triangle of side max(11, 4 × the line width).
private func referenceHead(_ lineWidth: CGFloat) -> Placement.Head {
    let side = max(11, lineWidth * 4)
    return .init(length: side * sqrt(3) / 2, halfWidth: side / 2)
}

private func arrow(_ start: CGPoint, _ end: CGPoint, lineWidth: CGFloat = 4) -> Placement.Anchor {
    .segment(start: start, end: end, lineWidth: lineWidth, head: referenceHead(lineWidth))
}

private func origin(_ anchor: Placement.Anchor, size: CGSize = labelSize, avoiding labels: [CGRect] = []) -> CGPoint {
    Placement.origin(for: size, anchor: anchor, within: bounds, avoiding: labels)
}

/// How far the nearest corner of a label at `origin` sits from the line through the shaft.
private func distanceFromShaft(_ origin: CGPoint, size: CGSize = labelSize, start: CGPoint, end: CGPoint) -> CGFloat {
    let rect = CGRect(origin: origin, size: size)
    let length = hypot(end.x - start.x, end.y - start.y)
    return [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
        .map { abs((end.x - start.x) * ($0.y - start.y) - (end.y - start.y) * ($0.x - start.x)) / length }.min()!
}

private func shaftMisses(_ origin: CGPoint, start: CGPoint, end: CGPoint) -> Bool {
    !Placement.covers(.segment(start: start, end: end, lineWidth: 4, head: nil), CGRect(origin: origin, size: labelSize))
}

private func spokenLabelPlacementChecks() {
    let level = origin(arrow(CGPoint(x: 500, y: 400), CGPoint(x: 600, y: 400)))
    check(near(level, CGPoint(x: 500, y: 410)) && shaftMisses(level, start: CGPoint(x: 500, y: 400), end: CGPoint(x: 600, y: 400)),
          "a level arrow's label sits over the middle of its shaft, clear of it")

    let wide = CGSize(width: 205, height: 30)
    let slanted = origin(arrow(CGPoint(x: 600, y: 500), CGPoint(x: 370, y: 378)), size: wide)
    check(near(slanted.x + wide.width, 485, 1) && near(slanted.y, 450.5, 1)
          && near(distanceFromShaft(slanted, size: wide, start: CGPoint(x: 600, y: 500), end: CGPoint(x: 370, y: 378)), Placement.gap + 2, 0.01),
          "a slanted arrow's label goes over the shaft, its nearest corner hugging the middle")
    let edge = origin(arrow(CGPoint(x: 300, y: 500), CGPoint(x: 70, y: 378)), size: wide)
    check(near(edge.x, 185, 1) && near(edge.y + wide.height, 427.5, 1)
          && near(distanceFromShaft(edge, size: wide, start: CGPoint(x: 300, y: 500), end: CGPoint(x: 70, y: 378)), Placement.gap + 2, 0.01),
          "with no room over a slanted arrow, its label goes under it")
    for (start, end) in [(CGPoint(x: 500, y: 400), CGPoint(x: 300, y: 550)), (CGPoint(x: 500, y: 400), CGPoint(x: 600, y: 250))] {
        let result = origin(arrow(start, end))
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        check(result.y > middle.y && shaftMisses(result, start: start, end: end) && near(distanceFromShaft(result, start: start, end: end), Placement.gap + 2, 0.01)
              && hypot(result.x - middle.x, result.y - middle.y) < 15, "an arrow pointing \(start) → \(end) has its label over the shaft by the middle")
    }
    check(near(origin(arrow(CGPoint(x: 500, y: 100), CGPoint(x: 500, y: 300))), CGPoint(x: 510, y: 190))
          && near(origin(arrow(CGPoint(x: 980, y: 100), CGPoint(x: 980, y: 300))), CGPoint(x: 870, y: 190)),
          "an upright arrow's label goes right of it, then left at the edge")
    check(near(origin(arrow(CGPoint(x: 400, y: 790), CGPoint(x: 600, y: 790))), CGPoint(x: 450, y: 760)), "a level arrow at the top has its label under it")
    let first = CGRect(x: 500, y: 410, width: 100, height: 20)
    let second = origin(arrow(CGPoint(x: 500, y: 400), CGPoint(x: 600, y: 400)), avoiding: [first])
    let third = origin(arrow(CGPoint(x: 500, y: 400), CGPoint(x: 600, y: 400)), avoiding: [first, CGRect(origin: second, size: labelSize)])
    check(near(second, CGPoint(x: 500, y: 370)) && near(third, CGPoint(x: 500, y: 432)), "a second label takes the other side of the shaft, a third stacks over the first")
    check(near(origin(.box(CGRect(x: 100, y: 300, width: 200, height: 100), lineWidth: 4), avoiding: [CGRect(x: 100, y: 270, width: 100, height: 20)]), CGPoint(x: 100, y: 248)),
          "a box's label stacks under an earlier one")
    let short = origin(arrow(CGPoint(x: 5, y: 400), CGPoint(x: 60, y: 400)))
    check(near(short, CGPoint(x: 4, y: 410)) && shaftMisses(short, start: CGPoint(x: 5, y: 400), end: CGPoint(x: 60, y: 400)),
          "a short arrow by the left edge has its label pulled inside, still over the shaft")
    check(near(origin(arrow(CGPoint(x: 500, y: 400), CGPoint(x: 540, y: 400), lineWidth: 10)).y, 400 + 40 / 2 + 2),
          "a label running over a thick arrow's head clears the head")
    check(near(origin(arrow(CGPoint(x: 500, y: 400), CGPoint(x: 500, y: 400))), CGPoint(x: 450, y: 410)), "an arrow of no length still places a label")
    check(near(origin(.strokeEnd(point: CGPoint(x: 500, y: 400), previous: CGPoint(x: 495, y: 400), lineWidth: 4)), CGPoint(x: 510, y: 390)),
          "a pen stroke's label continues past its end")
    check(near(origin(.box(CGRect(x: 100, y: 300, width: 200, height: 100), lineWidth: 4)), CGPoint(x: 100, y: 270))
          && near(origin(.box(CGRect(x: 100, y: 10, width: 200, height: 100), lineWidth: 4)), CGPoint(x: 100, y: 120))
          && near(origin(.box(CGRect(x: 950, y: 300, width: 40, height: 40), lineWidth: 4)), CGPoint(x: 896, y: 270)),
          "a box's label goes below it, above it near the bottom, and back inside near the right")
    check(near(origin(.counter(center: CGPoint(x: 500, y: 400), radius: 15)), CGPoint(x: 523, y: 390))
          && near(origin(.counter(center: CGPoint(x: 950, y: 400), radius: 15)), CGPoint(x: 827, y: 390)),
          "a step's label goes right of it, then left at the edge")
    check(near(origin(.box(CGRect(x: 400, y: 400, width: 50, height: 50), lineWidth: 4), size: CGSize(width: 2000, height: 20)).x, 4),
          "a label wider than the canvas starts at its left edge")
    let area = bounds.insetBy(dx: Placement.edgeInset, dy: Placement.edgeInset)
    var inside = true
    for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 0), CGPoint(x: 0, y: 800), CGPoint(x: 1000, y: 800)] {
        let anchors: [Placement.Anchor] = [
            arrow(corner, CGPoint(x: 500, y: 400), lineWidth: 6), .segment(start: corner, end: CGPoint(x: 500, y: 400), lineWidth: 6, head: nil),
            .curve(start: corner, middle: CGPoint(x: (corner.x + 500) / 2 + 40, y: (corner.y + 400) / 2 - 40), end: CGPoint(x: 500, y: 400), lineWidth: 6, head: referenceHead(6)),
            .strokeEnd(point: corner, previous: CGPoint(x: 500, y: 400), lineWidth: 6),
            .box(CGRect(origin: corner, size: .zero).insetBy(dx: -30, dy: -30), lineWidth: 6), .counter(center: corner, radius: 15)
        ]
        for anchor in anchors where !area.contains(CGRect(origin: origin(anchor), size: labelSize)) { inside = false }
    }
    check(inside, "every label stays inside the canvas, whatever it describes and wherever")

    let start = CGPoint(x: 300, y: 400), end = CGPoint(x: 700, y: 400), middle = CGPoint(x: 500, y: 340)
    let curve = Placement.Anchor.curve(start: start, middle: middle, end: end, lineWidth: 4, head: referenceHead(4))
    let curved = CGRect(origin: origin(curve), size: labelSize)
    check(curved.maxY < middle.y && near(curved.midX, middle.x, 1) && !Placement.covers(curve, curved),
          "a curved arrow's label sits outside its bend, by the middle, clear of the curve")
    let bowedUp = Placement.Anchor.curve(start: start, middle: CGPoint(x: 500, y: 460), end: end, lineWidth: 4, head: referenceHead(4))
    let over = CGRect(origin: origin(bowedUp), size: labelSize)
    check(over.minY > 460 && !Placement.covers(bowedUp, over), "a curve bending up has its label over the bend")

    let zoom = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 10, ty: 20)
    check(Placement.Anchor.counter(center: CGPoint(x: 5, y: 5), radius: 15).applying(zoom) == .counter(center: CGPoint(x: 20, y: 30), radius: 30)
          && Placement.Anchor.box(CGRect(x: 0, y: 0, width: 10, height: 10), lineWidth: 4).applying(zoom) == .box(CGRect(x: 10, y: 20, width: 20, height: 20), lineWidth: 8),
          "an anchor moves and scales with the zoom")
}

// MARK: - NeatShot's annotations

private func spokenLabelAnchorChecks() {
    let red = Theme.annotationRed
    let tapered = AnnotationItem(tool: .arrow, color: red, size: .medium, startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 300, y: 100))
    check(tapered.spokenLabelAnchor == .segment(start: tapered.startPoint, end: tapered.endPoint, lineWidth: 4, head: .init(length: 20, halfWidth: 9.5)),
          "a tapered arrow's label clears its head as the renderer draws it")
    let stubby = AnnotationItem(tool: .arrow, color: red, size: .large, startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 120, y: 100))
    check(stubby.spokenLabelAnchor == .segment(start: stubby.startPoint, end: stubby.endPoint, lineWidth: 8, head: .init(length: 9, halfWidth: 13.5)),
          "a short tapered arrow's head is at most 45% of it")
    let head = AnnotationRenderer.arrowHead(for: .small)
    let double = AnnotationItem(tool: .arrow, color: red, size: .small, startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 300, y: 100), arrowStyle: .double)
    check(double.spokenLabelAnchor == .segment(start: double.startPoint, end: double.endPoint, lineWidth: 2, head: .init(length: head.length, halfWidth: head.halfWidth, atBothEnds: true)),
          "a double arrow has a head at each end")
    let line = AnnotationItem(tool: .line, color: red, size: .medium, startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 300, y: 100))
    check(line.spokenLabelAnchor == .segment(start: line.startPoint, end: line.endPoint, lineWidth: 4, head: nil), "a line has no head")
    var curved = AnnotationItem(tool: .arrow, color: red, size: .medium, startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 300, y: 100), arrowStyle: .curved)
    curved.curve = 0.4
    if case let .curve(start, middle, end, _, _)? = curved.spokenLabelAnchor {
        check(start == curved.startPoint && end == curved.endPoint && near(middle, curved.curveMidpoint), "a curved arrow's label goes by the middle of its bend")
    } else {
        check(false, "a curved arrow's label goes by the middle of its bend")
    }
    let box = AnnotationItem(tool: .ellipse, color: red, size: .large, startPoint: NSPoint(x: 300, y: 200), endPoint: NSPoint(x: 100, y: 100))
    check(box.spokenLabelAnchor == .box(CGRect(x: 100, y: 100, width: 200, height: 100), lineWidth: 8), "an ellipse's label goes by its box, however it was dragged")
    let pen = AnnotationItem(tool: .brush, color: red, size: .small, points: [NSPoint(x: 0, y: 0), NSPoint(x: 50, y: 0), NSPoint(x: 95, y: 0), NSPoint(x: 100, y: 0)])
    check(pen.spokenLabelAnchor == .strokeEnd(point: NSPoint(x: 100, y: 0), previous: NSPoint(x: 50, y: 0), lineWidth: 2),
          "a pen stroke's label continues the way the pen was going at the end")
    let step = AnnotationItem(tool: .step, color: red, size: .medium, startPoint: NSPoint(x: 40, y: 40), stepNumber: 1)
    check(step.spokenLabelAnchor == .counter(center: NSPoint(x: 40, y: 40), radius: 17), "a step's label clears its badge as the renderer draws it")
    let text = AnnotationItem(tool: .text, color: red, size: .medium, text: "Hi")
    let highlighter = AnnotationItem(tool: .highlighter, color: red, size: .medium, points: [.zero, NSPoint(x: 50, y: 0)])
    check(text.spokenLabelAnchor == nil && highlighter.spokenLabelAnchor == nil, "text and highlighter strokes have nothing a label describes")

    let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let label = SpokenLabels.label("Bug is here", for: tapered, style: .block, area: area, avoiding: [])
    check(label.tool == .text && label.text == "Bug is here" && label.size == .medium && label.textStyle == .block && label.textWidth == nil
          && label.color.alphaComponent == 1 && label.startPoint == Placement.origin(for: label.textSize, anchor: tapered.spokenLabelAnchor!, within: area),
          "a label is ordinary text in the shape's color and size and the canvas's style, beside the shape")
    var faint = box
    faint.color = red.withAlphaComponent(0.5)
    check(SpokenLabels.label("Here", for: faint, style: .plain, area: area, avoiding: []).color.alphaComponent == 1, "a label of a see-through shape is opaque")
    let long = SpokenLabels.label("This button should move to the right side of the toolbar so it lines up with the search field", for: tapered, style: .white,
                                  area: area, avoiding: [])
    check(long.textWidth == Placement.maxWidth + 12 && long.textSize.height > 40, "a long label wraps at 320 points")
    let earlier = SpokenLabels.textRects([label, tapered])
    check(earlier == [CGRect(origin: label.startPoint, size: label.textSize)], "only text counts as a label to stay clear of")
    let next = SpokenLabels.label("Again", for: tapered, style: .block, area: area, avoiding: earlier)
    check(!CGRect(origin: next.startPoint, size: next.textSize).intersects(earlier[0]), "a second label of a shape stays off the first")
}

// MARK: - Capsule (reference numbers)

private func spokenLabelControlsChecks() {
    let capsule = CGRect(origin: CGPoint(x: 100, y: 200), size: Controls.size)
    check(Controls.hit(CGPoint(x: capsule.minX + 14, y: capsule.midY), capsule: capsule) == .cancel
          && Controls.hit(CGPoint(x: capsule.maxX - 14, y: capsule.midY), capsule: capsule) == .stop
          && Controls.hit(CGPoint(x: capsule.midX, y: capsule.midY), capsule: capsule) == .capsule
          && Controls.hit(CGPoint(x: capsule.maxX + 10, y: capsule.midY), capsule: capsule) == nil
          && Controls.hit(CGPoint(x: capsule.midX, y: capsule.minY - 10), capsule: capsule) == nil, "the capsule's ✕ and ✓ sit at each end")
    let levelRect = Controls.levelRect(in: CGRect(origin: .zero, size: Controls.size))
    check(!levelRect.intersects(Controls.cancelRect(in: CGRect(origin: .zero, size: Controls.size)))
          && !levelRect.intersects(Controls.stopRect(in: CGRect(origin: .zero, size: Controls.size))) && levelRect.width >= 30,
          "the capsule's buttons don't overlap its level")
    let pill = Controls.finishingFrame(around: capsule)
    let bars = Controls.barXs(in: capsule)
    check(pill.midX == capsule.midX && pill.minY == capsule.minY && pill.height == capsule.height && bars.count == Controls.barCount
          && near(bars[0], pill.minX + Controls.finishingPadding, 1e-9) && near(bars[bars.count - 1] + Controls.barWidth, pill.maxX - Controls.finishingPadding, 1e-9)
          && !pill.contains(CGPoint(x: Controls.cancelRect(in: capsule).midX, y: capsule.midY))
          && !pill.contains(CGPoint(x: Controls.stopRect(in: capsule).midX, y: capsule.midY)),
          "the finishing pill draws in around the same bars, without the buttons")
    let period = Controls.finishingPeriod
    func glows(_ time: CFTimeInterval) -> [CGFloat] { (0..<Controls.barCount).map { Controls.finishingBar(index: $0, time: time, reduceMotion: false).glow } }
    func brightest(_ time: CFTimeInterval) -> Int { let row = glows(time); return row.firstIndex(of: row.max()!)! }
    var heightsInRange = true
    for step in 0..<24 {
        for index in 0..<Controls.barCount {
            let bar = Controls.finishingBar(index: index, time: Double(step) * period / 24, reduceMotion: false)
            if bar.height < Controls.finishingRestHeight || bar.height > Controls.finishingPeakHeight + 1e-9 { heightsInRange = false }
        }
    }
    check(glows(100 * period).max()! < 0.05 && glows(100 * period - 0.001).max()! < 0.05 && brightest(100 * period + period * 0.375) == 1
          && brightest(100 * period + period * 0.5) == 2 && brightest(100 * period + period * 0.625) == 3 && heightsInRange
          && Controls.finishingPeakHeight <= Controls.size.height - 8, "the finishing light runs left to right through the bars without a seam")
    check((0..<Controls.barCount).allSatisfy { index in
        let early = Controls.finishingBar(index: index, time: 3.1, reduceMotion: true), late = Controls.finishingBar(index: index, time: 7.9, reduceMotion: true)
        return early == late && early.height == Controls.finishingStillHeights[index]
    }, "under Reduce Motion the finishing bars hold still")
    let room = Controls.levelRect(in: capsule).height
    check(Controls.barHeight(index: 2, level: 0, in: capsule) == 3 && Controls.barHeight(index: 2, level: 1, in: capsule) == room
          && Controls.barHeight(index: 0, level: 1, in: capsule) < room && Controls.displayLevel(0.15) == 0 && Controls.displayLevel(0.9) == 1,
          "the level bars rest low in a quiet room and the middle one fills when loud")

    let box = Placement.Anchor.box(CGRect(x: 100, y: 300, width: 200, height: 100), lineWidth: 4)
    let before = Controls.frame(anchor: box, words: nil, within: bounds)
    check(before.origin == Placement.origin(for: Controls.size, anchor: box, within: bounds) && before.size == Controls.size,
          "before words come the capsule sits where the label will go")
    let words = CGRect(x: 100, y: 268, width: 150, height: 22)
    let below = Controls.frame(anchor: box, words: words, within: bounds)
    check(below.minX == 100 && below.maxY == words.minY - Controls.textGap, "the capsule docks below the words")
    let low = Placement.Anchor.box(CGRect(x: 100, y: 2, width: 300, height: 200), lineWidth: 4)
    let lowWords = CGRect(x: 100, y: 212, width: 150, height: 22)
    let above = Controls.frame(anchor: low, words: lowWords, within: bounds)
    check(above.minY == lowWords.maxY + Controls.textGap && !above.intersects(lowWords), "the capsule goes above the words when below would cover the box")
    let bottomWords = CGRect(x: 400, y: 10, width: 150, height: 22)
    check(Controls.frame(anchor: .counter(center: CGPoint(x: 900, y: 700), radius: 15), words: bottomWords, within: bounds).minY == bottomWords.maxY + Controls.textGap,
          "at the bottom edge the capsule goes above the words")
    let earlier = CGRect(x: 100, y: 230, width: 100, height: 20)
    let aside = Controls.frame(anchor: box, words: words, within: bounds, avoiding: [earlier])
    check(Controls.frame(anchor: box, words: nil, within: bounds, avoiding: [earlier]).origin == Placement.origin(for: Controls.size, anchor: box, within: bounds, avoiding: [earlier])
          && aside.minX == words.maxX + Controls.textGap && !aside.intersects(earlier), "the capsule stays off earlier labels")
    let down = Placement.Anchor.segment(start: CGPoint(x: 300, y: 500), end: CGPoint(x: 300, y: 100), lineWidth: 4, head: nil)
    let tailWords = CGRect(x: 240, y: 510, width: 120, height: 22)
    let offArrow = Controls.frame(anchor: down, words: tailWords, within: bounds)
    check(offArrow.minY == tailWords.maxY + Controls.textGap && !offArrow.intersects(tailWords), "the capsule stays off the arrow")

    let guide = CGSize(width: 250, height: 30)
    let byArrow = CGRect(origin: CGPoint(x: 494, y: 364), size: Controls.size)
    let nearRight = CGRect(origin: CGPoint(x: 800, y: 364), size: Controls.size)
    check(Controls.guideFrame(size: guide, capsule: byArrow, anchor: arrow(CGPoint(x: 500, y: 400), CGPoint(x: 300, y: 550)), within: bounds).origin
            == CGPoint(x: byArrow.maxX + Controls.textGap, y: 364)
          && Controls.guideFrame(size: guide, capsule: nearRight, anchor: .counter(center: .zero, radius: 15), within: bounds).origin
            == CGPoint(x: 800 - Controls.textGap - 250, y: 364), "the guide sits right of the capsule, then left")
    let area = bounds.insetBy(dx: Placement.edgeInset, dy: Placement.edgeInset)
    check([CGPoint(x: 4, y: 4), CGPoint(x: 892, y: 766), CGPoint(x: 450, y: 4)].allSatisfy { corner in
        let capsule = CGRect(origin: corner, size: Controls.size)
        let frame = Controls.guideFrame(size: CGSize(width: 400, height: 30), capsule: capsule, anchor: .counter(center: .zero, radius: 15), within: bounds)
        return area.contains(frame) && !frame.intersects(capsule)
    }, "the guide stays inside the canvas and off the capsule")

    do {
        let tipSize = CGSize(width: 280, height: 110), screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let tipArea = screen.insetBy(dx: Placement.edgeInset, dy: Placement.edgeInset)
        let lowBox = Placement.Anchor.box(CGRect(x: 100, y: 20, width: 300, height: 80), lineWidth: 4)
        let lowTip = Controls.tipFrame(size: tipSize, anchor: lowBox, within: screen)
        check(tipArea.contains(lowTip) && !Placement.covers(lowBox, lowTip) && lowTip.minY > 100, "for a rectangle at the bottom, above it")
        let tall = Placement.Anchor.box(CGRect(x: 20, y: 20, width: 440, height: 560), lineWidth: 4)
        let tallTip = Controls.tipFrame(size: tipSize, anchor: tall, within: screen)
        check(tipArea.contains(tallTip) && !Placement.covers(tall, tallTip) && tallTip.minX >= 460, "for one with no room above or below, beside it")
        let edgeArrow = arrow(CGPoint(x: 700, y: 40), CGPoint(x: 790, y: 10))
        let edgeTip = Controls.tipFrame(size: tipSize, anchor: edgeArrow, within: screen)
        check(tipArea.contains(edgeTip) && !Placement.covers(edgeArrow, edgeTip.insetBy(dx: -4, dy: -4)), "for an arrow in a corner, clear of the arrow")
        let loop = Placement.Anchor.strokeEnd(point: CGPoint(x: 120, y: 300), previous: CGPoint(x: 140, y: 300), lineWidth: 4)
        let looped = CGRect(x: 100, y: 200, width: 400, height: 200)
        let loopTip = Controls.tipFrame(size: tipSize, anchor: loop, stroke: looped, within: screen)
        check(tipArea.contains(loopTip) && !loopTip.intersects(looped), "for a pen mark, clear of the whole stroke, not only its end")
        let toolbar = CGRect(x: 80, y: 120, width: 500, height: 40)
        let barTip = Controls.tipFrame(size: tipSize, anchor: .box(CGRect(x: 100, y: 170, width: 300, height: 200), lineWidth: 4), within: screen, avoiding: [toolbar])
        check(!barTip.intersects(toolbar) && barTip.minY > 370, "and clear of the capture toolbar")
    }
}

// MARK: - When to stop (reference numbers)

private func spokenLabelAutoStopChecks() {
    check([AnnotationTool.arrow, .line, .rectangle, .ellipse, .step, .brush].allSatisfy(AutoStop.startsListening(after:))
          && ![AnnotationTool.highlighter, .text, .mosaic, .blur, .spotlight, .image].contains(where: AutoStop.startsListening(after:)),
          "shapes, steps and pen strokes listen for a label; highlighters, text and redactions don't")
    check(AutoStop.listeningDelay(after: .brush) == AutoStop.penRest && AutoStop.penRest > 0
          && [AnnotationTool.arrow, .line, .rectangle, .ellipse, .step].allSatisfy { AutoStop.listeningDelay(after: $0) == 0 },
          "a pen stroke listens once the pen rests; shapes at once")

    var quiet = AutoStop()
    let waiting = (0..<19).allSatisfy { _ in quiet.ingest(level: 0.05, seconds: 0.25) == .keep }
    check(waiting && quiet.ingest(level: 0.05, seconds: 0.25) == .giveUp && !quiet.heardSpeech, "it gives up after five seconds of nothing")
    var spoken = AutoStop()
    let talking = (0..<4).allSatisfy { _ in spoken.ingest(level: 0.8, seconds: 0.25) == .keep }
    let pausing = (0..<4).allSatisfy { _ in spoken.ingest(level: 0.05, seconds: 0.25) == .keep }
    check(talking && spoken.heardSpeech && pausing && spoken.ingest(level: 0.05, seconds: 0.25) == .finish, "it finishes after speech and a pause of 1.2 s")
    var restarted = AutoStop()
    _ = restarted.ingest(level: 0.8, seconds: 0.25)
    _ = restarted.ingest(level: 0.8, seconds: 0.25)
    let firstPause = (0..<4).allSatisfy { _ in restarted.ingest(level: 0.05, seconds: 0.25) == .keep }
    restarted.recognizedWords()
    let secondPause = (0..<4).allSatisfy { _ in restarted.ingest(level: 0.05, seconds: 0.25) == .keep }
    check(firstPause && secondPause && restarted.ingest(level: 0.05, seconds: 0.25) == .finish, "recognized words start the pause over")
    var soft = AutoStop()
    soft.recognizedWords()
    let softPause = (0..<4).allSatisfy { _ in soft.ingest(level: 0.05, seconds: 0.25) == .keep }
    check(soft.heardSpeech && softPause && soft.ingest(level: 0.05, seconds: 0.25) == .finish, "quiet speech the recognizer heard still finishes")
    var blip = AutoStop()
    let blipKept = blip.ingest(level: 0.8, seconds: 0.125) == .keep && !blip.heardSpeech
    let afterBlip = (0..<19).allSatisfy { _ in blip.ingest(level: 0.05, seconds: 0.25) == .keep }
    check(blipKept && afterBlip && blip.ingest(level: 0.05, seconds: 0.25) == .giveUp, "a brief blip isn't speech")
    var long = AutoStop()
    let speaking = (0..<119).allSatisfy { _ in long.ingest(level: 0.8, seconds: 0.25) == .keep }
    check(speaking && long.ingest(level: 0.8, seconds: 0.25) == .finish, "long speech stops at thirty seconds")
    var noisy = AutoStop()
    for _ in 0..<80 { _ = noisy.ingest(level: 0.29, seconds: 0.05) }
    let floorRose = noisy.noiseFloor > 0.2 && !noisy.heardSpeech
    _ = noisy.ingest(level: 0.36, seconds: 0.25)
    let stillQuiet = !noisy.heardSpeech
    _ = noisy.ingest(level: 0.8, seconds: 0.25)
    check(floorRose && stillQuiet && noisy.heardSpeech, "a noisy room raises the bar for speech")
}

// MARK: - Failures

private func spokenLabelFailureChecks() {
    check(SpokenLabelFailure(SonioxFailure.connection) == .offline
          && SpokenLabelFailure(SonioxFailure.invalidKey) == .invalidAPIKey
          && SpokenLabelFailure(SonioxFailure.permissionDenied) == .permissionDenied
          && SpokenLabelFailure(SonioxFailure.billing) == .accountBilling
          && SpokenLabelFailure(SonioxFailure.rateLimited) == .rateLimited
          && SpokenLabelFailure(SonioxFailure.serverError(500)) == .unavailable
          && SpokenLabelFailure(SonioxFailure.serverError(503)) == .unavailable
          && SpokenLabelFailure(SonioxFailure.timeout) == .notHeard
          && SpokenLabelFailure(SonioxFailure.maxDuration) == .notHeard
          && SpokenLabelFailure(SonioxFailure.refused(400)) == .notHeard
          && SpokenLabelFailure(SonioxFailure.refused(nil)) == .notHeard,
          "Soniox's typed failures map to clear user-facing SpokenLabelFailure cases")
    let future = Date(timeIntervalSinceNow: 60)
    check(SpokenLabelFailure(CloudSpeechState.unconfigured) == nil
          && SpokenLabelFailure(CloudSpeechState.loading) == nil
          && SpokenLabelFailure(CloudSpeechState.ready) == nil
          && SpokenLabelFailure(CloudSpeechState.invalidKey) == .invalidAPIKey
          && SpokenLabelFailure(CloudSpeechState.permissionDenied) == .permissionDenied
          && SpokenLabelFailure(CloudSpeechState.billingExhausted) == .accountBilling
          && SpokenLabelFailure(CloudSpeechState.rateLimited(until: future)) == .rateLimited
          && SpokenLabelFailure(CloudSpeechState.serverUnavailable(until: future)) == .unavailable
          && SpokenLabelFailure(CloudSpeechState.offline(until: future)) == .offline
          && SpokenLabelFailure(CloudSpeechState.keyStoreError) == .keychainUnavailable,
          "every CloudSpeechState maps to the right failure or nil when healthy")
    let allFailures: [SpokenLabelFailure] = [
        .microphoneUnavailable, .notHeard, .offline, .invalidAPIKey, .permissionDenied, .accountBilling,
        .rateLimited, .unavailable, .keychainUnavailable,
        .onDeviceUnavailable(.requiresMacOS26), .onDeviceUnavailable(.modelNotInstalled),
        .host(.microphoneDenied), .host(.notSignedIn), .host(.insufficientPoints), .host(.transcriptionFailed)
    ]
    check(allFailures.allSatisfy { !$0.message.isEmpty && !$0.reportName.isEmpty && !$0.reportName.contains("(") },
          "every failure has a non-empty message and a fixed-vocabulary reportName without associated values (V06)")
    check(SpokenLabelFailure.invalidAPIKey.message.contains("Settings")
          && SpokenLabelFailure.permissionDenied.message.contains("Settings")
          && SpokenLabelFailure.accountBilling.message.contains("Soniox")
          && SpokenLabelFailure.onDeviceUnavailable(.requiresMacOS26).message.contains("macOS 26")
          && SpokenLabelFailure.onDeviceUnavailable(.modelNotInstalled).message.contains("Settings"),
          "key, permission, billing, and on-device unavailability messages point to what helps")
    check(SpokenLabelAvailability(setting: true, microphone: .authorized) == .on && SpokenLabelAvailability(setting: false, microphone: .authorized) == .off
          && SpokenLabelAvailability(setting: true, microphone: .notDetermined) == .needsMicrophone
          && SpokenLabelAvailability(setting: true, microphone: .denied) == .microphoneDenied && SpokenLabelAvailability(setting: true, microphone: .restricted) == .microphoneDenied
          && SpokenLabelAvailability(setting: false, microphone: .denied) == .off, "shapes listen only with the setting on and the microphone allowed")
}

// MARK: - Soniox transcript & config

private func frame(_ json: String) -> Data { Data(json.utf8) }

private func sonioxTranscriptChecks() {
    var transcript = SonioxTranscript()
    check(transcript.apply(frame(#"{"tokens":[{"text":"Bug","is_final":false}]}"#)) && transcript.text == "Bug" && transcript.confirmed.isEmpty,
          "a word Soniox may still change shows as the preview")
    check(transcript.apply(frame(#"{"tokens":[{"text":"Bug","is_final":true},{"text":" is","is_final":false}]}"#)) && transcript.confirmed == "Bug"
          && transcript.preview == " is" && transcript.text == "Bug is", "final words add to the confirmed text and the preview is rebuilt")
    check(transcript.apply(frame(#"{"tokens":[{"text":" is here","is_final":true},{"text":"<fin>","is_final":true}],"final_audio_proc_ms":900}"#))
          && transcript.text == "Bug is here" && transcript.finalized && transcript.isSettled && !transcript.finished,
          "the finalize's marker makes every word final")
    var unfinished = SonioxTranscript()
    unfinished.apply(frame(#"{"tokens":[{"text":"Hello","is_final":false}]}"#))
    unfinished.apply(frame(#"{"tokens":[],"finished":true}"#))
    check(unfinished.finished && unfinished.confirmed == "Hello" && unfinished.preview.isEmpty, "when Soniox finishes, the words that showed are kept")
    var refused = SonioxTranscript()
    check(!refused.apply(frame(#"{"error_code":401,"error_message":"Invalid API key.","error_type":"unauthenticated","request_id":"x"}"#))
          && refused.hasError && refused.errorCode == 401 && refused.errorType == "unauthenticated"
          && refused.errorMessage == "Invalid API key." && refused.text.isEmpty,
          "an error frame captures error_code, error_type and error_message")
    check(!refused.apply(frame("not json")) && !refused.apply(frame(#"{"tokens":[{"text":"","is_final":true}]}"#)), "what isn't words changes nothing")
    var cut = SonioxTranscript()
    cut.apply(frame(#"{"tokens":[{"text":"Step one","is_final":true},{"text":" open","is_final":false}]}"#))
    check(!cut.apply(frame(#"{"error_code":413,"error_message":"Max duration.","error_type":"max_audio_duration_reached"}"#))
          && cut.errorCode == 413 && cut.errorType == "max_audio_duration_reached" && cut.text == "Step one open",
          "an error after words leaves the words that showed")
    var ended = SonioxTranscript()
    check(!ended.apply(frame(#"{"tokens":[{"text":"<end>","is_final":true}]}"#)) && !ended.endpointed && !ended.isSettled,
          "an endpoint before any words, after a noise, isn't the end of the label")
    ended.apply(frame(#"{"tokens":[{"text":"Login","is_final":true},{"text":" but","is_final":false}]}"#))
    let unsaid = ended.heard
    check(ended.apply(frame(#"{"tokens":[{"text":" button","is_final":true},{"text":"<end>","is_final":true}],"final_audio_proc_ms":1320,"total_audio_proc_ms":1440}"#))
          && ended.text == "Login button" && ended.endpointed && !ended.isSettled,
          "Soniox's endpoint says every word so far is final, without settling the label")
    check(unsaid == nil && ended.heard == 1.44, "and Soniox says how much of the audio it has heard")
    check(ended.apply(frame(#"{"tokens":[{"text":" then","is_final":false}]}"#)) && ended.text == "Login button then" && !ended.endpointed,
          "words after it carry the label on")
    ended.apply(frame(#"{"tokens":[{"text":" then save","is_final":true},{"text":"<end>","is_final":true}]}"#))
    check(ended.text == "Login button then save" && ended.endpointed, "until Soniox hears the next end")
}

private func sonioxConfigChecks() {
    check(SonioxConfig.defaultModel == "stt-rt-v6" && SonioxConfig.maxAudioBytes == 960_000,
          "Soniox uses stt-rt-v6 and a hard 30 s (960,000 byte) PCM cap")
    let payload = (try? JSONSerialization.jsonObject(with: SonioxConfig.payload(languages: ["zh-Hans-CN", "en-US"]))) as? [String: Any] ?? [:]
    check(payload["model"] as? String == "stt-rt-v6" && payload["audio_format"] as? String == "pcm_s16le" && payload["sample_rate"] as? Int == 16_000
          && payload["num_channels"] as? Int == 1 && payload["language_hints"] as? [String] == ["zh", "en"] && payload["api_key"] == nil
          && payload["enable_endpoint_detection"] as? Bool == true,
          "the stream starts with stt-rt-v6, 16 kHz mono pcm_s16le, language hints, endpoint detection, and no api_key in the payload")
    check(SonioxConfig.hints(preferred: ["zh-Hans-CN", "en-US", "ja-JP"], app: "zh-Hans") == ["zh", "en", "ja"]
          && SonioxConfig.hints(preferred: ["nb-NO", "fil-PH", "iw", "xx-YY"], app: "en") == ["no", "tl", "he", "en"]
          && SonioxConfig.hints(preferred: ["fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR"], app: "en") == ["fr", "de", "es", "it"]
          && SonioxConfig.hints(preferred: ["ja-JP"], app: "ja") == ["ja", "en"] && SonioxConfig.hints(preferred: [], app: "zh-Hant") == ["zh", "en"],
          "the hints are the Mac's languages Soniox knows, then NeatShot's, with English, at most four")
    check(SonioxConfig.supported.count == 60 && SonioxConfig.languageHints(["yue-Hant-HK", "zh-TW"]) == ["zh"], "Cantonese and Taiwanese Chinese both hint Chinese")
    check(SonioxConfig.isTraditional("zh-Hant-TW") && SonioxConfig.isTraditional("zh-TW") && SonioxConfig.isTraditional("zh-HK")
          && !SonioxConfig.isTraditional("zh-Hans-CN") && !SonioxConfig.isTraditional("zh-Hans-HK") && !SonioxConfig.isTraditional("en-US"),
          "a Mac set to Traditional Chinese is told apart from Simplified")
    let converted = SonioxConfig.inScript("这个按钮应该移到右边", traditional: true)
    check(converted.hasPrefix("這個按鈕") && SonioxConfig.inScript("这个按钮", traditional: false) == "这个按钮"
          && SonioxConfig.inScript("Move this", traditional: true) == "Move this", "Chinese words come in Traditional characters for a Mac set to them")
}

// MARK: - SonioxKeyStore (storage, every state row, secret isolation)

private func prepareStore(_ store: SonioxKeyStore) {
    var ready = false
    store.prepare { ready = true }
    _ = spokenLabelWait { ready }
}

private func saveKey(_ store: SonioxKeyStore, _ key: String) -> Result<Bool, SonioxKeyStore.SaveError>? {
    var result: Result<Bool, SonioxKeyStore.SaveError>?
    store.save(key) { result = $0.map { true } }
    _ = spokenLabelWait { result != nil }
    return result
}

private func removeKey(_ store: SonioxKeyStore) -> Result<Bool, SonioxKeyStore.RemoveError>? {
    var result: Result<Bool, SonioxKeyStore.RemoveError>?
    store.remove { result = $0.map { true } }
    _ = spokenLabelWait { result != nil }
    return result
}

private func sonioxKeyStoreChecks() {
    check(SonioxKeyStore.keychainService == "NeatShot Soniox" && SonioxKeyStore.keychainService != KeychainSecrets().service,
          "Soniox uses its own Keychain service separate from NeatShot Cloud")
    check(SonioxKeyStore.websocketURL.absoluteString == "wss://stt-rt.soniox.com/transcribe-websocket",
          "Soniox connects directly to Soniox's real-time WebSocket")

    // Lazy load: init does not read Keychain; missing item -> .unconfigured; read error -> .keyStoreError.
    let secrets = MemorySecrets()
    let store = SonioxKeyStore(secrets: secrets, watchesNetwork: false)
    check(store.state == .loading && !store.hasSavedKey, "key store loads lazily and does not read on init")
    prepareStore(store)
    check(store.state == .unconfigured && !store.hasSavedKey && store.makeStream(languages: ["en"], generation: store.generation) == nil,
          "with no key, state is unconfigured and no cloud stream is made")

    // Keychain read failure is told apart from "no key" and can be retried once unlocked.
    let lockedSecrets = MemorySecrets()
    lockedSecrets.write("snx_saved_key", for: SonioxKeyStore.keychainAccount)
    lockedSecrets.readFailure = errSecInteractionNotAllowed
    let lockedStore = SonioxKeyStore(secrets: lockedSecrets, watchesNetwork: false)
    prepareStore(lockedStore)
    check(lockedStore.state == .keyStoreError && lockedStore.isKeyUnreadable && !lockedStore.hasSavedKey,
          "Keychain read failure surfaces as keyStoreError rather than unconfigured")
    lockedSecrets.readFailure = nil
    lockedStore.retry()
    check(spokenLabelWait { lockedStore.state == .ready } && lockedStore.hasSavedKey,
          "retrying after Keychain unlocks loads the saved key")

    // Validation + save/remove error reporting.
    check(saveKey(store, "   ") == .failure(.invalidKey)
          && saveKey(store, "snx_bad\r\nX-Injected: 1") == .failure(.invalidKey),
          "empty keys and keys with line breaks or control characters are rejected")
    secrets.writeFailure = errSecAuthFailed
    check(saveKey(store, "snx_user_1") == .failure(.keychain(errSecAuthFailed)) && store.state == .unconfigured,
          "a Keychain write failure reports an error instead of claiming success")
    secrets.writeFailure = nil

    var clock = Date(timeIntervalSince1970: 2_000_000_000)
    var requests: [URLRequest] = []
    let keyStore = SonioxKeyStore(secrets: secrets, connect: { request in
        requests.append(request)
        return FakeSonioxConnection(request)
    }, watchesNetwork: false)
    keyStore.now = { clock }
    prepareStore(keyStore)

    let secretKey = "snx_secret_DO_NOT_LEAK_98765"
    let gen0 = keyStore.generation
    check(saveKey(keyStore, "  " + secretKey + "  ") == .success(true)
          && keyStore.state == .ready && keyStore.hasSavedKey && keyStore.generation == gen0 + 1
          && secrets.values[SonioxKeyStore.keychainAccount] == secretKey,
          "saving trims whitespace, stores under NeatShot Soniox account, bumps generation, and becomes ready")

    // Secret leak audit: key goes ONLY in Authorization header, never in URL, start payload, UserDefaults, errors or analytics.
    let stream = keyStore.makeStream(languages: ["en"], generation: keyStore.generation)
    stream?.open(config: SonioxConfig.payload(languages: ["en"]))
    let upgradeRequest = requests.last
    let startPayload = String(decoding: SonioxConfig.payload(languages: ["en"]), as: UTF8.self)
    let defaultsDump = String(describing: UserDefaults.standard.dictionaryRepresentation())
    check(upgradeRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer " + secretKey
          && upgradeRequest?.url?.absoluteString.contains(secretKey) == false
          && !startPayload.contains(secretKey)
          && !defaultsDump.contains(secretKey)
          && !SpokenLabelFailure.invalidAPIKey.message.contains(secretKey)
          && !SpokenLabelFailure.invalidAPIKey.reportName.contains(secretKey),
          "the API key appears only in the WebSocket Authorization header — never in URL, start payload, defaults, errors, or analytics")
    stream?.cancel()

    // State row: 401 -> sticky pause until key changes (retry does NOT clear it).
    let gen1 = keyStore.generation
    keyStore.recordFailure(.invalidKey, for: gen1)
    check(keyStore.state == .invalidKey && keyStore.makeStream(languages: ["en"], generation: gen1) == nil,
          "401 invalidKey pauses cloud immediately")
    keyStore.retry()
    keyStore.networkChanged(available: false)
    keyStore.networkChanged(available: true)
    clock += 3600
    check(keyStore.state == .invalidKey, "401 stays paused across time, retry, and network changes until a new key is saved")

    // Stale generation failures are ignored after key replacement.
    check(saveKey(keyStore, "snx_user_2") == .success(true) && keyStore.state == .ready, "saving a new key clears 401")
    keyStore.recordFailure(.invalidKey, for: gen1)
    check(keyStore.state == .ready, "a late failure from an older key generation is ignored")

    // State row: 403 -> sticky pause until key changes (retry does NOT clear it).
    keyStore.recordFailure(.permissionDenied, for: keyStore.generation)
    keyStore.retry()
    clock += 3600
    check(keyStore.state == .permissionDenied, "403 permissionDenied stays paused until a new key is saved")
    _ = saveKey(keyStore, "snx_user_3")
    check(keyStore.state == .ready, "saving a new key clears 403")

    // State row: 402 -> billing pause, cleared by explicit retry OR key change.
    keyStore.recordFailure(.billing, for: keyStore.generation)
    clock += 3600
    check(keyStore.state == .billingExhausted, "402 billing pause does not expire on its own")
    keyStore.retry()
    check(keyStore.state == .ready, "402 billing pause clears on explicit retry")
    keyStore.recordFailure(.billing, for: keyStore.generation)
    _ = saveKey(keyStore, "snx_user_4")
    check(keyStore.state == .ready, "402 billing pause also clears when the key changes")

    // State row: 429 -> 60 s pause, then ready.
    keyStore.recordFailure(.rateLimited, for: keyStore.generation)
    let ratePausedNow: Bool = { if case .rateLimited = keyStore.state { return true }; return false }()
    clock += 59
    let rateStillPaused: Bool = { if case .rateLimited = keyStore.state { return true }; return false }()
    clock += 2
    check(ratePausedNow && rateStillPaused && keyStore.state == .ready, "429 pauses cloud for 60 s, then resumes")

    // State row: 500/503 -> 60 s pause, then ready.
    keyStore.recordFailure(.serverError(503), for: keyStore.generation)
    let serverPausedNow: Bool = { if case .serverUnavailable = keyStore.state { return true }; return false }()
    clock += 61
    check(serverPausedNow && keyStore.state == .ready, "5xx pauses cloud for 60 s, then resumes")

    // State row: offline -> 30 s pause, cleared early when network goes down and back up (or was already down and comes back).
    keyStore.recordFailure(.connection, for: keyStore.generation)
    let offlineNow: Bool = { if case .offline = keyStore.state { return true }; return false }()
    keyStore.networkChanged(available: true)
    let stillOfflineBeforeDrop: Bool = { if case .offline = keyStore.state { return true }; return false }()
    keyStore.networkChanged(available: false)
    keyStore.networkChanged(available: true)
    check(offlineNow && stillOfflineBeforeDrop && keyStore.state == .ready,
          "offline pauses for 30 s and recovers early once network transitions down -> up")
    keyStore.networkChanged(available: false)
    keyStore.recordFailure(.connection, for: keyStore.generation)
    keyStore.networkChanged(available: true)
    check(keyStore.state == .ready, "when network was already down, coming back up clears the offline pause")
    keyStore.recordFailure(.connection, for: keyStore.generation)
    clock += 31
    check(keyStore.state == .ready, "offline pause also expires after 30 s")

    // Remove: reports failure instead of claiming success, succeeds and bumps generation when Keychain allows.
    secrets.deleteFailure = errSecAuthFailed
    check(removeKey(keyStore) == .failure(.keychain(errSecAuthFailed)) && keyStore.hasSavedKey,
          "Keychain delete failure reports an error and does not claim the key was removed")
    secrets.deleteFailure = nil
    let genBeforeRemove = keyStore.generation
    check(removeKey(keyStore) == .success(true) && keyStore.state == .unconfigured && !keyStore.hasSavedKey
          && keyStore.generation > genBeforeRemove && secrets.values[SonioxKeyStore.keychainAccount] == nil,
          "removing the key clears Keychain, returns to unconfigured, and bumps generation")

    // A3: remove() failing while the initial Keychain read is still running must not leave loadState stuck at .loading.
    final class BlockingLookupSecrets: ShareSecrets {
        private let lock = NSLock()
        private let firstLookupStarted = DispatchSemaphore(value: 0)
        private let releaseFirstLookup = DispatchSemaphore(value: 0)
        private var count = 0
        private var savedKey: String? = "snx_still_saved"
        var deleteStatus: OSStatus = errSecAuthFailed
        var lookupCount: Int { lock.withLock { count } }
        func waitForFirstLookup() -> Bool { firstLookupStarted.wait(timeout: .now() + 2) == .success }
        func releaseLookup() { releaseFirstLookup.signal() }
        func lookup(_ account: String) -> SecretRead {
            let current = lock.withLock { () -> Int in
                count += 1
                return count
            }
            if current == 1 {
                firstLookupStarted.signal()
                _ = releaseFirstLookup.wait(timeout: .now() + 2)
            }
            return lock.withLock { savedKey.map(SecretRead.value) ?? .notFound }
        }
        func store(_ value: String, for account: String) -> OSStatus {
            lock.withLock { savedKey = value }
            return errSecSuccess
        }
        func remove(_ account: String) -> OSStatus {
            if deleteStatus == errSecSuccess { lock.withLock { savedKey = nil } }
            return deleteStatus
        }
    }
    let blockingSecrets = BlockingLookupSecrets()
    let racingStore = SonioxKeyStore(secrets: blockingSecrets, watchesNetwork: false)
    racingStore.prepare()
    check(blockingSecrets.waitForFirstLookup() && racingStore.state == .loading,
          "A3: initial prepare() is in flight in .loading state")
    var removeOutcome: Result<Void, SonioxKeyStore.RemoveError>?
    racingStore.remove { removeOutcome = $0 }
    blockingSecrets.releaseLookup()
    let waited = spokenLabelWait(2) { removeOutcome != nil }
    let removeFailed: Bool = {
        if case .failure(.keychain(errSecAuthFailed))? = removeOutcome { return true }
        return false
    }()
    check(waited && removeFailed,
          "A3: remove() reports Keychain deletion failure while initial read is in flight")
    check(spokenLabelWait(2) { racingStore.state == .ready } && racingStore.hasSavedKey && blockingSecrets.lookupCount == 2,
          "A3: after a failed remove() during initial load, SonioxKeyStore reloads instead of staying stuck in .loading")
}

// MARK: - SonioxStream WebSocket behavior

/// Soniox's WebSocket, in memory.
private final class FakeSonioxConnection: SonioxConnection {
    let request: URLRequest
    var status: Int?
    var sendError: Error?
    private(set) var opened = false
    private(set) var closed = false
    /// Text messages as sent; audio as its size.
    private(set) var sent: [String] = []
    private(set) var sentAudioBytes = 0
    private var receiving: ((Result<URLSessionWebSocketTask.Message, Error>) -> Void)?
    init(_ request: URLRequest) { self.request = request }
    func open() { opened = true }
    func send(_ message: URLSessionWebSocketTask.Message, done: @escaping (Error?) -> Void) {
        if let sendError {
            done(sendError)
            return
        }
        switch message {
        case .string(let text): sent.append(text)
        case .data(let data):
            sent.append("audio \(data.count)")
            sentAudioBytes += data.count
        @unknown default: break
        }
        done(nil)
    }
    func receive(_ done: @escaping (Result<URLSessionWebSocketTask.Message, Error>) -> Void) { receiving = done }
    func close() { closed = true }
    /// Delivers a JSON text frame from Soniox.
    func deliver(_ text: String) {
        let done = receiving
        receiving = nil
        done?(.success(.string(text)))
    }
    /// The connection drops, or the upgrade is refused with `status`.
    func drop(status: Int? = nil) {
        self.status = status
        let done = receiving
        receiving = nil
        done?(.failure(URLError(.networkConnectionLost)))
    }
}

private func sonioxStreamChecks() {
    let previousLimit = SonioxStream.holdLimit
    let previousGrace = SonioxStream.sendFailureGrace
    let previousMaxBytes = SonioxStream.maxAudioBytes
    defer {
        SonioxStream.holdLimit = previousLimit
        SonioxStream.sendFailureGrace = previousGrace
        SonioxStream.maxAudioBytes = previousMaxBytes
    }
    var connections: [FakeSonioxConnection] = []
    func stream(_ key: String = "snx_user_test") -> SonioxStream {
        SonioxStream(apiKey: key) { request in
            let connection = FakeSonioxConnection(request)
            connections.append(connection)
            return connection
        }
    }
    let config = SonioxConfig.payload(languages: ["en"])
    let start = [String(decoding: config, as: UTF8.self), "audio 3200"]
    func header(_ connection: FakeSonioxConnection) -> String? { connection.request.value(forHTTPHeaderField: "Authorization") }

    // Error classification for all documented Soniox codes/types.
    check(SonioxStream.classifyFailure(status: 401, type: "unauthenticated") == .invalidKey
          && SonioxStream.classifyFailure(status: 402, type: nil) == .billing
          && SonioxStream.classifyFailure(status: 403, type: "permission_denied") == .permissionDenied
          && SonioxStream.classifyFailure(status: 408, type: "request_timeout") == .timeout
          && SonioxStream.classifyFailure(status: 413, type: "max_audio_duration_reached") == .maxDuration
          && SonioxStream.classifyFailure(status: 429, type: "limit_exceeded") == .rateLimited
          && SonioxStream.classifyFailure(status: 429, type: "max_concurrent_connections_reached") == .rateLimited
          && SonioxStream.classifyFailure(status: 500, type: "internal_error") == .serverError(500)
          && SonioxStream.classifyFailure(status: 503, type: "service_unavailable") == .serverError(503),
          "every documented Soniox error_code and error_type classifies cleanly")

    var events: [SpeechStreamEvent] = []
    let first = stream()
    first.onEvent = { events.append($0) }
    first.open(config: config)
    check(connections.count == 1 && connections[0].opened && connections[0].sent.isEmpty
          && header(connections[0]) == "Bearer snx_user_test"
          && connections[0].request.url?.absoluteString == "wss://stt-rt.soniox.com/transcribe-websocket",
          "a stream connects with Authorization: Bearer <key>, no key in URL, and sends nothing before audio")
    first.send(Data(count: 3200))
    check(connections[0].sent == start, "its first audio sends the stt-rt-v6 config, then the audio")

    let second = stream(), third = stream()
    second.open(config: config)
    third.open(config: config)
    check(connections[1].closed && !connections[2].closed && !connections[0].closed,
          "one connection at most is held in the app: the next one closes it, but not a stream that has started")
    second.send(Data(count: 3200))
    check(connections.count == 4 && connections[3].sent == start && header(connections[3]) == header(connections[1]),
          "the stream let go connects again with the same key when its audio comes, losing none")
    var thirdEvents: [SpeechStreamEvent] = []
    third.onEvent = { thirdEvents.append($0) }
    connections[2].drop()
    check(thirdEvents.isEmpty && connections.count == 4, "a held connection that drops silently says nothing")
    third.send(Data(count: 3200))
    check(connections.count == 5 && connections[4].sent == start && thirdEvents.isEmpty, "and connects again when its audio comes")

    // Held-open connection receiving a JSON 401/402/403 error frame BEFORE any speech must report it immediately!
    for (json, expected): (String, SonioxFailure) in [
        (#"{"error_code":401,"error_type":"unauthenticated","error_message":"Invalid API key."}"#, .invalidKey),
        (#"{"error_code":402,"error_message":"Monthly budget exceeded."}"#, .billing),
        (#"{"error_code":403,"error_type":"permission_denied","error_message":"No realtime permission."}"#, .permissionDenied),
        (#"{"error_code":429,"error_type":"limit_exceeded","error_message":"Too many requests."}"#, .rateLimited),
        (#"{"error_code":503,"error_type":"service_unavailable","error_message":"Try later."}"#, .serverError(503))
    ] {
        let heldErr = stream()
        var heldEvents: [SpeechStreamEvent] = []
        heldErr.onEvent = { heldEvents.append($0) }
        heldErr.open(config: config)
        connections.last?.deliver(json)
        check(heldEvents == [.failed(expected)], "held connection reports \(expected) JSON frame before speech")
    }

    // Idle 408 timeout on a held connection before speech lets go quietly (reconnects if spoken to).
    let idle408 = stream()
    var idle408Events: [SpeechStreamEvent] = []
    idle408.onEvent = { idle408Events.append($0) }
    idle408.open(config: config)
    connections.last?.deliver(#"{"error_code":408,"error_type":"request_timeout","error_message":"Idle."}"#)
    check(idle408Events.isEmpty && connections.last?.closed == true, "idle 408 on an unused held connection lets go quietly")
    idle408.send(Data(count: 3200))
    check(connections.last?.sent == start && idle408Events.isEmpty, "and reconnects cleanly if audio arrives after")

    // HTTP upgrade status refusal (401/403/402/429/503).
    let refusedUpgrade = stream()
    var refusedEvents: [SpeechStreamEvent] = []
    refusedUpgrade.onEvent = { refusedEvents.append($0) }
    refusedUpgrade.open(config: config)
    connections.last?.drop(status: 401)
    check(refusedEvents == [.failed(.invalidKey)], "HTTP 401 on WebSocket upgrade reports invalidKey")
    connections[0].drop()
    check(events == [.failed(.connection)], "a started stream that drops reports connection failure")

    // Race: a send error racing an incoming 401 JSON frame must NOT turn 401 into .connection/offline!
    SonioxStream.sendFailureGrace = 0.15
    let racing = stream()
    var racingEvents: [SpeechStreamEvent] = []
    racing.onEvent = { racingEvents.append($0) }
    racing.open(config: config)
    let raceConn = connections.last!
    raceConn.sendError = URLError(.networkConnectionLost)
    racing.send(Data(count: 3200))
    check(racingEvents.isEmpty, "send failure waits briefly for an incoming server error frame")
    raceConn.deliver(#"{"error_code":401,"error_type":"unauthenticated","error_message":"Invalid API key."}"#)
    spokenLabelSpin(0.2)
    check(racingEvents == [.failed(.invalidKey)], "a send error racing a 401 JSON frame reports invalidKey, never offline")

    // When no error frame arrives after send error, it falls back to .connection after sendFailureGrace.
    let realDrop = stream()
    var dropEvents: [SpeechStreamEvent] = []
    realDrop.onEvent = { dropEvents.append($0) }
    realDrop.open(config: config)
    connections.last?.sendError = URLError(.networkConnectionLost)
    realDrop.send(Data(count: 3200))
    check(spokenLabelWait(1) { dropEvents == [.failed(.connection)] }, "without an error frame, send error falls back to .connection")

    // Background, hold limit, cancel, and hard 30 s PCM cap on socket sends.
    let backgrounded = stream()
    backgrounded.open(config: config)
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    check(connections.last?.closed == true, "the app going to the background closes the held connection")
    SonioxStream.holdLimit = 0.1
    let lingering = stream()
    lingering.open(config: config)
    spokenLabelSpin(0.25)
    check(connections.last?.closed == true, "a held connection is let go after holdLimit")
    let cancelled = stream()
    cancelled.open(config: config)
    let beforeCancel = connections.count
    cancelled.cancel()
    cancelled.send(Data(count: 3200))
    check(connections.last?.closed == true && connections.last?.sent.isEmpty == true && connections.count == beforeCancel,
          "a cancelled stream closes its connection and sends nothing after")

    SonioxStream.maxAudioBytes = 10_000
    let capped = stream()
    capped.open(config: config)
    capped.send(Data(count: 6_000))
    capped.send(Data(count: 6_000))
    capped.send(Data(count: 6_000))
    check(connections.last?.sentAudioBytes == 10_000, "SonioxStream enforces its hard audio byte cap on socket sends (V09)")
}

// MARK: - Test fakes & rig

private final class FakeMicrophone: SpeechMicrophone {
    var fails = false
    private(set) var running = false
    private(set) var started = 0
    private var onAudio: ((Data, Double, TimeInterval) -> Void)?

    func start(onAudio: @escaping (Data, Double, TimeInterval) -> Void) throws {
        if fails { throw MicrophoneCapture.Failure.unavailable }
        running = true
        started += 1
        self.onAudio = onAudio
    }
    func stop() { running = false }

    func say(level: Double, seconds: TimeInterval = 0.25, sample: UInt8 = 1) {
        guard running else { return }
        onAudio?(Data(repeating: sample, count: Int(seconds * Double(SonioxConfig.sampleRate)) * 2), level, seconds)
    }
}

private final class FakeSpeechStream: SpeechStream {
    var onEvent: ((SpeechStreamEvent) -> Void)?
    let generation: Int
    private(set) var config: Data?
    private(set) var audio = Data()
    private(set) var finished = false
    private(set) var cancelled = false
    init(generation: Int = 0) { self.generation = generation }
    func open(config: Data) { self.config = config }
    func send(_ audio: Data) { self.audio.append(audio) }
    func finish() { finished = true }
    func cancel() { cancelled = true }
    func answer(_ event: SpeechStreamEvent) { onEvent?(event) }
}

private final class FakeLocalSpeech: LocalSpeechSource {
    var availability: LocalSpeechAvailability = .available
    private(set) var looked = 0
    private(set) var streams: [FakeSpeechStream] = []
    private var waiters: [() -> Void] = []
    var stream: FakeSpeechStream? { streams.last }
    func look() { looked += 1 }
    func prepare(_ completion: @escaping () -> Void) {
        if availability != .checking {
            completion()
        } else {
            waiters.append(completion)
        }
    }
    func resolve(to next: LocalSpeechAvailability) {
        availability = next
        let pending = waiters
        waiters = []
        pending.forEach { $0() }
        NotificationCenter.default.post(name: .spokenLabelServiceChanged, object: self)
    }
    func makeStream() -> SpeechStream? {
        guard availability == .available else { return nil }
        let stream = FakeSpeechStream()
        streams.append(stream)
        return stream
    }
}

/// Wraps a real `SonioxKeyStore` (backed by `MemorySecrets`) while letting checks inject fake `FakeSpeechStream`s.
private final class RigCloudProvider: CloudSpeechProvider {
    let keyStore: SonioxKeyStore
    var streams: [FakeSpeechStream] = []
    var delayPrepare: TimeInterval = 0
    private var delayedWaiters: [() -> Void] = []
    private var holdingPrepare = false

    init(secrets: MemorySecrets = MemorySecrets(), savedKey: String? = "snx_test_user_key") {
        if let savedKey { secrets.write(savedKey, for: SonioxKeyStore.keychainAccount) }
        keyStore = SonioxKeyStore(secrets: secrets, watchesNetwork: false)
    }

    var state: CloudSpeechState { holdingPrepare ? .loading : keyStore.state }
    var generation: Int { keyStore.generation }

    func prepare(_ completion: (() -> Void)?) {
        if delayPrepare > 0 {
            holdingPrepare = true
            if let completion { delayedWaiters.append(completion) }
            DispatchQueue.main.asyncAfter(deadline: .now() + delayPrepare) { [weak self] in
                guard let self else { return }
                self.delayPrepare = 0
                self.holdingPrepare = false
                self.keyStore.prepare {
                    let waiters = self.delayedWaiters
                    self.delayedWaiters = []
                    waiters.forEach { $0() }
                }
            }
            return
        }
        keyStore.prepare(completion)
    }

    func makeStream(languages: [String], generation expectedGeneration: Int) -> SpeechStream? {
        guard expectedGeneration == generation, state == .ready else { return nil }
        let stream = FakeSpeechStream(generation: expectedGeneration)
        streams.append(stream)
        return stream
    }

    func recordFailure(_ failure: SonioxFailure, for streamGeneration: Int) {
        keyStore.recordFailure(failure, for: streamGeneration)
    }

    func retry() {
        keyStore.retry()
    }
}

private final class SpokenLabelRig {
    var status: AVAuthorizationStatus = .authorized
    var grants = true
    private(set) var asked = 0
    var onAsk: (() -> Void)?
    var microphoneFails = false
    private(set) var microphones: [FakeMicrophone] = []
    let secrets = MemorySecrets()
    let cloud: RigCloudProvider
    var script: (String) -> String = { $0 }
    var local: FakeLocalSpeech?

    init(savedKey: String? = "snx_test_user_key", prepareImmediately: Bool = true) {
        cloud = RigCloudProvider(secrets: secrets, savedKey: savedKey)
        if prepareImmediately { prepareStore(cloud.keyStore) }
    }

    var microphone: FakeMicrophone? { microphones.last }
    var streams: [FakeSpeechStream] { cloud.streams }
    var stream: FakeSpeechStream? { cloud.streams.last }
    var keyStore: SonioxKeyStore { cloud.keyStore }

    var services: SpokenLabelServices {
        SpokenLabelServices(
            microphoneStatus: { [weak self] in self?.status ?? .denied },
            requestMicrophone: { [weak self] answer in
                guard let self else { return }
                self.asked += 1
                self.onAsk?()
                self.status = self.grants ? .authorized : .denied
                DispatchQueue.main.async { answer(self.grants) }
            },
            makeMicrophone: { [weak self] in
                let microphone = FakeMicrophone()
                microphone.fails = self?.microphoneFails ?? true
                self?.microphones.append(microphone)
                return microphone
            },
            cloud: cloud, languages: { ["en", "zh"] }, script: { [weak self] in self?.script($0) ?? $0 }, local: local)
    }
}

// MARK: - Session

private func spokenLabelSessionChecks() {
    // Speech, a pause, and the words.
    let rig = SpokenLabelRig()
    let session = SpokenLabelSession(shapeID: UUID(), services: rig.services)
    var outcome: SpokenLabelSession.Outcome?
    session.onEnd = { outcome = $0 }
    session.start()
    let microphone = rig.microphone!
    let stream = rig.stream!
    for sample in UInt8(1)...4 { microphone.say(level: 0.8, sample: sample) }
    let config = stream.config.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    let early = Data((UInt8(1)...4).flatMap { Data(repeating: $0, count: 8000) })
    check(config?["language_hints"] as? [String] == ["en", "zh"] && config?["model"] as? String == "stt-rt-v6"
          && config?["api_key"] == nil && stream.audio == early,
          "the stream gets stt-rt-v6 config without api_key, then everything said in order")
    microphone.say(level: 0.8, sample: 5)
    check(stream.audio.count == early.count + 8000, "then the audio as it comes")
    stream.answer(.words("Bug is"))
    check(session.words == "Bug is" && session.autoStop.heardWords, "the words heard so far show")
    for _ in 0..<4 { microphone.say(level: 0.05) }
    check(session.phase == .listening, "a short pause keeps listening")
    microphone.say(level: 0.05)
    check(session.phase == .transcribing && !microphone.running, "a pause of 1.2 s stops the microphone")
    check(spokenLabelWait { stream.finished }, "then the stream is asked for its last words")
    stream.answer(.finished(" Bug is here "))
    check(outcome == .heard("Bug is here") && session.phase == .ended && stream.cancelled, "the last words are the label")

    // Silence.
    let quiet = SpokenLabelRig()
    let silent = SpokenLabelSession(shapeID: UUID(), services: quiet.services)
    var silence: SpokenLabelSession.Outcome?
    silent.onEnd = { silence = $0 }
    silent.start()
    for _ in 0..<20 { quiet.microphone?.say(level: 0.05) }
    check(silence == .empty && quiet.microphone?.running == false && quiet.stream?.cancelled == true && quiet.stream?.audio.isEmpty == true,
          "five seconds of silence end the label without one, having sent Soniox nothing")

    // Speech, but no words.
    let mumble = SpokenLabelRig()
    let unheard = SpokenLabelSession(shapeID: UUID(), services: mumble.services)
    var mumbled: SpokenLabelSession.Outcome?
    unheard.onEnd = { mumbled = $0 }
    unheard.start()
    for _ in 0..<2 { mumble.microphone?.say(level: 0.8) }
    for _ in 0..<5 { mumble.microphone?.say(level: 0.05) }
    _ = spokenLabelWait { mumble.stream?.finished == true }
    mumble.stream?.answer(.finished(""))
    check(mumbled == .failed(.notHeard), "speech without words says it wasn't heard")

    // 401/403/402/429/500/503/offline: no retry; records provider failure FIRST; replays to local when available, else fails cleanly.
    for (sonioxError, expectedFailure, expectedStateCheck): (SonioxFailure, SpokenLabelFailure, (CloudSpeechState) -> Bool) in [
        (.invalidKey, .invalidAPIKey, { $0 == .invalidKey }),
        (.permissionDenied, .permissionDenied, { $0 == .permissionDenied }),
        (.billing, .accountBilling, { $0 == .billingExhausted }),
        (.rateLimited, .rateLimited, { if case .rateLimited = $0 { return true }; return false }),
        (.serverError(500), .unavailable, { if case .serverUnavailable = $0 { return true }; return false }),
        (.serverError(503), .unavailable, { if case .serverUnavailable = $0 { return true }; return false }),
        (.connection, .offline, { if case .offline = $0 { return true }; return false })
    ] {
        // Without on-device recognizer: fails with expected failure, never opens a second cloud stream, and updates store state.
        let noLocal = SpokenLabelRig()
        let failing = SpokenLabelSession(shapeID: UUID(), services: noLocal.services)
        var failOutcome: SpokenLabelSession.Outcome?
        failing.onEnd = { failOutcome = $0 }
        failing.start()
        noLocal.stream?.answer(.failed(sonioxError))
        check(failOutcome == .failed(expectedFailure) && noLocal.streams.count == 1 && expectedStateCheck(noLocal.keyStore.state),
              "\(sonioxError) without local recognizer fails with \(expectedFailure), never retries, and records provider state")

        // With on-device recognizer: replays captured audio once AND still records provider state first.
        let withLocal = SpokenLabelRig()
        withLocal.local = FakeLocalSpeech()
        let replayed = SpokenLabelSession(shapeID: UUID(), services: withLocal.services)
        var replayOutcome: SpokenLabelSession.Outcome?
        var notedCloudFailure: SpokenLabelFailure?
        replayed.onCloudFailure = { notedCloudFailure = $0 }
        replayed.onEnd = { replayOutcome = $0 }
        replayed.start()
        withLocal.microphone?.say(level: 0.8, sample: 9)
        withLocal.stream?.answer(.failed(sonioxError))
        check(replayed.isLocal && withLocal.local?.stream?.audio == Data(repeating: 9, count: 8000)
              && expectedStateCheck(withLocal.keyStore.state) && withLocal.streams.count == 1
              && (expectedFailure.needsUserAction ? notedCloudFailure == expectedFailure : notedCloudFailure == nil),
              "\(sonioxError) with local recognizer records provider failure first and replays captured audio locally")
        withLocal.local?.stream?.answer(.finished("Fallback label"))
        check(replayOutcome == .heard("Fallback label"), "\(sonioxError) local replay lands the label")
    }

    // Broken off mid-phrase (no local recognizer): partial words land AND provider failure is still recorded first!
    func brokenOff(_ label: String, transcribing: Bool = false, _ breakOff: (FakeSpeechStream) -> Void,
                   expect: SpokenLabelSession.Outcome, expectState: ((CloudSpeechState) -> Bool)? = nil) {
        let rig = SpokenLabelRig()
        let session = SpokenLabelSession(shapeID: UUID(), services: rig.services)
        var outcome: SpokenLabelSession.Outcome?
        session.onEnd = { outcome = $0 }
        session.start()
        guard let stream = rig.stream else { return check(false, label) }
        rig.microphone?.say(level: 0.8)
        stream.answer(.words("The login "))
        if transcribing {
            session.finish()
            _ = spokenLabelWait { stream.finished }
        }
        breakOff(stream)
        let stateOK = expectState?(rig.keyStore.state) ?? true
        check(outcome == expect && stateOK && session.phase == .ended && rig.microphone?.running == false && stream.cancelled, label)
    }
    brokenOff("a connection that drops mid-phrase lands the words that showed and records offline",
              { $0.answer(.failed(.connection)) }, expect: .heard("The login"),
              expectState: { if case .offline = $0 { return true }; return false })
    brokenOff("so does one that drops while the last words come", transcribing: true,
              { $0.answer(.failed(.connection)) }, expect: .heard("The login"))
    brokenOff("a 401 mid-phrase lands what showed AND records invalidKey on the store",
              { $0.answer(.failed(.invalidKey)) }, expect: .heard("The login"),
              expectState: { $0 == .invalidKey })
    brokenOff("a 413 maxDuration error after words lands what showed without pausing the key",
              { $0.answer(.failed(.maxDuration)) }, expect: .heard("The login"),
              expectState: { $0 == .ready })
    brokenOff("one it finishes at its limit lands its last words",
              { $0.answer(.finished("The login button")) }, expect: .heard("The login button"))

    // Hard 30-second (960,000 byte) sample cap enforced in SpokenLabelSession.heard (V09).
    let cappedRig = SpokenLabelRig()
    let capped = SpokenLabelSession(shapeID: UUID(), services: cappedRig.services)
    capped.start()
    // Send 32 seconds worth of audio in 4-second chunks (well past 960,000 bytes).
    for _ in 0..<8 {
        cappedRig.microphone?.say(level: 0.8, seconds: 4.0, sample: 2)
    }
    check(capped.phase == .transcribing && (cappedRig.stream?.audio.count ?? 0) == SpokenLabelSession.maxAudioBytes,
          "V09: SpokenLabelSession enforces hard 30 s (960,000 byte) PCM cap and never sends past it")
    capped.cancel()

    // A stream that goes quiet once the audio ended.
    SpokenLabelSession.quietTimeout = 0.4
    let hung = SpokenLabelRig()
    let waiting = SpokenLabelSession(shapeID: UUID(), services: hung.services)
    var hungOutcome: SpokenLabelSession.Outcome?
    waiting.onEnd = { hungOutcome = $0 }
    waiting.start()
    hung.microphone?.say(level: 0.8)
    hung.stream?.answer(.words("Click"))
    waiting.finish()
    _ = spokenLabelWait { hung.stream?.finished == true }
    spokenLabelSpin(0.25)
    hung.stream?.answer(.words("Click Save"))
    spokenLabelSpin(0.25)
    check(hungOutcome == nil && waiting.phase == .transcribing, "words still coming after the audio ended keep the label waiting")
    check(spokenLabelWait(2) { hungOutcome != nil } && hungOutcome == .heard("Click Save") && hung.stream?.cancelled == true,
          "a stream that then goes quiet lands what showed")
    let mute = SpokenLabelRig()
    let unanswered = SpokenLabelSession(shapeID: UUID(), services: mute.services)
    var muteOutcome: SpokenLabelSession.Outcome?
    unanswered.onEnd = { muteOutcome = $0 }
    unanswered.start()
    mute.microphone?.say(level: 0.8)
    unanswered.finish()
    check(spokenLabelWait(2) { muteOutcome != nil } && muteOutcome == .failed(.notHeard), "and with nothing shown, says it wasn't heard")

    // Cancelled, moved on, and a microphone that won't start.
    let cancelling = SpokenLabelRig()
    let cancelled = SpokenLabelSession(shapeID: UUID(), services: cancelling.services)
    var cancelledOutcome: SpokenLabelSession.Outcome?
    cancelled.onEnd = { cancelledOutcome = $0 }
    cancelled.start()
    cancelled.cancel()
    check(cancelledOutcome == .cancelled && cancelling.microphone?.running == false && cancelling.stream?.cancelled == true, "✕ drops the label")
    let moving = SpokenLabelRig()
    let unspoken = SpokenLabelSession(shapeID: UUID(), services: moving.services)
    var unspokenOutcome: SpokenLabelSession.Outcome?
    unspoken.onEnd = { unspokenOutcome = $0 }
    unspoken.start()
    unspoken.moveOn()
    let spoken = SpokenLabelSession(shapeID: UUID(), services: moving.services)
    spoken.start()
    moving.microphone?.say(level: 0.8)
    moving.microphone?.say(level: 0.8)
    spoken.moveOn()
    check(unspokenOutcome == .cancelled && spoken.phase == .transcribing, "moving on keeps a label that heard speech and drops one that didn't")
    spoken.cancel()
    let broken = SpokenLabelRig()
    broken.microphoneFails = true
    let deaf = SpokenLabelSession(shapeID: UUID(), services: broken.services)
    var deafOutcome: SpokenLabelSession.Outcome?
    deaf.onEnd = { deafOutcome = $0 }
    deaf.start()
    check(deafOutcome == .failed(.microphoneUnavailable) && broken.streams.isEmpty, "a microphone that won't start ends the label before any stream")

    // Traditional Chinese conversion + transcribeTimeout.
    let traditional = SpokenLabelRig()
    traditional.script = { SonioxConfig.inScript($0, traditional: true) }
    let previousTimeout = SpokenLabelSession.transcribeTimeout
    SpokenLabelSession.transcribeTimeout = 0.2
    defer { SpokenLabelSession.transcribeTimeout = previousTimeout }
    let slow = SpokenLabelSession(shapeID: UUID(), services: traditional.services)
    var slowOutcome: SpokenLabelSession.Outcome?
    slow.onEnd = { slowOutcome = $0 }
    slow.start()
    traditional.microphone?.say(level: 0.8)
    traditional.stream?.answer(.words("这个按钮"))
    slow.finish()
    check(slow.words == "這個按鈕" && spokenLabelWait { slowOutcome != nil } && slowOutcome == .heard("這個按鈕"),
          "words come in the Mac's script, and those that showed land when the last ones don't come")
}

private func spokenLabelEndpointChecks() {
    var stop = SpokenLabelAutoStop()
    _ = stop.ingest(level: 0.8, seconds: 0.5)
    _ = stop.ingest(level: 0.05, seconds: 0.5)
    stop.recognizedWords()
    check(stop.silence == 0 && stop.quiet == 0.5, "words coming back start the pause over, but not the quiet since the speech")

    let rig = SpokenLabelRig()
    let session = SpokenLabelSession(shapeID: UUID(), services: rig.services)
    var outcome: SpokenLabelSession.Outcome?
    session.onEnd = { outcome = $0 }
    session.start()
    let microphone = rig.microphone!
    for _ in 0..<2 { microphone.say(level: 0.8) }
    rig.stream?.answer(.words("Click here"))
    for _ in 0..<3 { microphone.say(level: 0.05) }
    rig.stream?.answer(.endpoint("Click here", heard: 1.2))
    microphone.say(level: 0.05, seconds: 0.05)
    check(outcome == nil && session.phase == .listening && microphone.running, "an end Soniox hears 0.8 s into a pause to think doesn't end the label")
    microphone.say(level: 0.8)
    rig.stream?.answer(.words("Click here then save"))
    microphone.say(level: 0.8)
    for _ in 0..<2 { microphone.say(level: 0.05) }
    rig.stream?.answer(.endpoint("Click here then save", heard: 2.2))
    check(outcome == nil, "nor does the end of the rest before a second of quiet")
    for _ in 0..<2 { microphone.say(level: 0.05) }
    check(outcome == .heard("Click here then save") && !microphone.running && rig.stream?.cancelled == true && rig.stream?.finished == false,
          "a second of quiet after it lands the whole label, without the app's pause or a finalize")

    let lagging = SpokenLabelRig()
    let slow = SpokenLabelSession(shapeID: UUID(), services: lagging.services)
    var slowOutcome: SpokenLabelSession.Outcome?
    slow.onEnd = { slowOutcome = $0 }
    slow.start()
    lagging.microphone?.say(level: 0.8)
    lagging.stream?.answer(.words("Export"))
    for _ in 0..<4 { lagging.microphone?.say(level: 0.05) }
    check(slowOutcome == nil, "a second of quiet alone doesn't end the label")
    lagging.stream?.answer(.endpoint("Export", heard: 1.2))
    check(slowOutcome == .heard("Export"), "an end Soniox hears after it lands the label at once")

    let finishing = SpokenLabelRig()
    let stopped = SpokenLabelSession(shapeID: UUID(), services: finishing.services)
    var stoppedOutcome: SpokenLabelSession.Outcome?
    stopped.onEnd = { stoppedOutcome = $0 }
    stopped.start()
    finishing.microphone?.say(level: 0.8)
    finishing.stream?.answer(.words("Save"))
    stopped.finish()
    _ = spokenLabelWait { finishing.stream?.finished == true }
    finishing.stream?.answer(.endpoint("Save", heard: 0.5))
    check(stoppedOutcome == .heard("Save"), "once the audio has ended, Soniox's end lands the label without waiting for the finalize")

    let behind = SpokenLabelRig()
    let catching = SpokenLabelSession(shapeID: UUID(), services: behind.services)
    var catchingOutcome: SpokenLabelSession.Outcome?
    catching.onEnd = { catchingOutcome = $0 }
    catching.start()
    for level in [0.8, 0.05, 0.05, 0.8, 0.05, 0.05, 0.05, 0.05] { behind.microphone?.say(level: level) }
    behind.stream?.answer(.words("Click here"))
    behind.stream?.answer(.endpoint("Click here", heard: 0.6))
    check(catchingOutcome == nil && catching.phase == .listening,
          "an end Soniox hears before it has heard all the speech doesn't end the label")
    behind.stream?.answer(.words("Click here then save"))
    behind.stream?.answer(.endpoint("Click here then save", heard: 2))
    check(catchingOutcome == .heard("Click here then save"), "its end once it has heard it all lands the whole label")
}

/// Soniox hears audio only once this Mac detects speech; silence sends nothing.
private func spokenLabelSpeechWaitChecks() {
    func pieces(_ samples: (UInt8, TimeInterval)...) -> Data {
        samples.reduce(Data()) { $0 + Data(repeating: $1.0, count: Int($1.1 * Double(SonioxConfig.sampleRate)) * 2) }
    }
    let rig = SpokenLabelRig()
    let session = SpokenLabelSession(shapeID: UUID(), services: rig.services)
    session.start()
    let microphone = rig.microphone!
    microphone.say(level: 0.05, sample: 1)
    check(rig.stream?.config != nil && rig.stream?.audio.isEmpty == true,
          "a stream opened as its shape is done gets its config, but no audio before speech")
    microphone.say(level: 0.05, sample: 2)
    microphone.say(level: 0.8, sample: 3)
    check(rig.stream?.audio == pieces((1, 0.25), (2, 0.25), (3, 0.25)), "speech sends it everything from the first piece, in order")
    session.cancel()

    let early = SpokenLabelRig()
    let stopped = SpokenLabelSession(shapeID: UUID(), services: early.services)
    var stoppedOutcome: SpokenLabelSession.Outcome?
    stopped.onEnd = { stoppedOutcome = $0 }
    stopped.start()
    early.microphone?.say(level: 0.05)
    stopped.finish()
    check(stoppedOutcome == .empty && early.stream?.audio.isEmpty == true && early.stream?.cancelled == true,
          "finishing a label before any speech ends it without one at once, sending nothing")
}

/// First-use tip copy matches the active engine (on-device vs Soniox) and fits dynamically in every language.
private func spokenLabelTipTextChecks() {
    func height(_ text: String) -> CGFloat {
        let label = makeLabel(text, size: 12, lines: 0)
        label.preferredMaxLayoutWidth = SpokenLabelTipView.width - 28
        return label.fittingSize.height
    }
    for code in ["en", "zh-Hans", "zh-Hant", "ja"] {
        withLanguage(code) {
            let localText = SpokenLabelTipView.detail(usesCloud: false)
            let cloudText = SpokenLabelTipView.detail(usesCloud: true)
            check(!localText.contains("Soniox") && cloudText.contains("Soniox"),
                  "\(code): on-device tip omits Soniox while cloud tip mentions Soniox")
            check(SpokenLabelTipView.size(for: localText).height >= height(localText) + 60
                  && SpokenLabelTipView.size(for: cloudText).height >= height(cloudText) + 60,
                  "\(code): SpokenLabelTipView.size(for:) dynamically fits both on-device and Soniox tips")
        }
    }
}

private func spokenLabelLocalChecks() {
    // No key: goes straight to on-device recognition, no cloud stream, no error.
    let noKey = SpokenLabelRig(savedKey: nil)
    noKey.local = FakeLocalSpeech()
    let direct = SpokenLabelSession(shapeID: UUID(), services: noKey.services)
    var directOutcome: SpokenLabelSession.Outcome?
    direct.onEnd = { directOutcome = $0 }
    direct.start()
    noKey.microphone?.say(level: 0.8, sample: 2)
    check(direct.isLocal && noKey.streams.isEmpty && noKey.local?.streams.count == 1
          && noKey.local?.stream?.audio == Data(repeating: 2, count: 8000),
          "with no key, spoken labels go straight to on-device recognition with no network call and no error")
    noKey.local?.stream?.answer(.finished("Direct local"))
    check(directOutcome == .heard("Direct local"), "and on-device words land as the label")

    // V03: first shape drawn while local availability is still .checking buffers audio and replays once .available resolves.
    let checkingRig = SpokenLabelRig(savedKey: nil)
    let delayedLocal = FakeLocalSpeech()
    delayedLocal.availability = .checking
    checkingRig.local = delayedLocal
    let firstShape = SpokenLabelSession(shapeID: UUID(), services: checkingRig.services)
    var firstOutcome: SpokenLabelSession.Outcome?
    firstShape.onEnd = { firstOutcome = $0 }
    firstShape.start()
    checkingRig.microphone?.say(level: 0.8, sample: 7)
    check(firstShape.phase == .listening && firstOutcome == nil && delayedLocal.streams.isEmpty,
          "V03: while on-device model lookup is checking, the microphone still captures audio instead of failing silently")
    delayedLocal.resolve(to: .available)
    check(firstShape.isLocal && delayedLocal.stream?.audio == Data(repeating: 7, count: 8000),
          "V03: once lookup resolves to available, buffered audio is replayed to on-device recognition")
    delayedLocal.stream?.answer(.finished("Caught first word"))
    check(firstOutcome == .heard("Caught first word"), "V03: the first shape's spoken label lands cleanly")

    // V03: if lookup resolves to .modelNotInstalled (or .requiresMacOS26), the user gets a clear failure note.
    for missingState: LocalSpeechAvailability in [.modelNotInstalled, .requiresMacOS26] {
        let unavailableRig = SpokenLabelRig(savedKey: nil)
        let missingLocal = FakeLocalSpeech()
        missingLocal.availability = .checking
        unavailableRig.local = missingLocal
        let session = SpokenLabelSession(shapeID: UUID(), services: unavailableRig.services)
        var outcome: SpokenLabelSession.Outcome?
        session.onEnd = { outcome = $0 }
        session.start()
        missingLocal.resolve(to: missingState)
        check(outcome == .failed(.onDeviceUnavailable(missingState)),
              "V03: lookup resolving to \(missingState) ends with actionable onDeviceUnavailable")
    }

    // Cloud drops mid-phrase: replayed to local from the first word, and offline recovery resumes cloud.
    let dropping = SpokenLabelRig()
    dropping.local = FakeLocalSpeech()
    let dropped = SpokenLabelSession(shapeID: UUID(), services: dropping.services)
    var droppedOutcome: SpokenLabelSession.Outcome?
    dropped.onEnd = { droppedOutcome = $0 }
    dropped.start()
    dropping.microphone?.say(level: 0.8, sample: 5)
    dropping.stream?.answer(.words("Tap the"))
    dropping.stream?.answer(.failed(.connection))
    let replay = dropping.local?.stream
    check(replay?.audio == dropping.stream?.audio && replay?.audio.isEmpty == false && dropped.phase == .listening
          && dropped.words == "Tap the" && dropping.microphone?.running == true,
          "a connection lost mid-phrase replays all captured audio to on-device recognition")
    replay?.answer(.finished("Tap the blue button"))
    check(droppedOutcome == .heard("Tap the blue button"), "and lands the whole phrase")
    dropping.keyStore.networkChanged(available: false)
    dropping.keyStore.networkChanged(available: true)
    let resumed = SpokenLabelSession(shapeID: UUID(), services: dropping.services)
    resumed.start()
    check(!resumed.isLocal && dropping.streams.count == 2, "once network is back, the next label uses Soniox again")
    resumed.cancel()

    // While cloud is paused (e.g. 429), shapes go straight to on-device recognition without opening a cloud stream.
    let resting = SpokenLabelRig()
    resting.local = FakeLocalSpeech()
    resting.keyStore.recordFailure(.rateLimited, for: resting.keyStore.generation)
    let rested = SpokenLabelSession(shapeID: UUID(), services: resting.services)
    rested.start()
    check(rested.isLocal && resting.local?.streams.count == 1 && resting.streams.isEmpty,
          "while cloud is paused, a label goes straight to on-device recognition")
    rested.cancel()

    // Cloud silent after finish -> networkGrace hands off to on-device recognition.
    SpokenLabelSession.networkGrace = 0.2
    let stalled = SpokenLabelRig()
    stalled.local = FakeLocalSpeech()
    let slow = SpokenLabelSession(shapeID: UUID(), services: stalled.services)
    var slowOutcome: SpokenLabelSession.Outcome?
    slow.onEnd = { slowOutcome = $0 }
    slow.start()
    stalled.microphone?.say(level: 0.8, sample: 6)
    slow.finish()
    check(spokenLabelWait(2) { stalled.local?.stream?.finished == true } && slow.isLocal
          && stalled.local?.stream?.audio == Data(repeating: 6, count: 8000),
          "if cloud doesn't answer after finish, on-device recognition takes over with the full audio")
    stalled.local?.stream?.answer(.finished("Export"))
    check(slowOutcome == .heard("Export"), "and its words land")

    // On-device recognizer failing reports notHeard.
    let failingLocal = SpokenLabelRig(savedKey: nil)
    failingLocal.local = FakeLocalSpeech()
    let broken = SpokenLabelSession(shapeID: UUID(), services: failingLocal.services)
    var brokenOutcome: SpokenLabelSession.Outcome?
    broken.onEnd = { brokenOutcome = $0 }
    broken.start()
    failingLocal.microphone?.say(level: 0.8)
    failingLocal.local?.stream?.answer(.failed(.refused(nil)))
    check(brokenOutcome == .failed(.notHeard) && failingLocal.microphone?.running == false,
          "on-device recognizer failing reports notHeard")
}

// MARK: - V04: LocalSpeechStream converter & collector lifecycle

private func localSpeechStreamChecks() {
    guard #available(macOS 26.0, *) else { return }
    let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let other = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    // Same format needs no converter; differing format with nil converter throws instead of feeding source format!
    do {
        let sameConverter = try LocalSpeechStream.converter(from: source, to: source) { _, _ in nil }
        check(sameConverter == nil, "V04: matching formats require no converter")
    } catch {
        check(false, "V04: matching formats should not throw (\(error))")
    }
    var missingConverterThrew = false
    do {
        _ = try LocalSpeechStream.converter(from: source, to: other) { _, _ in nil }
    } catch {
        missingConverterThrew = true
    }
    check(missingConverterThrew, "V04: missing AVAudioConverter throws instead of feeding the wrong audio format")

    // prepareBuffer converts when converter is present and never passes source buffer through as wrong format.
    let pcm = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 160)!
    pcm.frameLength = 160
    check(LocalSpeechStream.prepareBuffer(pcm, converter: nil, target: source) === pcm,
          "V04: prepareBuffer passes buffer through unchanged when formats already match")
    if let realConverter = try? LocalSpeechStream.converter(from: source, to: other) {
        let converted = LocalSpeechStream.prepareBuffer(pcm, converter: realConverter, target: other)
        check(converted?.format == other, "V04: prepareBuffer returns audio in the analyzer's target format")
    }

    // runWithCollector cancels and awaits collector + cancels analyzer when feedAndFinalize throws.
    final class LifecycleProbe: @unchecked Sendable {
        let lock = NSLock()
        var finished = false
        var collectorCancelled = false
        var collectorExited = false
        var analyzerCancelled = false
        var caughtFailure = false
        func update(_ body: (LifecycleProbe) -> Void) { lock.withLock { body(self) } }
    }
    let probe = LifecycleProbe()
    Task {
        let collector = Task<String, Error> {
            defer { probe.update { $0.collectorExited = true } }
            do {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return "never"
            } catch {
                let cancelled = Task.isCancelled
                probe.update { $0.collectorCancelled = cancelled }
                throw error
            }
        }
        do {
            _ = try await LocalSpeechStream.runWithCollector(
                collector: collector,
                finishFeed: {},
                cancelAnalyzer: { probe.update { $0.analyzerCancelled = true } },
                feedAndFinalize: { throw CaptionError.unavailable }
            )
        } catch {
            probe.update { $0.caughtFailure = true }
        }
        DispatchQueue.main.async { probe.update { $0.finished = true } }
    }
    check(spokenLabelWait(2) { probe.lock.withLock { probe.finished } }
          && probe.lock.withLock { probe.caughtFailure && probe.collectorCancelled && probe.collectorExited && probe.analyzerCancelled },
          "V04: runWithCollector cancels and awaits the collector task and cancels the analyzer on finalization error")
}

// MARK: - Controller

private final class FakeLabelCanvas: NSView, SpokenLabelCanvas {
    var onShapeFinished: ((AnnotationItem) -> Void)?
    var annotations: [AnnotationItem] = []
    var spokenLabelAnnotations: [AnnotationItem] { annotations }
    var spokenLabelArea: CGRect { bounds }
    func spokenLabelViewRect(_ rect: CGRect) -> CGRect { rect }
    var textStyle: TextStyle = .white
    var isEditingText = false
    private(set) var added: [AnnotationItem] = []
    func addSpokenLabel(_ item: AnnotationItem) {
        annotations.append(item)
        added.append(item)
    }

    @discardableResult
    func draw(_ item: AnnotationItem) -> AnnotationItem {
        annotations.append(item)
        onShapeFinished?(item)
        return item
    }
}

private var spokenLabelSuites: [String] = []

private func freshSpokenLabelSettings() -> AppSettings {
    let suite = "ENShotTests-spoken-labels-" + UUID().uuidString
    spokenLabelSuites.append(suite)
    return AppSettings(defaults: UserDefaults(suiteName: suite)!)
}

private func nextStream(_ rig: SpokenLabelRig, after count: Int) -> FakeSpeechStream? {
    spokenLabelWait { rig.streams.count > count } ? rig.stream : nil
}

private func arrowShape(_ y: CGFloat = 300) -> AnnotationItem {
    AnnotationItem(tool: .arrow, color: Theme.annotationBlue, size: .medium, startPoint: NSPoint(x: 200, y: y), endPoint: NSPoint(x: 400, y: y))
}

private func keyDown(_ code: UInt16, characters: String) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
}

private func mouseDownEvent() -> NSEvent {
    NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: -500, y: -500), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: 1, pressure: 1)!
}

private func spokenLabelControllerChecks() {
    // A shape, speech, a pause: the label lands beside the shape.
    let rig = SpokenLabelRig()
    let canvas = FakeLabelCanvas(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let settings = freshSpokenLabelSettings()
    let controller = SpokenLabelController(canvas: canvas, settings: settings, services: rig.services)
    spokenLabelSpin(0.02)
    check(controller.availability == .on && rig.streams.isEmpty, "opening a canvas opens no stream")
    let shape = canvas.draw(arrowShape())
    let anchor = shape.spokenLabelAnchor!
    check(rig.microphone?.running == true && controller.sessions.count == 1 && rig.streams.count == 1,
          "a finished arrow listens for its label and opens its stream")
    let overlay = controller.overlay
    let capsule = overlay?.capsules.first
    check(overlay?.superview === canvas && capsule?.frame == Controls.frame(anchor: anchor, words: nil, within: canvas.bounds)
          && overlay?.pills.map(\.text) == [L("Speak to label it, or keep drawing to skip")], "the capsule sits where the label will go, with the guide beside it")
    check(overlay?.hitTest(NSPoint(x: 700, y: 50)) == nil && overlay?.hitTest(NSPoint(x: capsule!.frame.midX, y: capsule!.frame.midY)) != nil,
          "only the capsule takes clicks over the canvas")
    rig.microphone?.say(level: 0.8)
    rig.stream?.answer(.words("Bug is here"))
    check(overlay?.previews.first?.text == "Bug is here" && overlay?.pills.isEmpty == true, "the words heard so far show where they'll land, and the guide goes")
    for _ in 0..<5 { rig.microphone?.say(level: 0.05) }
    check(capsule?.isTranscribing == true && capsule?.frame == Controls.finishingFrame(around: Controls.frame(anchor: anchor,
          words: CGRect(origin: overlay!.previews[0].startPoint, size: overlay!.previews[0].textSize), within: canvas.bounds)),
          "after the pause the capsule draws in to the finishing pill beside the words")
    _ = spokenLabelWait { rig.stream?.finished == true }
    rig.stream?.answer(.finished("Bug is here"))
    let label = canvas.added.first
    check(canvas.added.count == 1 && label?.text == "Bug is here" && label?.tool == .text && label?.textStyle == .white && label?.size == .medium
          && label?.color.isEqual(Theme.annotationBlue.withAlphaComponent(1)) == true
          && label?.startPoint == Placement.origin(for: label!.textSize, anchor: anchor, within: canvas.bounds), "the label lands beside the arrow as its text")
    check(controller.overlay == nil && controller.sessions.isEmpty, "then nothing is left over the canvas")

    // What doesn't listen.
    let before = rig.microphones.count
    canvas.draw(AnnotationItem(tool: .highlighter, color: Theme.annotationYellow, size: .medium, points: [NSPoint(x: 10, y: 10), NSPoint(x: 90, y: 10)]))
    canvas.draw(AnnotationItem(tool: .text, color: Theme.annotationRed, size: .medium, startPoint: NSPoint(x: 10, y: 10), text: "Hi"))
    canvas.draw(AnnotationItem(tool: .mosaic, color: Theme.annotationRed, size: .medium, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 90, y: 90)))
    canvas.isEditingText = true
    canvas.draw(arrowShape(100))
    canvas.isEditingText = false
    check(rig.microphones.count == before && controller.sessions.isEmpty,
          "highlighters, text and mosaics don't listen, nor shapes finished while text is typed")

    // V09: Removing or replacing the key immediately cancels in-flight cloud streams (BOTH listening and transcribing),
    // drops late callbacks, and stops all sends.
    for action in ["remove", "replace"] {
        let liveRig = SpokenLabelRig()
        let liveCanvas = FakeLabelCanvas(frame: canvas.frame)
        let liveController = SpokenLabelController(canvas: liveCanvas, settings: settings, services: liveRig.services)
        defer { liveController.end() }
        // First shape moves to transcribing; second shape is listening.
        liveCanvas.draw(arrowShape(120))
        let firstMic = liveRig.microphone!
        let firstStream = liveRig.stream!
        firstMic.say(level: 0.8)
        firstMic.say(level: 0.8)
        liveCanvas.draw(arrowShape(240))
        let secondMic = liveRig.microphone!
        let secondStream = liveRig.stream!
        check(liveController.sessions.count == 2 && liveController.sessions[0].phase == .transcribing && liveController.sessions[1].phase == .listening,
              "V09 (\(action)): open canvas has both transcribing and listening cloud sessions")
        let bytesBefore1 = firstStream.audio.count, bytesBefore2 = secondStream.audio.count
        if action == "remove" {
            _ = removeKey(liveRig.keyStore)
        } else {
            _ = saveKey(liveRig.keyStore, "snx_replacement_key")
        }
        check(spokenLabelWait { liveController.sessions.isEmpty }
              && firstStream.cancelled && secondStream.cancelled && !firstMic.running && !secondMic.running,
              "V09 (\(action)): key change immediately cancels both listening and transcribing cloud streams")
        // Late callbacks and late audio after cancellation must be ignored and send nothing more.
        firstMic.say(level: 0.8)
        secondMic.say(level: 0.8)
        firstStream.answer(.finished("Late words 1"))
        secondStream.answer(.finished("Late words 2"))
        check(liveCanvas.added.isEmpty && firstStream.audio.count == bytesBefore1 && secondStream.audio.count == bytesBefore2,
              "V09 (\(action)): late callbacks after cancellation add no label and send no more audio")
    }

    // V09: Turning speaksAfterEachShape off immediately cancels both listening and transcribing streams.
    let offRig = SpokenLabelRig()
    let offSettings = freshSpokenLabelSettings()
    let offCanvas = FakeLabelCanvas(frame: canvas.frame)
    let offController = SpokenLabelController(canvas: offCanvas, settings: offSettings, services: offRig.services)
    defer { offController.end() }
    offCanvas.draw(arrowShape(120))
    offRig.microphone?.say(level: 0.8)
    offRig.microphone?.say(level: 0.8)
    let transcribingStream = offRig.stream!
    offCanvas.draw(arrowShape(240))
    let listeningStream = offRig.stream!
    offSettings.speaksAfterEachShape = false
    check(spokenLabelWait { offController.sessions.isEmpty } && transcribingStream.cancelled && listeningStream.cancelled,
          "V09: switching speaksAfterEachShape off cancels both listening and transcribing streams immediately")
    transcribingStream.answer(.finished("Should not land"))
    listeningStream.answer(.finished("Should not land"))
    check(offCanvas.added.isEmpty, "V09: late callbacks after switching labels off are dropped")

    // The guide shows on at most 3 canvases until a label lands.
    let secondCanvas = FakeLabelCanvas(frame: canvas.frame)
    let second = SpokenLabelController(canvas: secondCanvas, settings: settings, services: rig.services)
    secondCanvas.draw(arrowShape())
    check(second.overlay?.pills.isEmpty == true && second.sessions.count == 1, "after a label landed the guide doesn't show again")
    second.end()
    check(second.sessions.isEmpty && second.overlay == nil && rig.microphone?.running == false, "closing the canvas drops its labels")
    let guideSettings = freshSpokenLabelSettings()
    let guided = (0..<4).map { _ -> Bool in
        let guideCanvas = FakeLabelCanvas(frame: canvas.frame)
        let guiding = SpokenLabelController(canvas: guideCanvas, settings: guideSettings, services: rig.services)
        defer { guiding.end() }
        guideCanvas.draw(arrowShape())
        guideCanvas.draw(arrowShape(150))
        return guiding.overlay?.pills.map(\.text) == [L("Speak to label it, or keep drawing to skip")]
    }
    check(guided == [true, true, true, false], "the guide shows on the first three canvases, for each of their labels")

    // Pen mark rests before listening.
    let penCanvas = FakeLabelCanvas(frame: canvas.frame)
    let pen = SpokenLabelController(canvas: penCanvas, settings: settings, services: rig.services)
    let stroke = AnnotationItem(tool: .brush, color: Theme.annotationRed, size: .medium, points: [NSPoint(x: 100, y: 100), NSPoint(x: 200, y: 140)])
    let pens = rig.microphones.count
    penCanvas.draw(stroke)
    spokenLabelSpin(0.3)
    let waited = rig.microphones.count == pens
    _ = pen.handle(mouseDownEvent())
    spokenLabelSpin(0.4)
    let skipped = rig.microphones.count == pens
    penCanvas.draw(stroke.translated(x: 0, y: 50))
    check(waited && skipped && spokenLabelWait(2) { rig.microphones.count == pens + 1 }, "a pen mark listens once the pen rests, and a new stroke skips the wait")
    pen.end()

    // Esc, moving on, undo, and export deferral.
    let escCanvas = FakeLabelCanvas(frame: canvas.frame)
    let esc = SpokenLabelController(canvas: escCanvas, settings: settings, services: rig.services)
    escCanvas.draw(arrowShape())
    check(esc.handle(keyDown(53, characters: "\u{1b}")) && esc.sessions.isEmpty && rig.microphone?.running == false, "Esc drops the label in progress")
    check(!esc.handle(keyDown(53, characters: "\u{1b}")), "with no label, Esc is the editor's")
    escCanvas.draw(arrowShape())
    let unspokenMic = rig.microphone
    escCanvas.draw(arrowShape(150))
    check(unspokenMic?.running == false && esc.sessions.count == 1 && rig.microphone?.running == true, "the next shape drops a label nothing was said for, and listens itself")
    rig.microphone?.say(level: 0.8)
    rig.microphone?.say(level: 0.8)
    check(!esc.handle(keyDown(0, characters: "a")) && esc.sessions.first?.phase == .transcribing, "typing keeps a label that heard speech")
    escCanvas.isEditingText = true
    check(!esc.handle(keyDown(53, characters: "\u{1b}")) && esc.sessions.count == 1, "while text is typed, Esc is the text's")
    escCanvas.isEditingText = false
    check(esc.handle(keyDown(53, characters: "\u{1b}")) && esc.sessions.isEmpty, "Esc drops a label still being transcribed")

    let undoCanvas = FakeLabelCanvas(frame: canvas.frame)
    let undo = SpokenLabelController(canvas: undoCanvas, settings: settings, services: rig.services)
    let undoStreams = rig.streams.count
    undoCanvas.draw(arrowShape())
    let undoStream = nextStream(rig, after: undoStreams)
    rig.microphone?.say(level: 0.8)
    rig.microphone?.say(level: 0.8)
    undo.sessions.first?.finish()
    undoCanvas.annotations.removeAll()
    undoStream?.answer(.finished("Gone"))
    check(undoCanvas.added.isEmpty && undo.sessions.isEmpty, "a label whose shape was undone isn't added")

    let exportCanvas = FakeLabelCanvas(frame: canvas.frame)
    let exporting = SpokenLabelController(canvas: exportCanvas, settings: settings, services: rig.services)
    var exported: [Int] = []
    check(!exporting.deferUntilLabelsLand { exported.append(0) }, "with no label coming, export goes at once")
    let exportStreams = rig.streams.count
    exportCanvas.draw(arrowShape())
    let exportStream = nextStream(rig, after: exportStreams)
    rig.microphone?.say(level: 0.8)
    rig.microphone?.say(level: 0.8)
    check(exporting.deferUntilLabelsLand { exported.append(exportCanvas.added.count) } && exported.isEmpty && exporting.isTranscribing,
          "export finishes a label still listening and waits for it")
    _ = spokenLabelWait { exportStream?.finished == true }
    exportStream?.answer(.finished("Ship it"))
    check(spokenLabelWait { !exported.isEmpty } && exported == [1], "export goes once the label has landed, with it")
    let twiceStreams = rig.streams.count
    exportCanvas.draw(arrowShape(220))
    let twiceStream = nextStream(rig, after: twiceStreams)
    rig.microphone?.say(level: 0.8)
    rig.microphone?.say(level: 0.8)
    var held: [String] = []
    check(exporting.deferUntilLabelsLand { held.append("Copy Link") } && exporting.deferUntilLabelsLand { held.append("Copy") } && held.isEmpty,
          "a second export while a label transcribes waits with the first")
    _ = spokenLabelWait { twiceStream?.finished == true }
    twiceStream?.answer(.finished("Twice"))
    _ = spokenLabelWait { held.count == 2 }
    spokenLabelSpin(0.1)
    check(held == ["Copy Link", "Copy"], "then each goes once, in order")
    SpokenLabelController.exportWait = 0.2
    let slowStreams = rig.streams.count
    exportCanvas.draw(arrowShape(150))
    _ = nextStream(rig, after: slowStreams)
    rig.microphone?.say(level: 0.8)
    rig.microphone?.say(level: 0.8)
    var late = false
    check(exporting.deferUntilLabelsLand { late = true } && spokenLabelWait(2) { late } && exporting.isTranscribing, "export waits only so long for a slow label")
    exporting.end()

    // No key + no on-device recognition: no silent dead end; says why once on first shape.
    let noEngine = SpokenLabelRig(savedKey: nil)
    let missingLocal = FakeLocalSpeech()
    missingLocal.availability = .modelNotInstalled
    noEngine.local = missingLocal
    let deadEndCanvas = FakeLabelCanvas(frame: canvas.frame)
    let deadEnd = SpokenLabelController(canvas: deadEndCanvas, settings: settings, services: noEngine.services)
    deadEndCanvas.draw(arrowShape())
    let firstNote = deadEnd.overlay?.pills.first
    check(firstNote?.text == SpokenLabelFailure.onDeviceUnavailable(.modelNotInstalled).message && noEngine.microphones.isEmpty,
          "with no key and no on-device model, the first shape explains what is needed once")
    deadEndCanvas.draw(arrowShape(150))
    check(deadEnd.overlay?.pills.first == firstNote && noEngine.microphones.isEmpty,
          "and does not repeat the unavailability note on every shape")
    deadEnd.end()

    // 401 invalid API key: note points to Settings, pauses next shapes until key changes, and immediately works when new key is saved.
    let badKeyRig = SpokenLabelRig()
    let badKeyCanvas = FakeLabelCanvas(frame: canvas.frame)
    let badKeyController = SpokenLabelController(canvas: badKeyCanvas, settings: settings, services: badKeyRig.services)
    badKeyCanvas.draw(arrowShape())
    badKeyRig.stream?.answer(.failed(.invalidKey))
    check(badKeyController.sessions.isEmpty && badKeyController.overlay?.pills.map(\.text) == [SpokenLabelFailure.invalidAPIKey.message]
          && badKeyRig.keyStore.state == .invalidKey,
          "401 shows the Settings note and pauses shapes")
    let micsAfter401 = badKeyRig.microphones.count
    badKeyCanvas.draw(arrowShape(150))
    check(badKeyRig.microphones.count == micsAfter401, "while paused for 401, further shapes don't listen")
    _ = saveKey(badKeyRig.keyStore, "snx_fixed_key")
    badKeyCanvas.draw(arrowShape(220))
    check(badKeyRig.microphones.count == micsAfter401 + 1 && badKeyController.sessions.count == 1,
          "saving a new key takes effect immediately in already-open windows")
    badKeyController.end()

    // With this Mac's recognizer, shapes listen through a cloud pause (e.g. 429).
    let fallback = SpokenLabelRig()
    fallback.local = FakeLocalSpeech()
    fallback.keyStore.recordFailure(.rateLimited, for: fallback.keyStore.generation)
    let localCanvas = FakeLabelCanvas(frame: canvas.frame)
    let localLabels = SpokenLabelController(canvas: localCanvas, settings: settings, services: fallback.services)
    check(fallback.local?.looked == 1, "a canvas looks for this Mac's recognizer as it opens")
    localCanvas.draw(arrowShape())
    check(localLabels.sessions.first?.isLocal == true && fallback.streams.isEmpty && localLabels.overlay?.capsules.count == 1,
          "while cloud is paused, shapes listen with this Mac's recognizer")
    fallback.microphone?.say(level: 0.8)
    fallback.local?.stream?.answer(.finished("Local words"))
    check(localCanvas.added.map(\.text) == ["Local words"] && localLabels.overlay == nil, "and its words land as the label")
    localLabels.end()

    // Setting, microphone toggle, and tip.
    let switching = SpokenLabelRig()
    let switchSettings = freshSpokenLabelSettings()
    let switchCanvas = FakeLabelCanvas(frame: canvas.frame)
    let switcher = SpokenLabelController(canvas: switchCanvas, settings: switchSettings, services: switching.services)
    check(switcher.toggleButton.availability == .on && switcher.toggleButton.button.symbolName == "mic.fill", "the toolbar's mic shows labels on")
    var reported: [SpokenLabelAvailability] = []
    switcher.onAvailabilityChange = { reported.append($0) }
    switchSettings.speaksAfterEachShape = false
    check(spokenLabelWait { switcher.toggleButton.availability == .off } && switcher.toggleButton.button.symbolName == "mic.slash" && reported.last == .off,
          "and follows the setting, as does a switch of the canvas's own")
    switchCanvas.draw(arrowShape())
    check(switching.microphones.isEmpty, "with the setting off, shapes don't listen")
    switchSettings.speaksAfterEachShape = true
    switching.status = .denied
    NotificationCenter.default.post(name: .permissionsChanged, object: nil)
    switchCanvas.draw(arrowShape(150))
    check(switching.microphones.isEmpty && spokenLabelWait { switcher.toggleButton.availability == .microphoneDenied } && switcher.overlay == nil,
          "with the microphone off in System Settings, shapes don't listen and the mic is marked")

    switching.status = .notDetermined
    NotificationCenter.default.post(name: .permissionsChanged, object: nil)
    _ = spokenLabelWait { switcher.toggleButton.availability == .needsMicrophone }
    switchCanvas.draw(arrowShape(200))
    check(switcher.overlay?.tipView != nil && switching.asked == 0 && switching.microphones.isEmpty,
          "before macOS has asked, the first shape offers labels without asking")
    switcher.overlay?.onDismissTip?()
    switchCanvas.draw(arrowShape(250))
    check(switcher.overlay == nil, "the tip shows once")
    switcher.turnOn()
    check(spokenLabelWait { switching.status == .authorized } && switching.asked == 1 && switcher.availability == .on, "Turn On is what asks for the microphone")
    switchCanvas.draw(arrowShape(300))
    check(switching.microphones.count == 1, "and then shapes listen")
    switcher.toggle()
    check(!switchSettings.speaksAfterEachShape && spokenLabelWait { switcher.sessions.isEmpty } && switching.microphone?.running == false,
          "the mic turns labels off and drops the one listening")
    switcher.end()

    // Esc closes the tip; Turn On asks and starts listening.
    let tipRig = SpokenLabelRig(savedKey: nil)
    tipRig.local = FakeLocalSpeech()
    tipRig.status = .notDetermined
    let tipCanvas = FakeLabelCanvas(frame: canvas.frame)
    let tipping = SpokenLabelController(canvas: tipCanvas, settings: freshSpokenLabelSettings(), services: tipRig.services)
    let tipped = tipCanvas.draw(arrowShape())
    let tipFrame = tipping.overlay?.tipView?.frame
    check(tipFrame.map { !Placement.covers(tipped.spokenLabelAnchor!, $0) && tipCanvas.bounds.contains($0) } == true, "the tip sits by the shape, not over it")
    check(tipping.handle(keyDown(53, characters: "\u{1b}")) && tipping.overlay == nil && tipRig.asked == 0, "Esc closes the tip, without asking")
    check(!tipping.handle(keyDown(53, characters: "\u{1b}")), "and the next Esc is the canvas's again")
    tipping.end()
    let offerCanvas = FakeLabelCanvas(frame: canvas.frame)
    let offering = SpokenLabelController(canvas: offerCanvas, settings: freshSpokenLabelSettings(), services: tipRig.services)
    let offered = offerCanvas.draw(arrowShape())
    offering.overlay?.onTurnOn?()
    check(spokenLabelWait { offering.sessions.count == 1 } && offering.sessions.first?.shapeID == offered.id && tipRig.asked == 1
          && offering.overlay?.tipView == nil && offering.overlay?.capsules.count == 1 && tipRig.microphone?.running == true,
          "Turn On asks for the microphone, then the shape the tip came up for listens")
    offering.end()

    // Capture overlay steps down while macOS asks for the microphone.
    let prompting = SpokenLabelRig()
    prompting.status = .notDetermined
    let panel = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    panel.level = .screenSaver
    let promptCanvas = FakeLabelCanvas(frame: panel.contentView!.bounds)
    panel.contentView!.addSubview(promptCanvas)
    let prompter = SpokenLabelController(canvas: promptCanvas, settings: freshSpokenLabelSettings(), services: prompting.services)
    var levelWhenAsked: NSWindow.Level?
    prompting.onAsk = { levelWhenAsked = panel.level }
    prompter.turnOn()
    check(levelWhenAsked == .floating && spokenLabelWait { prompting.status == .authorized && panel.level == .screenSaver },
          "a capture overlay steps down while macOS asks for the microphone, then back up")
    prompter.end()

    // Settings switch.
    let preferences = SpokenLabelRig()
    preferences.status = .notDetermined
    SpokenLabelController.services = preferences.services
    let preferenceSettings = freshSpokenLabelSettings()
    preferenceSettings.speaksAfterEachShape = false
    let preference = SpokenLabelSettingsSwitch(settings: preferenceSettings)
    let startedOff = preference.state == .off
    preference.state = .on
    _ = preference.sendAction(preference.action, to: preference.target)
    check(startedOff && preferenceSettings.speaksAfterEachShape && spokenLabelWait { preferences.asked == 1 && preferences.status == .authorized },
          "Settings' switch turns labels on, which asks for the microphone")
    preferenceSettings.speaksAfterEachShape = false
    check(spokenLabelWait { preference.state == .off }, "and follows the editor's mic")
}

// MARK: - Settings › Annotation › Spoken Labels key row

private func spokenLabelSettingsRowChecks() {
    let secrets = MemorySecrets()
    let keyStore = SonioxKeyStore(secrets: secrets, watchesNetwork: false)
    let local = FakeLocalSpeech()
    local.availability = .available
    let row = SonioxKeySettingsRow(keyStore: keyStore, local: local)
    check(spokenLabelWait { keyStore.state == .unconfigured }, "opening the Settings row prepares the key store lazily")
    check(row.field.stringValue.isEmpty && row.removeButton.isHidden && !row.saveButton.isEnabled
          && row.statusLabel.stringValue == L("Using on-device recognition. Your voice stays on this Mac."),
          "without a key and with local available, the Settings row shows on-device status and hides Remove")

    // Local unavailable states.
    local.resolve(to: .modelNotInstalled)
    check(row.statusLabel.stringValue.contains("model") || row.statusLabel.stringValue == L("On-device recognition needs a downloaded speech model for this language, or add a Soniox API key."),
          "without a key and without an installed model, Settings says what is needed")
    local.resolve(to: .requiresMacOS26)
    check(row.statusLabel.stringValue == L("On-device recognition requires macOS 26. Add a Soniox API key to use spoken labels."),
          "on macOS < 26 without a key, Settings explains macOS 26 or a Soniox API key is needed")

    // Saving a key clears the secure field and NEVER puts the saved key back into the field.
    row.field.stringValue = "snx_ui_secret_key"
    row.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: row.field))
    check(row.saveButton.isEnabled, "typing a key enables Save")
    row.saveButton.performClick(nil)
    check(spokenLabelWait { keyStore.state == .ready }
          && row.field.stringValue.isEmpty
          && !row.removeButton.isHidden
          && row.statusLabel.stringValue == L("Using your Soniox API key. Your voice is sent to Soniox."),
          "saving clears the field, never repopulates the saved key, shows Remove, and updates status")

    // Every error state updates the Settings status line and Retry button visibility.
    keyStore.recordFailure(.invalidKey, for: keyStore.generation)
    check(row.statusLabel.stringValue == L("Your Soniox API key wasn't accepted. Save a new key or remove it.") && row.retryButton.isHidden,
          "Settings row displays 401 invalidKey status without Retry")
    _ = saveKey(keyStore, "snx_ui_secret_key_2")
    keyStore.recordFailure(.permissionDenied, for: keyStore.generation)
    check(row.statusLabel.stringValue == L("Your Soniox API key doesn't allow real-time transcription. Check its permissions in Soniox.") && row.retryButton.isHidden,
          "Settings row displays 403 permissionDenied status without Retry")
    _ = saveKey(keyStore, "snx_ui_secret_key_3")
    keyStore.recordFailure(.billing, for: keyStore.generation)
    check(row.statusLabel.stringValue == L("Your Soniox account is out of credit or reached its budget.") && !row.retryButton.isHidden,
          "Settings row displays 402 billing status with Retry")
    row.retryButton.performClick(nil)
    check(keyStore.state == .ready && row.retryButton.isHidden, "clicking Retry clears 402 billing pause")

    // Keychain write/delete errors show inline instead of claiming success.
    secrets.writeFailure = errSecAuthFailed
    row.field.stringValue = "snx_will_fail"
    row.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: row.field))
    row.saveButton.performClick(nil)
    check(spokenLabelWait { row.statusLabel.stringValue == L("Couldn't save your Soniox API key to Keychain.") },
          "Keychain write error is shown inline in Settings")
    secrets.writeFailure = nil
    secrets.deleteFailure = errSecAuthFailed
    row.removeButton.performClick(nil)
    check(spokenLabelWait { row.statusLabel.stringValue == L("Couldn't remove your Soniox API key from Keychain.") } && keyStore.hasSavedKey,
          "Keychain delete error is shown inline in Settings and keeps key state")
    secrets.deleteFailure = nil
    row.removeButton.performClick(nil)
    check(spokenLabelWait { keyStore.state == .unconfigured } && row.removeButton.isHidden && row.field.stringValue.isEmpty,
          "Remove deletes the key and returns to on-device status")

    // SettingsWindowController Annotation page includes the secure field, buttons, console link, and billing disclosure.
    let settings = freshSpokenLabelSettings()
    let store = TestEnv.store("spoken-labels-settings")
    let previousServices = SpokenLabelController.services
    SpokenLabelController.services = SpokenLabelServices(
        microphoneStatus: { .authorized }, requestMicrophone: { $0(true) },
        makeMicrophone: { FakeMicrophone() }, cloud: keyStore, languages: { ["en"] }, script: { $0 }, local: local)
    defer { SpokenLabelController.services = previousServices }
    let window = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: store)
    window.select(.annotation)
    let content = window.window?.contentView
    let texts = content?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(content?.descendant("settings.soniox.key", as: NSSecureTextField.self) != nil
          && content?.descendant("settings.soniox.save", as: NSButton.self) != nil
          && content?.descendant("settings.soniox.console", as: NSButton.self) != nil
          && texts.contains(L("Without a key, your voice stays on this Mac. With a Soniox API key, audio is sent to Soniox and billed to your own Soniox account.")),
          "Settings › Annotation shows the Soniox NSSecureTextField row, console link, and billing/privacy footer")
    window.window?.close()
}

// MARK: - Editor

/// In the editor: the capsule over the scroll view by the shape at the zoom shown, and the label one undo step.
private func spokenLabelEditorChecks() throws {
    SpokenLabelController.services = quietSpokenLabelServices
    let rig = SpokenLabelRig()
    let editor = ProjectEditorController(document: try TestEnv.document(title: "Spoken labels", annotations: []))
    let canvas = editor.canvas, window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    defer { window.orderOut(nil) }
    let labels = SpokenLabelController(canvas: canvas, settings: freshSpokenLabelSettings(), services: rig.services)
    defer { labels.end() }
    func mouse(_ type: NSEvent.EventType, _ point: NSPoint) {
        let local = canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil)
        let event = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    let box = NSRect(x: 60, y: 100, width: 120, height: 50)
    canvas.tool = .rectangle
    canvas.strokeSize = .medium
    mouse(.leftMouseDown, NSPoint(x: box.minX, y: box.maxY))
    mouse(.leftMouseDragged, NSPoint(x: box.maxX, y: box.minY))
    mouse(.leftMouseUp, NSPoint(x: box.maxX, y: box.minY))
    let scroll = canvas.enclosingScrollView
    let overlay = labels.overlay
    let order = scroll?.superview?.subviews ?? []
    check(canvas.document.annotations.count == 1 && labels.sessions.count == 1 && nextStream(rig, after: 0) != nil
          && overlay?.superview === scroll?.superview && overlay?.frame == scroll?.frame
          && (order.firstIndex { $0 === overlay } ?? 0) > (order.firstIndex { $0 === scroll } ?? 0),
          "a rectangle drawn in the editor listens, its capsule over the scroll view")
    func capsuleBesideBox() -> Bool {
        guard let overlay, let capsule = overlay.capsules.first?.frame else { return false }
        let shown = overlay.convert(canvas.viewRect(forDocument: box), from: canvas)
        let scale = shown.width / box.width
        return abs(capsule.minX - shown.minX) < 0.5 && abs(capsule.maxY - (shown.minY - Placement.gap - StrokeSize.medium.lineWidth * scale / 2)) < 0.5
            && capsule.size == Controls.size
    }
    check(capsuleBesideBox(), "the capsule sits under the rectangle, where its label will go")
    rig.microphone?.say(level: 0.62)
    try spokenLabelSnapshot(window, "spoken-labels-listening")
    rig.stream?.answer(.words("Login button"))
    rig.microphone?.say(level: 0.8)
    try spokenLabelSnapshot(window, "spoken-labels-words")
    if let scroll {
        let shown = canvas.viewRect(forDocument: box)
        func capsuleUnderWords() -> Bool {
            guard let overlay, let capsule = overlay.capsules.first?.frame, let words = overlay.previews.first else { return false }
            let shown = overlay.convert(canvas.viewRect(forDocument: NSRect(origin: words.startPoint, size: words.textSize)), from: canvas)
            return abs(capsule.minX - shown.minX) < 0.5 && abs(capsule.maxY - (shown.minY - Controls.textGap)) < 0.5 && capsule.size == Controls.size
        }
        let before = overlay?.capsules.first?.frame
        check(capsuleUnderWords(), "the capsule docks under the words heard so far")
        scroll.setMagnification(scroll.magnification * 1.5, centeredAt: NSPoint(x: shown.midX, y: shown.midY))
        check(spokenLabelWait(1) { overlay?.capsules.first?.frame != before && capsuleUnderWords() }, "zoomed in, the capsule keeps its size and follows the words")
    }
    for _ in 0..<5 { rig.microphone?.say(level: 0.05) }
    check(overlay?.capsules.first?.isTranscribing == true, "after the pause the capsule draws in")
    try spokenLabelSnapshot(window, "spoken-labels-finishing")
    _ = spokenLabelWait { rig.stream?.finished == true }
    rig.stream?.answer(.finished("Login button"))
    let label = canvas.document.annotations.last
    check(canvas.document.annotations.count == 2 && label?.text == "Login button" && label?.tool == .text
          && canvas.undoManager?.undoActionName == L("Spoken Label") && labels.overlay == nil, "what was said lands under the rectangle, an undo step of its own")
    try spokenLabelSnapshot(window, "spoken-labels-landed")
    canvas.undo()
    check(canvas.document.annotations.map(\.tool) == [.rectangle], "and undoing it leaves the rectangle")

    // The tip, before macOS has asked about the microphone, and a note.
    labels.end()
    rig.status = .notDetermined
    let offering = SpokenLabelController(canvas: canvas, settings: freshSpokenLabelSettings(), services: rig.services)
    defer { offering.end() }
    canvas.tool = .arrow
    mouse(.leftMouseDown, NSPoint(x: 230, y: 60))
    mouse(.leftMouseDragged, NSPoint(x: 190, y: 120))
    mouse(.leftMouseUp, NSPoint(x: 190, y: 120))
    check(offering.overlay?.tipView != nil && rig.asked == 0, "in the editor the first shape offers labels")
    try spokenLabelSnapshot(window, "spoken-labels-tip")
    offering.overlay?.onTurnOn?()
    check(spokenLabelWait { offering.overlay?.capsules.count == 1 } && rig.asked == 1 && offering.overlay?.tipView == nil,
          "in the editor Turn On asks, then that arrow listens")
    try spokenLabelSnapshot(window, "spoken-labels-turned-on")
    offering.end()
    let offline = SpokenLabelRig()
    let failing = SpokenLabelController(canvas: canvas, settings: freshSpokenLabelSettings(), services: offline.services)
    defer { failing.end() }
    canvas.tool = .ellipse
    mouse(.leftMouseDown, NSPoint(x: 200, y: 180))
    mouse(.leftMouseDragged, NSPoint(x: 270, y: 150))
    mouse(.leftMouseUp, NSPoint(x: 270, y: 150))
    offline.stream?.answer(.failed(.connection))
    check(spokenLabelWait { failing.sessions.isEmpty } && failing.overlay?.pills.map(\.text) == [SpokenLabelFailure.offline.message],
          "in the editor a note says why a label didn't come")
    try spokenLabelSnapshot(window, "spoken-labels-note")
}

/// The window as it shows, layers and all, to build/tests/<name>.png for review.
private func spokenLabelSnapshot(_ window: NSWindow, _ name: String) throws {
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    func display(_ view: NSView) {
        view.displayIfNeeded()
        view.layer?.displayIfNeeded()
        view.subviews.forEach(display)
    }
    display(content)
    CATransaction.flush()
    let scale = window.backingScaleFactor, size = content.bounds.size
    guard let layer = content.layer,
          let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        return check(false, "\(name): the editor window can be drawn")
    }
    context.scaleBy(x: scale, y: scale)
    layer.render(in: context)
    try pngData(context.makeImage()!).write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}
