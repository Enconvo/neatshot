import AVFoundation
import Cocoa
import CoreImage
import CoreImage.CIFilterBuiltins

// How the video editor presents a recording: a background, padding, rounded corners and a shadow around the video on
// a canvas of a chosen shape, zooms that move a camera over that canvas, a drawn pointer and click rings for recordings
// made without them, the parts cut out and the parts sped up. Every frame is a pure function of the edit, the recorded events and the source time,
// drawn by one renderer, so the preview, the paused frame and every export show the same picture.

// MARK: - Look

/// The canvas's shape: the recording's own, or a fixed aspect ratio with the video fitted inside.
enum VideoAspect: String, Codable, CaseIterable {
    case auto, wide, vertical, square, standard

    var title: String {
        switch self {
        case .auto: L("Auto")
        case .wide: "16:9"
        case .vertical: "9:16"
        case .square: "1:1"
        case .standard: "4:3"
        }
    }

    /// Width over height; nil keeps the recording's.
    var ratio: CGFloat? {
        switch self {
        case .auto: nil
        case .wide: 16.0 / 9.0
        case .vertical: 9.0 / 16.0
        case .square: 1
        case .standard: 4.0 / 3.0
        }
    }
}

/// A background behind the video: one color, or a diagonal gradient with an optional glow in the far corner.
struct VideoBackdrop: Equatable {
    let id: String
    /// "#RRGGBB": one is a color, two a gradient, a third the glow.
    let colors: [String]

    static let all: [VideoBackdrop] = [
        VideoBackdrop(id: "aurora", colors: ["#4257E8", "#9B4FD6", "#FF9A8B"]),
        VideoBackdrop(id: "sunset", colors: ["#FF7E5F", "#FEB47B"]),
        VideoBackdrop(id: "ocean", colors: ["#1C92D2", "#7FE3F0"]),
        VideoBackdrop(id: "forest", colors: ["#134E5E", "#71B280"]),
        VideoBackdrop(id: "peach", colors: ["#FDE2C8", "#F7B4C6"]),
        VideoBackdrop(id: "sky", colors: ["#C9E7FF", "#A7B8F8"]),
        VideoBackdrop(id: "midnight", colors: ["#0F2027", "#2C5364", "#5B4B8A"]),
        VideoBackdrop(id: "graphite", colors: ["#232526", "#4B4E52"]),
        VideoBackdrop(id: "mist", colors: ["#EEF1F6", "#D9DFEA"]),
        VideoBackdrop(id: "white", colors: ["#FFFFFF"]),
        VideoBackdrop(id: "mint", colors: ["#D7EBDF"]),
        VideoBackdrop(id: "black", colors: ["#0B0C0E"])
    ]

    /// In the current language; a single color is named by its hex value.
    var name: String {
        switch id {
        case "aurora": L("Aurora")
        case "sunset": L("Sunset")
        case "ocean": L("Ocean")
        case "forest": L("Forest")
        case "peach": L("Peach")
        case "sky": L("Sky")
        case "midnight": L("Midnight")
        case "graphite": L("Graphite")
        case "mist": L("Mist")
        case "white": L("White")
        case "mint": L("Mint")
        case "black": L("Black")
        default: id
        }
    }

    /// A listed backdrop by id, or a single color for "#RRGGBB".
    static func resolve(_ value: String?) -> VideoBackdrop? {
        guard let value else { return nil }
        if let listed = all.first(where: { $0.id == value }) { return listed }
        guard NSColor(hexString: value) != nil else { return nil }
        return VideoBackdrop(id: value.uppercased(), colors: [value.uppercased()])
    }

    var nsColors: [NSColor] { colors.compactMap { NSColor(hexString: $0) } }
}

enum VideoFraming: String, Codable, CaseIterable {
    case fit, fill, followPointer
    var title: String {
        switch self {
        case .fit: return L("Fit to Canvas")
        case .fill: return L("Fill Canvas")
        case .followPointer: return L("Follow Pointer")
        }
    }
}

/// What surrounds the video. The default changes nothing: the recording fills the canvas at its own shape.
struct VideoLook: Codable, Equatable {
    /// A `VideoBackdrop` id or "#RRGGBB"; nil leaves the canvas black around the video.
    var background: String?
    var aspect: VideoAspect = .auto
    var framing: VideoFraming = .fit
    /// Space around the video, as a fraction of the canvas's shorter side.
    var padding: Double = 0
    /// Corner rounding, 0…1 (1 rounds by 5% of the video's shorter side).
    var roundness: Double = 0
    /// 0…1
    var shadow: Double = 0
    /// The phone's frame around a phone recording's screen, as `PhoneBezel` draws it: its corners are the phone's, not
    /// `roundness`, and the padding and shadow go around the frame. nil draws none.
    var device: RecordingEvents.Device?

    static let paddings = 0.0...0.2

    init(background: String? = nil, aspect: VideoAspect = .auto, padding: Double = 0, roundness: Double = 0, shadow: Double = 0,
         device: RecordingEvents.Device? = nil, framing: VideoFraming = .fit) {
        self.background = background; self.aspect = aspect; self.padding = padding; self.roundness = roundness; self.shadow = shadow
        self.device = device
        self.framing = framing
        self = validated()
    }

    var isPlain: Bool { self == VideoLook() }

    /// Out-of-range values brought into range; an unknown background reads as none.
    func validated() -> VideoLook {
        var look = self
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double { value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound }
        look.padding = clamp(padding, Self.paddings)
        look.roundness = clamp(roundness, 0...1)
        look.shadow = clamp(shadow, 0...1)
        if VideoBackdrop.resolve(background) == nil { look.background = nil }
        // Device frames keep the phone's proportions and bezel visible.
        if look.device != nil { look.framing = .fit }
        return look
    }

    /// Ready-made looks, named in the current language. They keep the canvas's shape.
    static var presets: [(name: String, look: VideoLook)] { [
        (L("None"), VideoLook()),
        (L("Studio"), VideoLook(background: "aurora", padding: 0.07, roundness: 0.45, shadow: 0.6)),
        (L("Light"), VideoLook(background: "mist", padding: 0.06, roundness: 0.35, shadow: 0.35)),
        (L("Midnight"), VideoLook(background: "midnight", padding: 0.08, roundness: 0.45, shadow: 0.7))
    ] }

    private enum CodingKeys: String, CodingKey { case background, aspect, framing, padding, roundness, shadow, device }

    /// Missing or unknown values read as the defaults.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        background = (try? values.decodeIfPresent(String.self, forKey: .background)) ?? nil
        aspect = (try? values.decodeIfPresent(VideoAspect.self, forKey: .aspect)) ?? .auto
        framing = (try? values.decodeIfPresent(VideoFraming.self, forKey: .framing)) ?? .fit
        padding = (try? values.decodeIfPresent(Double.self, forKey: .padding)) ?? 0
        roundness = (try? values.decodeIfPresent(Double.self, forKey: .roundness)) ?? 0
        shadow = (try? values.decodeIfPresent(Double.self, forKey: .shadow)) ?? 0
        device = (try? values.decodeIfPresent(RecordingEvents.Device.self, forKey: .device)) ?? nil
        self = validated()
    }
}

/// The pointer NeatShot draws over a recording made without one (`RecordingEvents.InVideo.cursor` false), once the
/// editor's Show Pointer is on.
struct VideoCursorStyle: Codable, Equatable {
    var shows = true
    /// Times the system pointer's size.
    var size: Double = 1.5
    /// 0…1: how much the recorded path is smoothed.
    var smoothing: Double = 0.5
    /// Fades the pointer out while it rests.
    var hidesWhenIdle = false
    /// Shrinks the pointer for a moment as each click presses.
    var pulsesOnClick = true
    /// How the pointer moves as the video ends.
    var ending = VideoPointerEnding.recorded

    static let sizes = 0.5...3.0
    /// How small a click shrinks the pointer, and for how long.
    static let pulseScale = 0.85, pulseTime: TimeInterval = 0.12

    private enum CodingKeys: String, CodingKey { case shows, size, smoothing, hidesWhenIdle, pulsesOnClick, ending }

    init() {}

    /// How a recording's pointer starts out: 1.5 times the system pointer, or the size Accessibility settings gave it
    /// while recording when that is bigger.
    init(recorded events: RecordingEvents) {
        size = min(Self.sizes.upperBound, max(size, events.source.cursorScale ?? 1))
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        shows = (try? values.decodeIfPresent(Bool.self, forKey: .shows)) ?? true
        size = (try? values.decodeIfPresent(Double.self, forKey: .size)) ?? 1.5
        smoothing = (try? values.decodeIfPresent(Double.self, forKey: .smoothing)) ?? 0.5
        hidesWhenIdle = (try? values.decodeIfPresent(Bool.self, forKey: .hidesWhenIdle)) ?? false
        pulsesOnClick = (try? values.decodeIfPresent(Bool.self, forKey: .pulsesOnClick)) ?? true
        ending = (try? values.decodeIfPresent(VideoPointerEnding.self, forKey: .ending)) ?? .recorded
        if !size.isFinite { size = 1.5 }
        if !smoothing.isFinite { smoothing = 0.5 }
        size = min(max(size, Self.sizes.lowerBound), Self.sizes.upperBound)
        smoothing = min(max(smoothing, 0), 1)
    }
}

/// How a drawn pointer moves as the video ends: as recorded, back to where it was as the video began (so the video
/// loops without a jump), or holding still for the last moment.
enum VideoPointerEnding: String, Codable, CaseIterable {
    case recorded, loop, freeze

    /// How long the pointer takes to go back to its start, or holds still.
    var length: TimeInterval {
        switch self {
        case .recorded: return 0
        case .loop: return 1
        case .freeze: return 0.5
        }
    }

    var name: String {
        switch self {
        case .recorded: return L("As Recorded")
        case .loop: return L("Back to Start")
        case .freeze: return L("Hold Still")
        }
    }
}

/// Rings NeatShot draws at the recorded clicks of a recording made without them (`RecordingEvents.InVideo.clicks`
/// false), like the rings Recording Settings draws while recording.
struct VideoClickStyle: Codable, Equatable {
    /// A hex color, as Recording Settings' click color.
    var color = RecordingOptions().clickColor

    /// How long each ring shows, and the side of the square it grows to, in points of the screen recorded: as the
    /// rings drawn while recording.
    static let duration: TimeInterval = 0.5
    static let points: CGFloat = 64

    private enum CodingKeys: String, CodingKey { case color }

    init() {}
    init(color: String) { self.color = color }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let color = try? values.decodeIfPresent(String.self, forKey: .color), NSColor(hexString: color) != nil { self.color = color }
    }
}

/// The keys pressed, drawn by the editor in a card over the video, as the keystroke display shows them while
/// recording. It is drawn over the canvas, so zooms never move or magnify it.
struct VideoKeysStyle: Codable, Equatable {
    /// Times the live display's size.
    var size: Double = 1
    var position = Position.bottom

    enum Position: String, Codable, CaseIterable {
        case bottom, top
        var name: String { self == .bottom ? L("Bottom") : L("Top") }
    }

    static let sizes = 0.5...2.0
    /// How long a card stays after its last key, and how long it takes to come and go: as the live display.
    static let holdTime: TimeInterval = 1.4, fadeIn: TimeInterval = 0.22, fadeOut: TimeInterval = 0.2
    /// The live display's card, in points of the screen recorded: its height, the text's size, the least width, the
    /// space beside the text, the distance from the recorded area's edge and the most it runs together.
    static let height: CGFloat = 52, fontSize: CGFloat = 24, minimumWidth: CGFloat = 64, padding: CGFloat = 18, margin: CGFloat = 40
    static let longestRun = 24

    private enum CodingKeys: String, CodingKey { case size, position }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        size = (try? values.decodeIfPresent(Double.self, forKey: .size)) ?? 1
        position = (try? values.decodeIfPresent(Position.self, forKey: .position)) ?? .bottom
        if !size.isFinite { size = 1 }
        size = min(max(size, Self.sizes.lowerBound), Self.sizes.upperBound)
    }
}

/// What the key card shows from one moment: the recorded keys run together as the live display runs them, letters
/// typed one after another into a word and each shortcut on its own. Times are seconds of the recording.
struct VideoKeyCard: Equatable {
    /// The first key's time, which names the card in `VideoEdit.hiddenKeys`.
    var start: TimeInterval
    /// When the card goes: `holdTime` after its last key, or as the next card replaces it.
    var end: TimeInterval
    /// The text from each key on, the last one longest.
    var steps: [(time: TimeInterval, text: String)]
    /// Whether it took over from a card still showing, which it then replaces without coming in again.
    var follows = false

    var text: String { steps.last?.text ?? "" }

    static func == (a: VideoKeyCard, b: VideoKeyCard) -> Bool {
        a.start == b.start && a.end == b.end && a.follows == b.follows && a.steps.map(\.time) == b.steps.map(\.time) && a.steps.map(\.text) == b.steps.map(\.text)
    }

    /// The text shown at `time`.
    func text(at time: TimeInterval) -> String { steps.last { $0.time <= time }?.text ?? steps.first?.text ?? "" }

    /// The cards of a recording's keys, in time order.
    static func cards(_ keys: [RecordingEvents.Key]) -> [VideoKeyCard] {
        var cards: [VideoKeyCard] = []
        var lastWasPlain = false
        for key in keys.filter({ $0.t.isFinite && $0.t >= 0 && !$0.text.isEmpty }).sorted(by: { $0.t < $1.t }) {
            let plain = key.text.count == 1 && !"⌃⌥⇧⌘".contains(key.text)
            if var card = cards.last, key.t < card.end {
                if lastWasPlain, plain, card.text.count < VideoKeysStyle.longestRun {
                    card.steps.append((key.t, card.text + key.text))
                    card.end = key.t + VideoKeysStyle.holdTime
                    cards[cards.count - 1] = card
                    continue
                }
                cards[cards.count - 1].end = key.t
                cards.append(VideoKeyCard(start: key.t, end: key.t + VideoKeysStyle.holdTime, steps: [(key.t, key.text)], follows: true))
            } else {
                cards.append(VideoKeyCard(start: key.t, end: key.t + VideoKeysStyle.holdTime, steps: [(key.t, key.text)]))
            }
            lastWasPlain = plain
        }
        return cards
    }
}

// MARK: - Zooms and cuts

/// How the camera moves into a zoom and back out: eased over a moment, more slowly, or at once.
enum VideoZoomMotion: String, Codable, CaseIterable {
    case focused, smooth, instant

    /// How long zooming in, or out, takes.
    var duration: TimeInterval {
        switch self {
        case .focused: return 0.6
        case .smooth: return 1
        case .instant: return 0
        }
    }

    var name: String {
        switch self {
        case .focused: return L("Focused")
        case .smooth: return L("Smooth")
        case .instant: return L("Instant")
        }
    }
}

/// A zoom: from `start` to `end` (seconds of the recording) the camera eases in to `scale` and back out.
struct VideoZoom: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: TimeInterval
    var end: TimeInterval
    var scale: Double = 2
    /// The point zoomed on, in fractions of the recording with the origin at the top left; nil follows the pointer.
    var focus: CGPoint?
    /// Made from the recorded clicks rather than by hand.
    var isAutomatic = false
    /// How it moves in and out; nil moves as the edit's other zooms do (`VideoEdit.zoomMotion`).
    var motion: VideoZoomMotion?

    static let scales = 1.25...4.0
    static let defaultScale = 2.0
    static let minimumLength: TimeInterval = 0.5
    /// A zoom added by hand.
    static let defaultLength: TimeInterval = 3

    init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval, scale: Double = VideoZoom.defaultScale, focus: CGPoint? = nil, isAutomatic: Bool = false,
         motion: VideoZoomMotion? = nil) {
        self.id = id; self.start = start; self.end = end; self.scale = scale; self.focus = focus; self.isAutomatic = isAutomatic; self.motion = motion
    }

    private enum CodingKeys: String, CodingKey { case id, start, end, scale, focus, isAutomatic, motion }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
        scale = (try? values.decodeIfPresent(Double.self, forKey: .scale)) ?? Self.defaultScale
        focus = (try? values.decodeIfPresent(CGPoint.self, forKey: .focus)) ?? nil
        isAutomatic = (try? values.decodeIfPresent(Bool.self, forKey: .isAutomatic)) ?? false
        motion = (try? values.decodeIfPresent(VideoZoomMotion.self, forKey: .motion)) ?? nil
    }

    /// How long this zoom takes to zoom in, or out, moving as `motion` unless it has its own.
    func ramp(_ motion: VideoZoomMotion) -> TimeInterval { min((self.motion ?? motion).duration, max(0, end - start) / 2.5) }

    /// The same zoom moving as `new` instead of as the edit's other zooms do (`motion`). One made from clicks starts
    /// earlier or later so it is fully in `settled` before `firstClick`, or else when it was before; never before
    /// `earliest`.
    func moving(_ new: VideoZoomMotion?, default motion: VideoZoomMotion, firstClick: TimeInterval?, earliest: TimeInterval = 0) -> VideoZoom {
        var zoom = self
        zoom.motion = new
        guard isAutomatic else { return zoom }
        // As `automatic` reckons it, so a zoom moved back to its first motion starts where it did.
        let ramp = (new ?? motion).duration
        let start = firstClick.map { $0 - ramp - Self.settled } ?? self.start + self.ramp(motion) - ramp
        zoom.start = min(max(earliest, 0, start), end - Self.minimumLength)
        return zoom
    }

    /// Zooms in time order inside the recording, each at least `minimumLength` long, not overlapping, with sane values.
    static func normalized(_ zooms: [VideoZoom], duration: TimeInterval) -> [VideoZoom] {
        let total = max(0, duration.isFinite ? duration : 0)
        guard total >= minimumLength else { return [] }
        var result: [VideoZoom] = []
        for var zoom in zooms.filter({ $0.start.isFinite && $0.end.isFinite }).sorted(by: { $0.start < $1.start }) {
            zoom.start = min(max(0, zoom.start), total - minimumLength)
            if let previous = result.last { zoom.start = max(zoom.start, previous.end) }
            zoom.end = min(max(zoom.end, zoom.start + minimumLength), total)
            guard zoom.end - zoom.start >= minimumLength - 0.0001 else { continue }
            zoom.scale = zoom.scale.isFinite ? min(max(zoom.scale, scales.lowerBound), scales.upperBound) : defaultScale
            if let focus = zoom.focus {
                zoom.focus = focus.x.isFinite && focus.y.isFinite ? CGPoint(x: min(max(focus.x, 0), 1), y: min(max(focus.y, 0), 1)) : nil
            }
            result.append(zoom)
        }
        return result
    }

    /// Before its first click, how long a zoom from clicks is already fully in, so the camera is still as the click lands.
    static let settled: TimeInterval = 0.25
    /// The closest a zoom from clicks comes: near enough to read, far enough to keep the screen around the clicks.
    static let automaticScales = 1.25...1.6

    /// Zooms on the recorded clicks: clicks close together share a zoom, which is fully in a moment before the first
    /// (zooming in as `motion` does) and holds a moment after the last, close enough that the clicks' area fills about
    /// 70% of the view. They follow the pointer when it was recorded, else aim at the clicks.
    static func automatic(from events: RecordingEvents, duration: TimeInterval, motion: VideoZoomMotion = .focused) -> [VideoZoom] {
        let width = events.source.frame.width, height = events.source.frame.height
        guard width > 0, height > 0, duration > minimumLength else { return [] }
        let clicks = events.clicks.filter { click in
            click.t.isFinite && click.t >= 0 && click.t <= duration && (-0.02...1.02).contains(click.x / width) && (-0.02...1.02).contains(click.y / height)
        }.sorted { $0.t < $1.t }
        var groups: [[RecordingEvents.Click]] = []
        for click in clicks {
            // A pause between clicks, or a drag's end, starts the next zoom.
            if let last = groups.last?.last, click.t - max(last.t, last.end ?? last.t) <= 2.5 { groups[groups.count - 1].append(click) }
            else { groups.append([click]) }
        }
        let follows = events.cursor.count > 1
        var zooms: [VideoZoom] = []
        for group in groups {
            guard let first = group.first, let last = group.last else { continue }
            let start = max(0, first.t - motion.duration - settled)
            let end = min(duration, max(max(last.t, last.end ?? last.t) + 1.6, start + 2.4))
            let xs = group.map { $0.x / width }, ys = group.map { $0.y / height }
            let focus = CGPoint(x: xs.reduce(0, +) / Double(group.count), y: ys.reduce(0, +) / Double(group.count))
            // The clicks' box with a margin all round fits in 70% of the view.
            let span = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!) + 0.16
            let scale = min(max(0.7 / span, automaticScales.lowerBound), automaticScales.upperBound)
            if let previous = zooms.last, start <= previous.end {
                zooms[zooms.count - 1].end = end
                zooms[zooms.count - 1].scale = min(previous.scale, scale)
                continue
            }
            zooms.append(VideoZoom(start: start, end: end, scale: scale, focus: follows ? nil : focus, isAutomatic: true))
        }
        return normalized(zooms, duration: duration)
    }
}

/// A part of the recording where the drawn pointer is hidden, from `start` to `end` (seconds of the recording). It
/// fades out just before and back in just after.
struct VideoPointerHide: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: TimeInterval
    var end: TimeInterval

    static let minimumLength: TimeInterval = 0.3
    /// One added by hand.
    static let defaultLength: TimeInterval = 2
    /// How long the pointer takes to fade out, or back in.
    static let fade: TimeInterval = 0.15

    init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval) {
        self.id = id; self.start = start; self.end = end
    }

    private enum CodingKeys: String, CodingKey { case id, start, end }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
    }

    /// Hidden parts in time order inside the recording, each at least `minimumLength` long, not overlapping.
    static func normalized(_ hides: [VideoPointerHide], duration: TimeInterval) -> [VideoPointerHide] {
        let total = max(0, duration.isFinite ? duration : 0)
        guard total >= minimumLength else { return [] }
        var result: [VideoPointerHide] = []
        for var hide in hides.filter({ $0.start.isFinite && $0.end.isFinite }).sorted(by: { $0.start < $1.start }) {
            hide.start = min(max(0, hide.start), total - minimumLength)
            if let previous = result.last { hide.start = max(hide.start, previous.end) }
            hide.end = min(max(hide.end, hide.start + minimumLength), total)
            guard hide.end - hide.start >= minimumLength - 0.0001 else { continue }
            result.append(hide)
        }
        return result
    }

    /// How much of the pointer shows at `time` with `hides` (in order): none inside one, fading at its edges.
    static func visibility(_ hides: [VideoPointerHide], at time: TimeInterval) -> Double {
        var shown = 1.0
        for hide in hides where time > hide.start - fade && time < hide.end + fade {
            let outside = max(hide.start - time, time - hide.end)
            shown = min(shown, outside <= 0 ? 0 : VideoCamera.ease(outside / fade))
        }
        return shown
    }
}

/// A part of the recording that plays faster, from `start` to `end` (seconds of the recording), with its sound muted.
struct VideoSpeed: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: TimeInterval
    var end: TimeInterval
    /// How many times faster than recorded.
    var rate: Double = 2

    /// The rates offered; a saved rate between them still plays.
    static let rates: [Double] = [1.5, 2, 4, 8]
    static let rateRange = 1.1...16.0
    static let defaultRate = 2.0
    static let minimumLength: TimeInterval = 0.3
    /// A speed-up added by hand.
    static let defaultLength: TimeInterval = 2

    init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval, rate: Double = VideoSpeed.defaultRate) {
        self.id = id; self.start = start; self.end = end; self.rate = rate
    }

    private enum CodingKeys: String, CodingKey { case id, start, end, rate }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
        rate = (try? values.decodeIfPresent(Double.self, forKey: .rate)) ?? Self.defaultRate
    }

    /// Speed-ups in time order inside the recording, each at least `minimumLength` long, not overlapping, at a rate
    /// within `rateRange`.
    static func normalized(_ speeds: [VideoSpeed], duration: TimeInterval) -> [VideoSpeed] {
        let total = max(0, duration.isFinite ? duration : 0)
        guard total >= minimumLength else { return [] }
        var result: [VideoSpeed] = []
        for var speed in speeds.filter({ $0.start.isFinite && $0.end.isFinite }).sorted(by: { $0.start < $1.start }) {
            speed.start = min(max(0, speed.start), total - minimumLength)
            if let previous = result.last { speed.start = max(speed.start, previous.end) }
            speed.end = min(max(speed.end, speed.start + minimumLength), total)
            guard speed.end - speed.start >= minimumLength - 0.0001 else { continue }
            speed.rate = speed.rate.isFinite ? min(max(speed.rate, rateRange.lowerBound), rateRange.upperBound) : defaultRate
            result.append(speed)
        }
        return result
    }

    /// Typing shorter than this isn't worth speeding up, and pauses shorter than `typingPause` don't end it.
    static let typingLength: TimeInterval = 2, typingPause: TimeInterval = 1

    /// Speed-ups at 2× for the recorded typing that `edit` doesn't speed up yet: each run of typing longer than
    /// `typingLength`, inside the trim, clear of its cuts and speed-ups.
    static func typing(_ typing: [RecordingEvents.Typing], edit: VideoEdit, duration: TimeInterval) -> [VideoSpeed] {
        var runs: [(start: TimeInterval, end: TimeInterval)] = []
        for stretch in typing.filter({ $0.t.isFinite && $0.end.isFinite && $0.end >= $0.t }).sorted(by: { $0.t < $1.t }) {
            if let last = runs.last, stretch.t - last.end < typingPause { runs[runs.count - 1].end = max(last.end, stretch.end) }
            else { runs.append((stretch.t, stretch.end)) }
        }
        let kept = edit.keptRange(duration: duration)
        let taken = edit.speeds.map { ($0.start, $0.end) } + edit.cuts.map { ($0.start, $0.end) }
        return runs.compactMap { run in
            let start = max(run.start, kept.lowerBound), end = min(run.end, kept.upperBound)
            guard end - start > typingLength, !taken.contains(where: { $0.0 < end && $0.1 > start }) else { return nil }
            return VideoSpeed(start: start, end: end)
        }
    }
}

/// A part cut out of the middle of a recording, in seconds of the recording.
struct VideoCut: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: TimeInterval
    var end: TimeInterval

    init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval) { self.id = id; self.start = start; self.end = end }

    private enum CodingKeys: String, CodingKey { case id, start, end }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
    }

    static let minimumLength: TimeInterval = 0.1
}

// MARK: - Time

/// The parts of a recording an edit keeps, in order: the trimmed range without its cuts. Exports and the preview play
/// them back to back, so time in the exported video ("output time") runs from 0 to `duration`.
struct VideoTimeMap: Equatable {
    /// Source ranges in order, each at least a hundredth of a second long.
    let parts: [ClosedRange<TimeInterval>]
    /// How many times faster than recorded each part plays.
    let rates: [Double]
    let duration: TimeInterval

    init(edit: VideoEdit, duration total: TimeInterval) {
        let kept = edit.keptRange(duration: total)
        var keptParts: [ClosedRange<TimeInterval>] = []
        var cursor = kept.lowerBound
        for cut in edit.cuts(within: kept) {
            if cut.lowerBound - cursor >= 0.01 { keptParts.append(cursor...cut.lowerBound) }
            cursor = max(cursor, cut.upperBound)
        }
        if kept.upperBound - cursor >= 0.01 { keptParts.append(cursor...kept.upperBound) }
        // Cuts never take everything: the trim's start is kept.
        if keptParts.isEmpty { keptParts = [kept.lowerBound...min(kept.upperBound, kept.lowerBound + 0.01)] }
        // Sped-up parts split the kept ones where they begin and end; slivers under a hundredth join their neighbor.
        let speeds = VideoSpeed.normalized(edit.speeds, duration: total)
        var parts: [ClosedRange<TimeInterval>] = [], rates: [Double] = []
        for part in keptParts {
            var cursor = part.lowerBound
            for speed in speeds where speed.end > cursor && speed.start < part.upperBound {
                var lower = max(cursor, speed.start), upper = min(part.upperBound, speed.end)
                if lower - cursor < 0.01 { lower = cursor }
                if part.upperBound - upper < 0.01 { upper = part.upperBound }
                guard upper - lower >= 0.01 else { continue }
                if lower > cursor { parts.append(cursor...lower); rates.append(1) }
                parts.append(lower...upper); rates.append(speed.rate)
                cursor = upper
            }
            guard part.upperBound > cursor else { continue }
            if part.upperBound - cursor < 0.01, let last = parts.last, last.upperBound == cursor {
                parts[parts.count - 1] = last.lowerBound...part.upperBound
            } else {
                parts.append(cursor...part.upperBound); rates.append(1)
            }
        }
        self.parts = parts
        self.rates = rates
        duration = zip(parts, rates).reduce(0) { $0 + ($1.0.upperBound - $1.0.lowerBound) / $1.1 }
    }

    /// The moment of the recording shown at `time` of the exported video.
    func sourceTime(at time: TimeInterval) -> TimeInterval {
        var start: TimeInterval = 0
        for (part, rate) in zip(parts, rates) {
            let length = (part.upperBound - part.lowerBound) / rate
            if time < start + length { return part.lowerBound + max(0, time - start) * rate }
            start += length
        }
        return parts.last?.upperBound ?? 0
    }

    /// Where a moment of the recording is in the exported video; a moment cut or trimmed away maps to where the
    /// video goes on after it.
    func outputTime(at source: TimeInterval) -> TimeInterval {
        var start: TimeInterval = 0
        for (part, rate) in zip(parts, rates) {
            if source <= part.upperBound { return start + max(0, source - part.lowerBound) / rate }
            start += (part.upperBound - part.lowerBound) / rate
        }
        return duration
    }

    /// How fast the moment plays: 1 outside the sped-up parts.
    func rate(at source: TimeInterval) -> Double {
        zip(parts, rates).first { $0.0.contains(source) }?.1 ?? 1
    }

    /// Whether the moment is in the exported video.
    func contains(_ source: TimeInterval) -> Bool { parts.contains { $0.contains(source) } }

    /// The kept part at or after `source`.
    func part(atOrAfter source: TimeInterval) -> ClosedRange<TimeInterval>? { parts.first { source <= $0.upperBound } }
}

// MARK: - Pointer and camera

/// The recorded pointer as a smooth path in fractions of the recording (origin top left), sampled 60 times a second
/// over the recording. A hand's tremor is taken out first; positions between samples are then held and eased toward
/// with a critically damped spring run forward and backward, so the smoothed pointer doesn't trail the recorded one.
/// Around each click it lands exactly where the click was.
struct VideoPointerPath {
    static let rate = 60.0
    /// Moves smaller than this many points from where the pointer last moved to are a hand's tremor, not a move.
    static let shake = 2.0
    /// How long before and after a click the path is drawn onto the click's spot.
    static let pinBefore: TimeInterval = 0.12, pinAfter: TimeInterval = 0.08
    private var points: [CGPoint]
    /// The samples left once the tremor is out: when the pointer last moved before each, for hiding it while it rests.
    private let samples: [RecordingEvents.CursorSample]

    init?(events: RecordingEvents, duration: TimeInterval, smoothing: TimeInterval) {
        let width = events.source.frame.width, height = events.source.frame.height
        let recorded = events.cursor.filter { $0.t.isFinite && $0.x.isFinite && $0.y.isFinite }.sorted { $0.t < $1.t }
        guard width > 0, height > 0, !recorded.isEmpty, duration.isFinite, duration > 0 else { return nil }
        let samples = Self.steadied(recorded)
        let first = samples[0]
        self.samples = samples
        let count = Int((duration * Self.rate).rounded(.up)) + 1
        var targets: [CGPoint] = []
        targets.reserveCapacity(count)
        func raw(_ index: Int) -> CGPoint { CGPoint(x: samples[index].x / width, y: samples[index].y / height) }
        // The last sample at or before the time (the first one before it).
        var last = 0
        let step = 1 / Self.rate
        for frame in 0..<count {
            let time = Double(frame) * step
            while last + 1 < samples.count, samples[last + 1].t <= time { last += 1 }
            var target = raw(last)
            // Close samples are one movement: follow it between them rather than in steps.
            if time > first.t, last + 1 < samples.count, samples[last + 1].t - samples[last].t < 0.1 {
                let a = samples[last], b = samples[last + 1]
                let u = (time - a.t) / max(0.0001, b.t - a.t)
                target = CGPoint(x: (a.x + (b.x - a.x) * u) / width, y: (a.y + (b.y - a.y) * u) / height)
            }
            targets.append(target)
        }
        var points = targets
        if smoothing > 0.001 {
            // The spring run each way, averaged: one lags as much as the other leads.
            let forward = Self.damped(targets, smoothTime: smoothing), backward = Self.damped(targets.reversed(), smoothTime: smoothing)
            for frame in 0..<count {
                let a = forward[frame], b = backward[count - 1 - frame]
                points[frame] = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            }
        }
        for click in events.clicks where click.t.isFinite && click.x.isFinite && click.y.isFinite {
            let spot = CGPoint(x: click.x / width, y: click.y / height)
            let from = max(0, Int(((click.t - Self.pinBefore) * Self.rate).rounded(.up)))
            let through = min(count - 1, Int(((click.t + Self.pinAfter) * Self.rate).rounded(.down)))
            guard from <= through else { continue }
            for frame in from...through {
                let time = Double(frame) * step
                let weight = CGFloat(time <= click.t ? VideoCamera.ease((time - click.t + Self.pinBefore) / Self.pinBefore)
                                                     : VideoCamera.ease((click.t + Self.pinAfter - time) / Self.pinAfter))
                points[frame] = CGPoint(x: points[frame].x + (spot.x - points[frame].x) * weight, y: points[frame].y + (spot.y - points[frame].y) * weight)
            }
        }
        self.points = points
    }

    /// `samples` with the tremor out: a sample within `shake` points of the last kept one is left out. A real move
    /// covers that between two samples, so only it is thinned.
    static func steadied(_ samples: [RecordingEvents.CursorSample]) -> [RecordingEvents.CursorSample] {
        var kept: [RecordingEvents.CursorSample] = []
        kept.reserveCapacity(samples.count)
        for sample in samples {
            if let last = kept.last, hypot(sample.x - last.x, sample.y - last.y) < shake { continue }
            kept.append(sample)
        }
        return kept
    }

    /// `targets` followed by the spring, from the first.
    private static func damped<Targets: Collection>(_ targets: Targets, smoothTime: TimeInterval) -> [CGPoint] where Targets.Element == CGPoint {
        guard var position = targets.first else { return [] }
        var velocity = CGPoint.zero
        let step = 1 / rate
        var result: [CGPoint] = []
        result.reserveCapacity(targets.count)
        for target in targets {
            (position.x, velocity.x) = smoothDamp(position.x, target.x, velocity.x, smoothTime, step)
            (position.y, velocity.y) = smoothDamp(position.y, target.y, velocity.y, smoothTime, step)
            result.append(position)
        }
        return result
    }

    func position(at time: TimeInterval) -> CGPoint {
        guard let last = points.last else { return CGPoint(x: 0.5, y: 0.5) }
        let index = (time.isFinite ? max(0, time) : 0) * Self.rate
        let lower = Int(index.rounded(.down))
        guard lower + 1 < points.count else { return last }
        let a = points[lower], b = points[lower + 1], u = CGFloat(index - Double(lower))
        return CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
    }

    /// The same path in fractions of `part` of the recording (itself in fractions, origin top left): where it is in a
    /// crop.
    func within(_ part: CGRect) -> VideoPointerPath {
        guard part != CGRect(x: 0, y: 0, width: 1, height: 1), part.width > 0, part.height > 0 else { return self }
        var path = self
        path.points = points.map { CGPoint(x: ($0.x - part.minX) / part.width, y: ($0.y - part.minY) / part.height) }
        return path
    }

    /// Seconds since the pointer last moved.
    func restingTime(at time: TimeInterval) -> TimeInterval {
        var low = 0, high = samples.count - 1
        guard high >= 0, samples[0].t <= time else { return 0 }
        while low < high {
            let middle = (low + high + 1) / 2
            if samples[middle].t <= time { low = middle } else { high = middle - 1 }
        }
        return time - samples[low].t
    }

    /// A critically damped spring step (Game Programming Gems 4, 1.10): stable at any step and never overshoots far.
    static func smoothDamp(_ current: CGFloat, _ target: CGFloat, _ velocity: CGFloat, _ smoothTime: Double, _ step: Double) -> (CGFloat, CGFloat) {
        let omega = 2 / smoothTime
        let x = omega * step
        let decay = CGFloat(1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x))
        let change = current - target
        let temp = (velocity + CGFloat(omega) * change) * CGFloat(step)
        return (target + (change + temp) * decay, (velocity - CGFloat(omega) * temp) * decay)
    }
}

/// The recorded pointer's paths by smoothing and its shapes, made once for a recording and shared by the renderers
/// each change of the edit makes. Thread-safe.
final class VideoPointerPathCache: @unchecked Sendable {
    private let events: RecordingEvents
    private let duration: TimeInterval
    private let lock = NSLock()
    private var paths: [Int: VideoPointerPath] = [:]
    private var order: [Int] = []
    private var madeShapes: VideoPointerShapes?

    init(events: RecordingEvents, duration: TimeInterval) {
        self.events = events
        self.duration = duration
    }

    /// The pointer's recorded shapes, their images read once.
    var shapes: VideoPointerShapes {
        lock.lock(); defer { lock.unlock() }
        if let madeShapes { return madeShapes }
        let shapes = VideoPointerShapes(events: events)
        madeShapes = shapes
        return shapes
    }

    func path(smoothing: TimeInterval) -> VideoPointerPath? {
        let key = Int((smoothing * 10_000).rounded())
        lock.lock()
        if let path = paths[key] { lock.unlock(); return path }
        lock.unlock()
        guard let path = VideoPointerPath(events: events, duration: duration, smoothing: smoothing) else { return nil }
        lock.lock(); defer { lock.unlock() }
        // The camera's path and a few of the pointer's: a smoothing slider makes a new one each step.
        if paths[key] == nil { order.append(key) }
        paths[key] = path
        while order.count > 4 { paths[order.removeFirst()] = nil }
        return path
    }
}

/// Where the camera is: `scale` times closer, centered on `focus` (a point of the recording in fractions with the origin
/// at the top left) as far as the picture's edges allow, so the camera never shows past the recording.
struct VideoCameraState: Equatable {
    var scale: Double
    var focus: CGPoint
    static let still = VideoCameraState(scale: 1, focus: CGPoint(x: 0.5, y: 0.5))

    /// The part of the recording in view, in fractions with the origin top left: `1 / scale` of each side, centered on
    /// `focus` as far as the picture's edges allow.
    var visible: CGRect {
        let size = CGFloat(1 / max(1, scale))
        func start(_ center: CGFloat) -> CGFloat { min(max(center - size / 2, 0), 1 - size) }
        return CGRect(x: start(focus.x), y: start(focus.y), width: size, height: size)
    }

    /// The point of the picture that stays put while it is scaled up to show `visible`.
    var anchor: CGPoint {
        let shrink = 1 - CGFloat(1 / max(1, scale))
        guard shrink > 0.000_001 else { return focus }
        let visible = self.visible
        return CGPoint(x: visible.minX / shrink, y: visible.minY / shrink)
    }
}

/// The camera's path through the zooms, a pure function of the recording's time. Each zoom eases in from its start and
/// out to its end, as its motion says; zooms less than `mergeGap` apart pass from one to the next without zooming out in
/// between. Scale eases evenly in proportion (in log space), so zooming in and out mirror each other. A zoom that follows
/// the pointer holds still while the pointer stays near the middle of the view and eases after it once it nears an
/// edge. With a time map, the easing is timed in the exported video, so a zoom starting in a cut still eases in where
/// the video goes on.
struct VideoCamera {
    static let mergeGap: TimeInterval = 0.6
    /// Following, the camera holds still while the pointer is within this part of the view from its middle, and starts
    /// after it once it's beyond `chaseBeyond`.
    static let restWithin = 0.15, chaseBeyond = 0.25
    /// How quickly the camera catches up with the pointer it follows.
    static let followTime: TimeInterval = 0.45

    private struct Key { var time: TimeInterval; var scale: Double; var zoom: Int }
    let zooms: [VideoZoom]
    private let keys: [Key]
    private let pointer: VideoPointerPath?
    private let timeMap: VideoTimeMap?
    /// Where each zoom that follows the pointer aims, `VideoPointerPath.rate` times a second from its start.
    private let aims: [Int: [CGPoint]]

    init(zooms: [VideoZoom], pointer: VideoPointerPath?, timeMap: VideoTimeMap? = nil, motion: VideoZoomMotion = .focused) {
        self.zooms = zooms.sorted { $0.start < $1.start }
        self.pointer = pointer
        self.timeMap = timeMap
        // Each zoom's span where it's timed; one left with nothing to show is skipped.
        let spans = self.zooms.map { zoom in timeMap.map { ($0.outputTime(at: zoom.start), $0.outputTime(at: zoom.end)) } ?? (zoom.start, zoom.end) }
        let shown = spans.indices.filter { spans[$0].1 - spans[$0].0 >= 0.01 }
        var keys: [Key] = []
        var aims: [Int: [CGPoint]] = [:]
        for (position, index) in shown.enumerated() {
            let (start, end) = spans[index], zoom = self.zooms[index]
            let ramp = min((zoom.motion ?? motion).duration, (end - start) / 2.5)
            let mergesBefore = position > 0 && start - spans[shown[position - 1]].1 < Self.mergeGap
            let mergesAfter = position + 1 < shown.count && spans[shown[position + 1]].0 - end < Self.mergeGap
            if !mergesBefore { keys.append(Key(time: start, scale: 1, zoom: index)) }
            keys.append(Key(time: start + ramp, scale: zoom.scale, zoom: index))
            keys.append(Key(time: end - ramp, scale: zoom.scale, zoom: index))
            if !mergesAfter { keys.append(Key(time: end, scale: 1, zoom: index)) }
            if zoom.focus == nil, let pointer {
                aims[index] = Self.aim(following: pointer, through: zoom, arrival: timeMap.map { $0.sourceTime(at: start + ramp) } ?? start + ramp, timeMap: timeMap)
            }
        }
        self.keys = keys
        self.aims = aims
    }

    var isStill: Bool { zooms.isEmpty }

    /// How far into a zoom the camera is at `source`, 0 (not zoomed) to 1 (at the zoom's scale), in proportion as it
    /// eases; between two zooms that merge, at the lower one's scale or more, 1.
    func zoomedIn(at source: TimeInterval) -> Double {
        let time = timeMap?.outputTime(at: source) ?? source
        guard let first = keys.first, let last = keys.last, time > first.time, time < last.time else { return 0 }
        var low = 0, high = keys.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if keys[middle].time <= time { low = middle } else { high = middle - 1 }
        }
        let a = keys[low], b = keys[min(low + 1, keys.count - 1)]
        if a.scale > 1.0001, b.scale > 1.0001 { return 1 }
        let target = max(a.scale, b.scale)
        guard target > 1.0001 else { return 0 }
        return min(1, max(0, log(max(1, state(at: source).scale)) / log(target)))
    }

    /// Where the camera is at `source` (seconds of the recording).
    func state(at source: TimeInterval) -> VideoCameraState {
        let time = timeMap?.outputTime(at: source) ?? source
        guard let first = keys.first, let last = keys.last, time > first.time, time < last.time else { return .still }
        // The last key at or before `time`.
        var low = 0, high = keys.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if keys[middle].time <= time { low = middle } else { high = middle - 1 }
        }
        let a = keys[low], b = keys[min(low + 1, keys.count - 1)]
        let u = b.time > a.time ? Self.ease((time - a.time) / (b.time - a.time)) : 1
        let scale = exp(log(max(1, a.scale)) + (log(max(1, b.scale)) - log(max(1, a.scale))) * u)
        let from = focus(of: a.zoom, at: source), to = focus(of: b.zoom, at: source)
        let blend = a.zoom == b.zoom ? 0 : u
        return VideoCameraState(scale: scale, focus: CGPoint(x: from.x + (to.x - from.x) * blend, y: from.y + (to.y - from.y) * blend))
    }

    private func focus(of index: Int, at time: TimeInterval) -> CGPoint {
        let point: CGPoint
        if let aim = aims[index], let last = aim.last {
            let position = max(0, time - zooms[index].start) * VideoPointerPath.rate
            let lower = Int(position.rounded(.down))
            if lower + 1 < aim.count {
                let a = aim[lower], b = aim[lower + 1], u = CGFloat(position - Double(lower))
                point = CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
            } else { point = last }
        } else {
            point = zooms[index].focus ?? pointer?.position(at: time) ?? CGPoint(x: 0.5, y: 0.5)
        }
        return CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }

    /// Where a zoom following `pointer` aims through its span, from where the pointer is as the camera arrives
    /// (`arrival`, seconds of the recording): held while the pointer stays near the view's middle, eased after it with
    /// a spring timed in the exported video once it nears an edge, and held again once it's back near the middle.
    private static func aim(following pointer: VideoPointerPath, through zoom: VideoZoom, arrival: TimeInterval, timeMap: VideoTimeMap?) -> [CGPoint] {
        let view = 1 / max(1, zoom.scale)
        // The camera can't center nearer an edge than half the view.
        func inside(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, view / 2), 1 - view / 2), y: min(max(point.y, view / 2), 1 - view / 2))
        }
        var aim = inside(pointer.position(at: arrival)), target = aim, velocity = CGPoint.zero, chasing = false
        let step = 1 / VideoPointerPath.rate
        let count = Int(((zoom.end - zoom.start) * VideoPointerPath.rate).rounded(.up)) + 1
        var points: [CGPoint] = []
        points.reserveCapacity(count)
        for frame in 0..<count {
            let time = zoom.start + Double(frame) * step
            if time > arrival {
                let point = pointer.position(at: time)
                let offset = max(abs(point.x - aim.x), abs(point.y - aim.y)) / view
                if !chasing, offset > chaseBeyond { chasing = true }
                if chasing {
                    target = inside(point)
                    if offset < restWithin { chasing = false }
                }
                // Sped up, the spring keeps the exported video's pace.
                let elapsed = step / max(1, timeMap?.rate(at: time) ?? 1)
                (aim.x, velocity.x) = VideoPointerPath.smoothDamp(aim.x, target.x, velocity.x, followTime, elapsed)
                (aim.y, velocity.y) = VideoPointerPath.smoothDamp(aim.y, target.y, velocity.y, followTime, elapsed)
            }
            points.append(aim)
        }
        return points
    }

    /// Smootherstep: starts and settles gently, with no jolt where one move meets the next.
    static func ease(_ value: Double) -> Double {
        let u = min(max(value, 0), 1)
        return u * u * u * (u * (u * 6 - 15) + 10)
    }
}

// MARK: - Layout

/// Where the video sits on the canvas, in pixels with Core Image's bottom-left origin.
struct VideoSceneLayout: Equatable {
    var canvas: CGSize
    /// The video; with a device frame, the phone's screen.
    var content: CGRect
    var cornerRadius: CGFloat
    /// The outside of the device frame around `content`, and its corner radius; nil without one.
    var outer: CGRect?
    var outerRadius: CGFloat = 0

    init(source: CGSize, canvas: CGSize, look: VideoLook) {
        self.canvas = canvas
        let margin = CGFloat(look.padding) * min(canvas.width, canvas.height)
        let room = CGRect(origin: .zero, size: canvas).insetBy(dx: margin, dy: margin)
        if look.framing != .fit, look.device == nil {
            content = room
            cornerRadius = CGFloat(look.roundness) * 0.05 * min(room.width, room.height)
            return
        }
        // The screen and its frame fit together.
        let framed = Self.framed(source, look: look)
        let fit = min(room.width / max(1, framed.width), room.height / max(1, framed.height))
        let size = CGSize(width: source.width * fit, height: source.height * fit)
        content = CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
        if let device = look.device {
            let bezel = PhoneBezel.width(size)
            outer = content.insetBy(dx: -bezel, dy: -bezel)
            cornerRadius = PhoneBezel.screenRadius(size, kind: device.phoneKind)
            outerRadius = cornerRadius + bezel
        } else {
            cornerRadius = CGFloat(look.roundness) * 0.05 * min(size.width, size.height)
        }
    }

    /// `source` with the device frame around it (`PhoneBezel.width` on each side), or as it is without one.
    static func framed(_ source: CGSize, look: VideoLook) -> CGSize {
        guard look.device != nil else { return source }
        let bezel = 0.04 * min(source.width, source.height)
        return CGSize(width: source.width + bezel * 2, height: source.height + bezel * 2)
    }

    /// The canvas for a recording of `source` pixels: its own size (with the device frame around it), or the aspect
    /// ratio's box with the same shorter side.
    static func canvasSize(source: CGSize, look: VideoLook) -> CGSize {
        guard source.width > 0, source.height > 0 else { return source }
        let framed = framed(source, look: look)
        guard let ratio = look.aspect.ratio else { return look.device == nil ? source : CGSize(width: framed.width.rounded(), height: framed.height.rounded()) }
        let short = min(framed.width, framed.height)
        return ratio >= 1 ? CGSize(width: (short * ratio).rounded(), height: short) : CGSize(width: short, height: (short / ratio).rounded())
    }
}

// MARK: - Rendering

/// Draws a recording's frames as its edit presents them. Thread-safe: AVFoundation calls it from its render queues.
final class VideoSceneRenderer: @unchecked Sendable {
    let look: VideoLook
    /// The recording's size in pixels.
    let sourceSize: CGSize
    let camera: VideoCamera
    /// How much of each frame's time the shutter is open for motion blur, 0 for none.
    let motionBlur: Double
    /// The pointer drawn: how, where and in what shape, and the recording's screen points per pixel.
    private struct DrawnPointer {
        let style: VideoCursorStyle; let path: VideoPointerPath; let shapes: VideoPointerShapes; let pointsPerPixel: CGFloat
        /// When each click pressed, in order.
        let presses: [TimeInterval]
        /// Where it's hidden, in order.
        let hides: [VideoPointerHide]
    }
    private let cursor: DrawnPointer?
    /// The clicks to ring, by their time in the exported video, at points of the recording in fractions (origin top left).
    private let rings: (clicks: [(time: TimeInterval, point: CGPoint)], glyph: CIImage, pointsPerPixel: CGFloat)?
    /// The key cards drawn, by their times in the exported video, and the width of the screen recorded in points.
    private struct DrawnKeys {
        struct Card { var start: TimeInterval; var end: TimeInterval; var follows: Bool; var steps: [(time: TimeInterval, text: String)] }
        let style: VideoKeysStyle; let cards: [Card]; let screenWidth: CGFloat
    }
    private let keys: DrawnKeys?
    private let framingPath: VideoPointerPath?
    /// The camera's bubble, when the camera was recorded beside the video and is shown.
    let bubble: VideoBubble?
    /// The parts blurred, pixelated or picked out, drawn on the recording before the zoom.
    let masks: [VideoMask]
    /// The part of the recording kept, in fractions with the origin top left on whole pixels; all of it uncropped.
    let crop: CGRect
    /// The recording's size in pixels once cropped: what the canvas is made around.
    let shownSize: CGSize
    /// How the recording's colors go out: an HDR one is brought into standard range unless the export keeps HDR.
    let range: VideoColorRange
    /// Rings grow and fade in the exported video's time, so a sped-up part doesn't hurry them.
    private let timeMap: VideoTimeMap
    /// The captions drawn into the frames, and how they look: exports only, as the editor draws its preview's over it.
    private let captions: (renderer: CaptionRenderer, style: CaptionStyle)?
    private let lock = NSLock()
    /// By canvas size: the preview and an export draw at different sizes.
    private var layouts: [String: (layout: VideoSceneLayout, backdrop: CIImage)] = [:]
    /// Key cards drawn, by text and size.
    private var keyImages: [String: CIImage] = [:]

    /// `events` give the pointer that zooms follow, and the pointer and clicks drawn when the video has none; `paths`,
    /// made from the same events, saves making the pointer's paths again. `captions` are drawn in when the edit burns
    /// them in (`VideoCaptionOptions.drawsInExports`), without the lines it cuts.
    init(edit: VideoEdit, sourceSize: CGSize, duration: TimeInterval, events: RecordingEvents?, paths: VideoPointerPathCache? = nil,
         range: VideoColorRange = .standard, captions: RecordingCaptions? = nil) {
        self.range = range
        look = edit.look ?? VideoLook()
        motionBlur = edit.motionBlur.isFinite ? min(max(edit.motionBlur, 0), 1) : 0
        self.sourceSize = sourceSize
        let crop = VideoCrop.kept(edit.crop, of: sourceSize)
        self.crop = crop
        shownSize = edit.shownSize(of: sourceSize)
        masks = VideoMask.normalized(edit.masks, duration: duration)
        func path(_ smoothing: TimeInterval) -> VideoPointerPath? {
            if let paths { return paths.path(smoothing: smoothing) }
            return events.flatMap { VideoPointerPath(events: $0, duration: duration, smoothing: smoothing) }
        }
        framingPath = look.framing == .followPointer ? path(0.45)?.within(crop) : nil
        let zooms = VideoZoom.normalized(edit.zooms ?? [], duration: duration)
        let follows = zooms.contains { $0.focus == nil }
        let timeMap = VideoTimeMap(edit: edit, duration: duration)
        self.timeMap = timeMap
        self.captions = captions.flatMap { captions in
            guard let options = edit.captions, options.drawsInExports else { return nil }
            let drawn = CaptionRenderer(captions: captions, timeMap: timeMap)
            return drawn.lines.isEmpty ? nil : (drawn, options.style)
        }
        // Lightly smoothed: the camera's own spring and resting zone take out the rest. It moves over the part kept, so
        // the points it aims at are taken there.
        let framed = zooms.map { zoom -> VideoZoom in
            var zoom = zoom
            zoom.focus = zoom.focus.map { CGPoint(x: min(max(($0.x - crop.minX) / crop.width, 0), 1), y: min(max(($0.y - crop.minY) / crop.height, 0), 1)) }
            return zoom
        }
        camera = VideoCamera(zooms: framed, pointer: follows ? path(0.15)?.within(crop) : nil, timeMap: timeMap, motion: edit.zoomMotion)
        var drawn: DrawnPointer?
        if let style = edit.cursor, style.shows, let events, !events.inVideo.cursor, events.source.frame.width > 0, sourceSize.width > 0,
           let path = path(0.03 + 0.25 * style.smoothing) {
            drawn = DrawnPointer(style: style, path: path, shapes: paths?.shapes ?? VideoPointerShapes(events: events),
                                 pointsPerPixel: CGFloat(events.source.frame.width) / sourceSize.width,
                                 presses: style.pulsesOnClick ? events.clicks.map(\.t).filter(\.isFinite).sorted() : [],
                                 hides: VideoPointerHide.normalized(edit.pointerHides, duration: duration))
        }
        cursor = drawn
        // Step by step: newer compilers give up inferring this as one closure ("failed to produce diagnostic").
        var ringPlan: (clicks: [(time: TimeInterval, point: CGPoint)], glyph: CIImage, pointsPerPixel: CGFloat)?
        if let style = edit.clicks, let events, !events.inVideo.clicks, events.source.frame.width > 0, events.source.frame.height > 0,
           sourceSize.width > 0, let glyph = VideoClickGlyph.image(color: style.color) {
            let width = events.source.frame.width, height = events.source.frame.height
            // Where the click was, which is where a drawn pointer lands for it. Clicks cut or trimmed away ring nowhere.
            let kept = events.clicks.filter { $0.t.isFinite && $0.x.isFinite && $0.y.isFinite && $0.t >= 0 && $0.t <= duration }
                .filter { click in timeMap.parts.contains { $0.contains(click.t) } }
                .sorted { $0.t < $1.t }
            let clicks: [(time: TimeInterval, point: CGPoint)] = kept.map { click in
                (time: timeMap.outputTime(at: click.t), point: CGPoint(x: click.x / width, y: click.y / height))
            }
            if !clicks.isEmpty { ringPlan = (clicks: clicks, glyph: glyph, pointsPerPixel: CGFloat(width) / sourceSize.width) }
        }
        rings = ringPlan
        keys = edit.keys.flatMap { style in
            guard let events, !events.inVideo.keys, events.source.frame.width > 0 else { return nil }
            // Cards cut, trimmed or hidden away show nowhere; a card the next one replaces goes as that comes.
            var cards = VideoKeyCard.cards(events.keys)
                .filter { card in card.start <= duration && timeMap.parts.contains { $0.contains(card.start) } }
                .filter { card in !edit.hiddenKeys.contains { abs($0 - card.start) < 0.0005 } }
                .map { card in
                    let steps = card.steps.map { (time: timeMap.outputTime(at: $0.time), text: $0.text) }
                    return DrawnKeys.Card(start: steps[0].time, end: (steps.last?.time ?? 0) + VideoKeysStyle.holdTime, follows: false, steps: steps)
                }
            for index in cards.indices.dropLast() where cards[index + 1].start < cards[index].end {
                cards[index].end = cards[index + 1].start
                cards[index + 1].follows = true
            }
            return cards.isEmpty ? nil : DrawnKeys(style: style, cards: cards, screenWidth: CGFloat(events.source.frame.width))
        }
        bubble = edit.bubble.flatMap { $0.shows && events?.camera != nil && events?.inVideo.camera == false ? $0 : nil }
    }

    /// Frames are the recording itself: in its own range, nothing around it, no zoom, crop or mask, and no drawn pointer,
    /// rings, keys or captions.
    var isPlain: Bool {
        range == .standard && look.isPlain && camera.isStill && cursor == nil && rings == nil && keys == nil && bubble == nil && masks.isEmpty && !isCropped
            && captions == nil
    }

    /// Whether captions are drawn into the frames.
    var drawsCaptions: Bool { captions != nil }

    /// Whether only part of the recording is kept.
    var isCropped: Bool { crop != CGRect(x: 0, y: 0, width: 1, height: 1) }

    /// The canvas the frames are drawn on at the recording's own scale: around the part kept, as the look shapes it.
    var canvasSize: CGSize { VideoSceneLayout.canvasSize(source: shownSize, look: look) }

    /// Whether something in the frame is worked out for the frame's own time (zooms, a drawn pointer, rings, keys), so
    /// it moves more smoothly at a frame rate above the recording's.
    var movesBetweenFrames: Bool { !camera.isStill || cursor != nil || rings != nil || keys != nil || framingPath != nil }

    /// Whether the recorded keys are drawn.
    var drawsKeys: Bool { keys != nil }

    /// Whether a pointer is drawn.
    var drawsPointer: Bool { cursor != nil }

    /// Whether rings are drawn at the clicks.
    var drawsClicks: Bool { rings != nil }

    func layout(for canvas: CGSize) -> VideoSceneLayout { prepared(canvas).layout }

    private func prepared(_ canvas: CGSize) -> (layout: VideoSceneLayout, backdrop: CIImage) {
        let key = "\(canvas.width)x\(canvas.height)"
        lock.lock(); defer { lock.unlock() }
        if let cached = layouts[key] { return cached }
        let layout = VideoSceneLayout(source: shownSize, canvas: canvas, look: look)
        let entry = (layout, makeBackdrop(layout))
        if layouts.count > 3 { layouts.removeAll() }
        layouts[key] = entry
        return entry
    }

    /// The background with the video's shadow on it, cached by Core Image once drawn.
    private func makeBackdrop(_ layout: VideoSceneLayout) -> CIImage {
        let bounds = CGRect(origin: .zero, size: layout.canvas)
        guard let backdrop = VideoBackdrop.resolve(look.background) else { return framed(CIImage(color: .black).cropped(to: bounds), layout) }
        let colors = backdrop.nsColors.map { CIColor(cgColor: $0.cgColor) }
        var image: CIImage
        if colors.count >= 2 {
            let gradient = CIFilter.smoothLinearGradient()
            gradient.point0 = CGPoint(x: 0, y: bounds.height)
            gradient.point1 = CGPoint(x: bounds.width, y: 0)
            gradient.color0 = colors[0]
            gradient.color1 = colors[1]
            image = gradient.outputImage ?? CIImage(color: colors[0])
            if colors.count >= 3 {
                let glow = CIFilter.radialGradient()
                glow.center = CGPoint(x: bounds.width, y: 0)
                glow.radius0 = 0
                glow.radius1 = Float(max(bounds.width, bounds.height) * 0.85)
                glow.color0 = CIColor(red: colors[2].red, green: colors[2].green, blue: colors[2].blue, alpha: 0.85, colorSpace: colors[2].colorSpace) ?? colors[2]
                glow.color1 = CIColor(red: colors[2].red, green: colors[2].green, blue: colors[2].blue, alpha: 0, colorSpace: colors[2].colorSpace) ?? .clear
                if let output = glow.outputImage { image = output.composited(over: image) }
            }
        } else {
            image = CIImage(color: colors.first ?? .black)
        }
        image = image.cropped(to: bounds)
        if look.shadow > 0 {
            let short = min(bounds.width, bounds.height)
            let shape = CIFilter.roundedRectangleGenerator()
            shape.extent = layout.outer ?? layout.content
            shape.radius = Float(layout.outer == nil ? layout.cornerRadius : layout.outerRadius)
            shape.color = CIColor(red: 0, green: 0, blue: 0, alpha: 0.65 * look.shadow)
            if let shadow = shape.outputImage {
                let blurred = shadow.transformed(by: CGAffineTransform(translationX: 0, y: -(0.003 + 0.01 * look.shadow) * short))
                    .applyingGaussianBlur(sigma: (0.004 + 0.016 * look.shadow) * short)
                image = blurred.composited(over: image).cropped(to: bounds)
            }
        }
        return framed(image, layout).insertingIntermediate(cache: true)
    }

    /// `backdrop` with the look's device frame, if it has one, drawn on it around the screen.
    private func framed(_ backdrop: CIImage, _ layout: VideoSceneLayout) -> CIImage {
        guard let device = look.device, let frame = Self.deviceFrame(device, layout: layout) else { return backdrop }
        return frame.composited(over: backdrop).cropped(to: backdrop.extent)
    }

    /// The device frame around `layout`'s screen, as `PhoneBezel` draws it around a phone screenshot: the screen,
    /// drawn over it, shows through its rounded corners.
    static func deviceFrame(_ device: RecordingEvents.Device, layout: VideoSceneLayout) -> CIImage? {
        guard let outer = layout.outer?.integral, outer.width >= 2, outer.height >= 2, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(outer.width), height: Int(outer.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let shape = PhoneBezel.shape(around: layout.content.offsetBy(dx: -outer.minX, dy: -outer.minY), kind: device.phoneKind)
        context.addPath(shape.outer)
        context.setFillColor(device.color.cgColor)
        context.fillPath()
        context.addPath(shape.edge)
        context.setStrokeColor(PhoneBezel.edgeColor(for: device.color).cgColor)
        context.setLineWidth(shape.edgeWidth)
        context.strokePath()
        return context.makeImage().map { CIImage(cgImage: $0).transformed(by: CGAffineTransform(translationX: outer.minX, y: outer.minY)) }
    }

    /// The frame at `time` (seconds of the recording) for `source`, the recording's frame at that time, on a canvas of
    /// `canvas` pixels, with `camera`'s picture at that time in the bubble (none where there is none). With a `shutter`
    /// (a frame's length in the exported video), what moves while the shutter is open (`motionBlur` of it, centered on
    /// the frame) is blurred by averaging up to `samples` moments across it, the same source frame in each; a frame
    /// where nothing moves is drawn once, as without.
    func image(for source: CIImage, camera picture: CIImage? = nil, at time: TimeInterval, canvas: CGSize, shutter: TimeInterval = 0,
               samples: Int = 8) -> CIImage {
        var frame = scene(range == .toneMapped ? VideoHDR.toneMapped(source) : source, at: time, canvas: canvas, shutter: shutter, samples: samples)
        if let bubble, let picture { frame = drawBubble(bubble, picture, on: frame, rect: bubble.rect(canvas: canvas, zoomed: camera.zoomedIn(at: time))) }
        if let keys { frame = drawKeys(keys, on: frame, at: timeMap.outputTime(at: time), layout: prepared(canvas).layout) }
        // Over everything, sharp: the shutter doesn't blur them.
        guard let captions, let drawn = captions.renderer.overlay(at: time, canvas: canvas, style: captions.style) else { return frame }
        return CIImage(cgImage: drawn.image).transformed(by: CGAffineTransform(translationX: drawn.frame.minX, y: drawn.frame.minY))
            .composited(over: frame).cropped(to: frame.extent)
    }

    /// The bubble's square on `canvas` at `time` (seconds of the recording), in Core Image's bottom-left pixels; nil
    /// without one.
    func bubbleRect(at time: TimeInterval, canvas: CGSize) -> CGRect? { bubble?.rect(canvas: canvas, zoomed: camera.zoomedIn(at: time)) }

    /// `picture` filling the bubble's `rect` (its middle, cut to a square), mirrored if the bubble is, in its shape with
    /// the live bubble's white edge and a soft shadow, over `frame`.
    private func drawBubble(_ bubble: VideoBubble, _ picture: CIImage, on frame: CIImage, rect: CGRect) -> CIImage {
        let extent = picture.extent
        guard rect.width >= 4, extent.width >= 1, extent.height >= 1, !extent.isInfinite else { return frame }
        let side = rect.width
        let fill = side / min(extent.width, extent.height)
        var place = CGAffineTransform(translationX: -extent.midX, y: -extent.midY).concatenating(CGAffineTransform(scaleX: fill, y: fill))
        if bubble.mirrors { place = place.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        place = place.concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
        let face = picture.clampedToExtent().transformed(by: place, highQualityDownsample: true)
        let radius = side * CGFloat(bubble.roundness)
        let edge = max(1, (side * CGFloat(VideoBubble.edge)).rounded())
        func shape(_ rect: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
            let generator = CIFilter.roundedRectangleGenerator()
            generator.extent = rect
            generator.radius = Float(max(0, radius))
            generator.color = color
            return generator.outputImage?.cropped(to: rect) ?? CIImage.empty()
        }
        let inner = rect.insetBy(dx: edge, dy: edge)
        let blend = CIFilter.blendWithAlphaMask()
        blend.inputImage = face.cropped(to: inner)
        blend.backgroundImage = shape(rect, radius: radius, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        blend.maskImage = shape(inner, radius: radius - edge, color: .white)
        let shadow = shape(rect, radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.35))
            .transformed(by: CGAffineTransform(translationX: 0, y: -side * 0.02)).applyingGaussianBlur(sigma: side * 0.035)
        let drawn = (blend.outputImage ?? face.cropped(to: inner)).composited(over: shadow)
        return drawn.composited(over: frame).cropped(to: frame.extent)
    }

    private func scene(_ source: CIImage, at time: TimeInterval, canvas: CGSize, shutter: TimeInterval, samples: Int) -> CIImage {
        // Once, on the recording: each moment of the shutter shows the same masked frame.
        let source = VideoMask.draw(masks, on: source, at: time)
        let (layout, backdrop) = prepared(canvas)
        guard samples > 1, let open = openShutter(at: time, length: shutter * motionBlur) else {
            return frame(source, at: time, layout: layout, backdrop: backdrop, pointerTimes: [time])
        }
        let content = layout.content
        let sourceBounds = CGRect(origin: .zero, size: sourceSize)
        let from = sourceTransform(sourceBounds, at: open.from, content: content), to = sourceTransform(sourceBounds, at: open.to, content: content)
        let corners = [CGPoint(x: sourceBounds.minX, y: sourceBounds.minY), CGPoint(x: sourceBounds.maxX, y: sourceBounds.maxY)]
        let travel = corners.map { hypot($0.applying(from).x - $0.applying(to).x, $0.applying(from).y - $0.applying(to).y) }.max() ?? 0
        let moments = Self.sampleCount(travel, most: samples)
        if moments > 1 {
            // Blurred anyway: sampled plainly, which costs a fraction of Lanczos once per moment.
            return Self.average(open.times(moments).map { frame(source, at: $0, layout: layout, backdrop: backdrop, pointerTimes: [$0], sharp: false) })
        }
        // The camera holds still: only the pointer can move.
        var pointerMoments = 1
        if let start = pointerPosition(at: open.from), let end = pointerPosition(at: open.to) {
            // The pointer's fractions are of the whole recording; the content shows the part kept.
            let scale = CGFloat(camera.state(at: time).scale)
            pointerMoments = Self.sampleCount(hypot((start.x - end.x) * content.width / crop.width, (start.y - end.y) * content.height / crop.height) * scale,
                                              most: samples)
        }
        return frame(source, at: time, layout: layout, backdrop: backdrop, pointerTimes: pointerMoments > 1 ? open.times(pointerMoments) : [time])
    }

    /// The shutter open `length` seconds of the exported video around `time` (seconds of the recording): when it opens
    /// and closes, in the recording, and `n` moments spread evenly across it. nil when it's too short to matter, or
    /// would span a cut, a change of speed or an end of the video.
    private func openShutter(at time: TimeInterval, length: TimeInterval) -> (from: TimeInterval, to: TimeInterval, times: (Int) -> [TimeInterval])? {
        guard length > 0.0001 else { return nil }
        let output = timeMap.outputTime(at: time), map = timeMap
        guard output - length / 2 >= 0, output + length / 2 <= timeMap.duration else { return nil }
        let from = timeMap.sourceTime(at: output - length / 2), to = timeMap.sourceTime(at: output + length / 2)
        guard abs((to - from) - length * timeMap.rate(at: time)) < 0.0005 else { return nil }
        return (from, to, { count in (0..<count).map { map.sourceTime(at: output + length * ((Double($0) + 0.5) / Double(count) - 0.5)) } })
    }

    /// How many moments to average for something that travels `pixels` while the shutter is open: one (no blur) under
    /// 0.75 px, else one each 1.5 px, from 2 to `most`.
    static func sampleCount(_ pixels: CGFloat, most: Int) -> Int {
        guard pixels >= 0.75, most > 1 else { return 1 }
        return min(max(Int((pixels / 1.5).rounded(.up)), 2), most)
    }

    /// The mean of `images`, each counted once in `count` (more than there are, for moments that drew nothing).
    static func average(_ images: [CIImage], count: Int? = nil) -> CIImage {
        guard let first = images.first else { return CIImage.empty() }
        let weight = 1 / CGFloat(max(1, count ?? images.count))
        guard weight < 1 else { return first }
        // Core Image scales the premultiplied color with the alpha, so this weighs the whole pixel.
        let weighted = images.map { $0.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: weight)]) }
        return weighted.dropFirst().reduce(weighted[0]) { sum, image in image.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: sum]) }
    }

    /// `source` scaled and moved by `transform` (no rotation), edges clamped so resampling doesn't pull in the
    /// transparent outside. Enlarged with Lanczos when `sharp`, on the sRGB-encoded values (in linear light it made
    /// Retina text worse): on 12 pt text enlarged 1.5 to 2 times it measured 0.4–1.6 dB closer to the text drawn at that
    /// size than the default bilinear sampling, for about 1 ms more a Retina frame on the mini (`videoSharpnessChecks`).
    static func placed(_ source: CIImage, by transform: CGAffineTransform, sharp: Bool = true) -> CIImage {
        let clamped = source.clampedToExtent()
        let scaleX = hypot(transform.a, transform.b), scaleY = hypot(transform.c, transform.d)
        guard sharp, scaleY > 1.05, transform.b == 0, transform.c == 0, !source.extent.isInfinite else {
            return clamped.transformed(by: transform, highQualityDownsample: true)
        }
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = clamped.cropped(to: source.extent.insetBy(dx: -4, dy: -4)).applyingFilter("CILinearToSRGBToneCurve")
        lanczos.scale = Float(scaleY)
        lanczos.aspectRatio = Float(scaleX / scaleY)
        guard let scaled = lanczos.outputImage else { return clamped.transformed(by: transform, highQualityDownsample: true) }
        return scaled.applyingFilter("CISRGBToneCurveToLinear").transformed(by: CGAffineTransform(translationX: transform.tx, y: transform.ty))
    }

    /// The camera at `state` as a transform of the canvas.
    private func cameraTransform(_ state: VideoCameraState, content: CGRect) -> CGAffineTransform {
        let zoom = CGFloat(state.scale)
        let fixed = state.anchor
        let anchor = CGPoint(x: content.minX + fixed.x * content.width, y: content.maxY - fixed.y * content.height)
        return CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: anchor.x * (1 - zoom), ty: anchor.y * (1 - zoom))
    }

    /// Placement before the zoom, with uniform scaling and bounded panning so a filled canvas never shows outside it.
    private func sourcePlacement(_ extent: CGRect, at time: TimeInterval, content: CGRect) -> CGAffineTransform {
        let kept = CGRect(x: extent.minX + crop.minX * extent.width, y: extent.minY + (1 - crop.maxY) * extent.height,
                          width: crop.width * extent.width, height: crop.height * extent.height)
        let sx = content.width / max(0.0001, kept.width), sy = content.height / max(0.0001, kept.height)
        if look.framing == .fit {
            return CGAffineTransform(translationX: -kept.minX, y: -kept.minY)
                .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                .concatenating(CGAffineTransform(translationX: content.minX, y: content.minY))
        }
        let scale = max(sx, sy)
        let focus = framingPath?.position(at: time) ?? CGPoint(x: 0.5, y: 0.5)
        let width = kept.width * scale, height = kept.height * scale
        let x = min(content.minX, max(content.maxX - width, content.midX - focus.x * width))
        let y = min(content.minY, max(content.maxY - height, content.midY - (1 - focus.y) * height))
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x - kept.minX * scale, ty: y - kept.minY * scale)
    }

    private func sourceTransform(_ extent: CGRect, at time: TimeInterval, content: CGRect) -> CGAffineTransform {
        sourcePlacement(extent, at: time, content: content).concatenating(cameraTransform(camera.state(at: time), content: content))
    }

    /// One moment's frame, the pointer averaged over `pointerTimes`; the picture enlarged with Lanczos when `sharp`.
    private func frame(_ source: CIImage, at time: TimeInterval, layout: VideoSceneLayout, backdrop: CIImage, pointerTimes: [TimeInterval],
                       sharp: Bool = true) -> CIImage {
        let bounds = CGRect(origin: .zero, size: layout.canvas)
        let state = camera.state(at: time)
        let content = layout.content
        let zoom = CGFloat(state.scale)
        let camera = cameraTransform(state, content: content)
        let extent = source.extent
        // The part kept fills the content; the pointer and rings are placed by the whole recording's pixels.
        let kept = isCropped ? CGRect(x: extent.minX + crop.minX * extent.width, y: extent.minY + (1 - crop.maxY) * extent.height,
                                      width: crop.width * extent.width, height: crop.height * extent.height) : extent
        let place = sourcePlacement(extent, at: time, content: content)
        let shown = content.applying(camera)
        var video = Self.placed(isCropped ? source.cropped(to: kept) : source, by: place.concatenating(camera), sharp: sharp).cropped(to: shown)
        if let rings { video = drawRings(rings, on: video, at: timeMap.outputTime(at: time), place: place.concatenating(camera), extent: extent) }
        if let cursor {
            let pointers = pointerTimes.compactMap { pointerImage(cursor, at: $0, place: place.concatenating(camera), extent: extent) }
            if !pointers.isEmpty {
                // A moment with the pointer hidden counts too, as nothing.
                video = Self.average(pointers, count: pointerTimes.count).composited(over: video).cropped(to: video.extent)
            }
        }
        let back = zoom == 1 ? backdrop : backdrop.transformed(by: camera)
        let radius = layout.cornerRadius * zoom
        let composed: CIImage
        if radius >= 0.5 {
            let mask = CIFilter.roundedRectangleGenerator()
            mask.extent = shown
            mask.radius = Float(radius)
            mask.color = .white
            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = video
            blend.backgroundImage = back
            blend.maskImage = mask.outputImage
            composed = blend.outputImage ?? video.composited(over: back)
        } else {
            composed = video.composited(over: back)
        }
        return composed.cropped(to: bounds)
    }

    /// The rings of the clicks of the last moment (`time` in the exported video), each growing from a third of its size
    /// as it fades, as the rings drawn while recording do.
    private func drawRings(_ rings: (clicks: [(time: TimeInterval, point: CGPoint)], glyph: CIImage, pointsPerPixel: CGFloat), on video: CIImage,
                           at time: TimeInterval, place: CGAffineTransform, extent: CGRect) -> CIImage {
        let clicks = rings.clicks
        // The first click whose ring may still show.
        var low = 0, high = clicks.count
        while low < high {
            let middle = (low + high) / 2
            if clicks[middle].time <= time - VideoClickStyle.duration { low = middle + 1 } else { high = middle }
        }
        guard low < clicks.count, clicks[low].time <= time else { return video }
        // Points of the screen recorded, to pixels of the recording, to the canvas (`extent` can be a smaller copy).
        let side = VideoClickStyle.points / max(0.0001, rings.pointsPerPixel) * hypot(place.a, place.c) * extent.width / max(1, sourceSize.width)
        var result = video
        for click in clicks[low...] {
            guard click.time <= time else { break }
            let progress = (time - click.time) / VideoClickStyle.duration
            let grown = 1 - pow(1 - progress, 3)
            let fade = progress < 0.3 ? 1 : 1 - pow((progress - 0.3) / 0.7, 2)
            let scale = side * CGFloat(0.35 + 0.65 * grown) / max(1, rings.glyph.extent.width)
            let center = CGPoint(x: extent.minX + click.point.x * extent.width, y: extent.maxY - click.point.y * extent.height).applying(place)
            var ring = rings.glyph.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            ring = ring.transformed(by: CGAffineTransform(translationX: center.x - ring.extent.midX, y: center.y - ring.extent.midY))
            if fade < 1 { ring = ring.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, fade)))]) }
            result = ring.composited(over: result)
        }
        return result.cropped(to: video.extent)
    }

    /// The key cards showing at `time` (in the exported video) over the canvas, outside the camera: the latest, and the
    /// one it replaces while that fades. A card rises in as the live display's does, and fades out after its last key.
    private func drawKeys(_ keys: DrawnKeys, on picture: CIImage, at time: TimeInterval, layout: VideoSceneLayout) -> CIImage {
        var low = 0, high = keys.cards.count
        while low < high {
            let middle = (low + high) / 2
            if keys.cards[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return picture }
        let content = layout.content
        // Canvas pixels for a point of the screen recorded, before any zoom.
        let scale = content.width / max(1, keys.screenWidth) * CGFloat(keys.style.size)
        let crossFade: TimeInterval = 0.1
        var result = picture
        for index in max(0, low - 2)..<low {
            let card = keys.cards[index]
            let replaced = index + 1 < keys.cards.count && keys.cards[index + 1].follows
            let leaving = time - card.end
            guard leaving < (replaced ? crossFade : VideoKeysStyle.fadeOut) else { continue }
            let entering = card.follows ? 1 : VideoCamera.ease((time - card.start) / VideoKeysStyle.fadeIn)
            var alpha = card.follows ? VideoCamera.ease((time - card.start) / crossFade) : entering
            if leaving > 0 { alpha *= 1 - VideoCamera.ease(leaving / (replaced ? crossFade : VideoKeysStyle.fadeOut)) }
            guard alpha > 0.005, let image = keyCard(card.steps.last { $0.time <= time }?.text ?? card.steps[0].text, scale: scale,
                                                     widest: content.width - 2 * VideoKeysStyle.padding * scale) else { continue }
            let grown = CGFloat(0.96 + 0.04 * entering)
            let rise = (1 - CGFloat(entering)) * 6 * scale
            let margin = VideoKeysStyle.margin * scale, shadow = Self.keyShadow * scale
            let bottom = keys.style.position == .bottom
            let cardY = bottom ? content.minY + margin - rise : content.maxY - margin - VideoKeysStyle.height * scale + rise
            var placed = image.transformed(by: CGAffineTransform(translationX: -image.extent.midX, y: -image.extent.midY)
                .concatenating(CGAffineTransform(scaleX: grown, y: grown))
                .concatenating(CGAffineTransform(translationX: content.midX, y: cardY - shadow + image.extent.height / 2)))
            if alpha < 1 { placed = placed.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha))]) }
            result = placed.composited(over: result)
        }
        return result.cropped(to: picture.extent)
    }

    /// Room around a key card for its shadow, in points of the screen recorded.
    private static let keyShadow: CGFloat = 24

    /// A key card showing `text`, `scale` canvas pixels a point, at most `widest` pixels wide (the start of a longer
    /// text left out), with room for its shadow around it; made once for each text and size.
    private func keyCard(_ text: String, scale: CGFloat, widest: CGFloat) -> CIImage? {
        let key = "\(text)\u{0}\(Int((scale * 100).rounded()))\u{0}\(Int(widest))"
        lock.lock()
        if let cached = keyImages[key] { lock.unlock(); return cached }
        lock.unlock()
        let height = (VideoKeysStyle.height * scale).rounded(), shadow = (Self.keyShadow * scale).rounded()
        let font = Theme.font(VideoKeysStyle.fontSize * scale, .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let padding = VideoKeysStyle.padding * scale
        let room = max(1, widest - 2 * padding)
        if CTLineGetTypographicBounds(line, nil, nil, nil) > room,
           let shorter = CTLineCreateTruncatedLine(line, room, .start, CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))) {
            line = shorter
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let width = max(VideoKeysStyle.minimumWidth * scale, textWidth + 2 * padding).rounded(.up)
        guard height >= 2, let context = CGContext(data: nil, width: Int(width + 2 * shadow), height: Int(height + 2 * shadow), bitsPerComponent: 8,
                                                   bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let card = CGRect(x: shadow, y: shadow, width: width, height: height)
        let shape = CGPath(roundedRect: card, cornerWidth: 14 * scale, cornerHeight: 14 * scale, transform: nil)
        context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 16 * scale, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(shape)
        context.setFillColor(CGColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 0.86))
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.addPath(CGPath(roundedRect: card.insetBy(dx: 0.5 * scale, dy: 0.5 * scale), cornerWidth: 13.5 * scale, cornerHeight: 13.5 * scale, transform: nil))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
        context.setLineWidth(max(1, scale))
        context.strokePath()
        context.textPosition = CGPoint(x: card.midX - textWidth / 2, y: card.midY - (ascent - descent) / 2)
        CTLineDraw(line, context)
        guard let drawn = context.makeImage() else { return nil }
        let image = CIImage(cgImage: drawn)
        lock.lock()
        if keyImages.count > 200 { keyImages.removeAll() }
        keyImages[key] = image
        lock.unlock()
        return image
    }

    /// The pointer as drawn at `time`, on its own; nil while it's hidden.
    private func pointerImage(_ cursor: DrawnPointer, at time: TimeInterval, place: CGAffineTransform, extent: CGRect) -> CIImage? {
        var alpha: CGFloat = 1
        if cursor.style.hidesWhenIdle {
            let resting = cursor.path.restingTime(at: time)
            alpha = CGFloat(1 - VideoCamera.ease((resting - 1.5) / 0.35))
        }
        alpha *= CGFloat(VideoPointerHide.visibility(cursor.hides, at: time))
        guard alpha > 0.01, let glyph = cursor.shapes.glyph(at: time) else { return nil }
        let point = position(of: cursor, at: time)
        let tip = CGPoint(x: extent.minX + point.x * extent.width, y: extent.maxY - point.y * extent.height).applying(place)
        // Canvas pixels for a point of the screen recorded, through the recording's pixels (`extent` can be a smaller
        // copy of the recording: the editor's paused frame).
        let pixelsPerPoint = CGFloat(cursor.style.size) / max(0.0001, cursor.pointsPerPixel) * hypot(place.a, place.c) * extent.width / max(1, sourceSize.width)
        let scale = pixelsPerPoint / glyph.pixelsPerPoint * CGFloat(pulse(cursor.presses, at: time))
        var pointer = glyph.image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        pointer = pointer.transformed(by: CGAffineTransform(translationX: tip.x - glyph.hotSpot.x * scale,
                                                            y: tip.y - (glyph.image.extent.height - glyph.hotSpot.y) * scale))
        if alpha < 1 { pointer = pointer.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)]) }
        return pointer
    }

    /// Where the drawn pointer's tip is at `time` (seconds of the recording), in fractions of the recording with the
    /// origin top left; nil when no pointer is drawn.
    func pointerPosition(at time: TimeInterval) -> CGPoint? { cursor.map { position(of: $0, at: time) } }

    /// How much the drawn pointer is shrunk at `time` by a click; nil when no pointer is drawn.
    func pointerPulse(at time: TimeInterval) -> Double? { cursor.map { pulse($0.presses, at: time) } }

    private func position(of cursor: DrawnPointer, at time: TimeInterval) -> CGPoint {
        let point = cursor.path.position(at: time)
        // The video's last moment, timed in the exported video; at most a quarter of it for a short one.
        let length = min(cursor.style.ending.length, timeMap.duration / 4), left = timeMap.duration - timeMap.outputTime(at: time)
        guard length > 0, left < length else { return point }
        switch cursor.style.ending {
        case .recorded: return point
        case .loop:
            let start = cursor.path.position(at: timeMap.sourceTime(at: 0)), u = CGFloat(VideoCamera.ease(1 - left / length))
            return CGPoint(x: point.x + (start.x - point.x) * u, y: point.y + (start.y - point.y) * u)
        case .freeze:
            return cursor.path.position(at: timeMap.sourceTime(at: timeMap.duration - length))
        }
    }

    /// How much a click has shrunk the pointer at `time`: quickly down to `pulseScale` as it presses, then gently back.
    private func pulse(_ presses: [TimeInterval], at time: TimeInterval) -> Double {
        // The last press at or before `time`.
        var low = 0, high = presses.count
        while low < high {
            let middle = (low + high) / 2
            if presses[middle] <= time { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return 1 }
        let u = (time - presses[low - 1]) / VideoCursorStyle.pulseTime
        guard u < 1 else { return 1 }
        let depth = u < 0.3 ? VideoCamera.ease(u / 0.3) : 1 - VideoCamera.ease((u - 0.3) / 0.7)
        return 1 - (1 - VideoCursorStyle.pulseScale) * depth
    }
}

/// NeatShot's own drawings of the standard pointer shapes (not the system's artwork): dark with a light outline, so
/// they stay sharp at any size and on any background. Shapes without one are drawn from the image recorded with them.
enum VideoPointerGlyph {
    /// An image of a pointer, its hot spot in the image's pixels from the top-left corner, and how many of its pixels
    /// make a point of the screen.
    struct Glyph {
        let image: CIImage
        let hotSpot: CGPoint
        let pixelsPerPoint: CGFloat

        /// From an image recorded with the pointer: `size` and `hotSpot` (from the top-left corner) in points.
        init?(png: Data, size: CGSize, hotSpot: CGPoint) {
            guard size.width > 0, size.height > 0, let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0 else { return nil }
            let scale = CGFloat(image.width) / size.width
            self.init(image: CIImage(cgImage: image), hotSpot: CGPoint(x: hotSpot.x * scale, y: hotSpot.y * scale), pixelsPerPoint: scale)
        }

        init(image: CIImage, hotSpot: CGPoint, pixelsPerPoint: CGFloat) {
            self.image = image; self.hotSpot = hotSpot; self.pixelsPerPoint = pixelsPerPoint
        }
    }

    /// The drawings are on a grid of 4 pixels a unit, 24 units for the arrow's 22 points.
    private static let pixelsPerUnit: CGFloat = 4
    private static let pixelsPerPoint: CGFloat = 96 / 22

    /// NeatShot's drawing of a pointer recorded as `kind` (`RecordingEvents` names the system's shapes), or nil.
    static func glyph(for kind: String?) -> Glyph? {
        switch kind {
        case "arrow": return arrow
        case "iBeam": return iBeam
        case "iBeamVertical": return iBeamVertical
        case "crosshair": return crosshair
        case "pointingHand": return pointingHand
        case "openHand": return openHand
        case "closedHand": return closedHand
        case "resizeLeftRight", "resizeLeft", "resizeRight": return resizeLeftRight
        case "resizeUpDown", "resizeUp", "resizeDown": return resizeUpDown
        default: return nil
        }
    }

    /// The arrow, its tip the hot spot: drawn when nothing says what the pointer looked like.
    static let arrow = draw(width: 18, height: 24, hotSpot: CGPoint(x: 1.5, y: 1.5)) { context in
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 1.5, y: 1.5))
        arrow.addLine(to: CGPoint(x: 1.5, y: 18.5))
        arrow.addLine(to: CGPoint(x: 5.6, y: 14.6))
        arrow.addLine(to: CGPoint(x: 8.4, y: 21))
        arrow.addLine(to: CGPoint(x: 11, y: 19.9))
        arrow.addLine(to: CGPoint(x: 8.3, y: 13.6))
        arrow.addLine(to: CGPoint(x: 13.8, y: 13.6))
        arrow.closeSubpath()
        fill(arrow, in: context)
    }

    /// The text cursor: a bar with flared ends, its middle the hot spot.
    static let iBeam = draw(width: 12, height: 22, hotSpot: CGPoint(x: 6, y: 11)) { context in
        stroke(iBeamPath(width: 12, height: 22), in: context)
    }

    static let iBeamVertical = draw(width: 22, height: 12, hotSpot: CGPoint(x: 11, y: 6)) { context in
        stroke(iBeamPath(width: 12, height: 22).copy(using: [CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)])!, in: context)
    }

    private static func iBeamPath(width: CGFloat, height: CGFloat) -> CGPath {
        let path = CGMutablePath(), middle = width / 2
        for (y, inward) in [(2.5, CGFloat(1)), (height - 2.5, -1)] as [(CGFloat, CGFloat)] {
            path.move(to: CGPoint(x: middle - 3.5, y: y))
            path.addQuadCurve(to: CGPoint(x: middle, y: y + 1.6 * inward), control: CGPoint(x: middle - 0.8, y: y))
            path.addQuadCurve(to: CGPoint(x: middle + 3.5, y: y), control: CGPoint(x: middle + 0.8, y: y))
        }
        path.move(to: CGPoint(x: middle, y: 4.1))
        path.addLine(to: CGPoint(x: middle, y: height - 4.1))
        path.move(to: CGPoint(x: middle - 2.2, y: height / 2))
        path.addLine(to: CGPoint(x: middle + 2.2, y: height / 2))
        return path
    }

    /// A cross with an open middle, the middle the hot spot.
    static let crosshair = draw(width: 22, height: 22, hotSpot: CGPoint(x: 11, y: 11)) { context in
        let path = CGMutablePath()
        for (from, to) in [((11, 2), (11, 8.5)), ((11, 13.5), (11, 20)), ((2, 11), (8.5, 11)), ((13.5, 11), (20, 11))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            path.move(to: CGPoint(x: from.0, y: from.1))
            path.addLine(to: CGPoint(x: to.0, y: to.1))
        }
        stroke(path, in: context)
    }

    /// A hand pointing up, the fingertip the hot spot.
    static let pointingHand = draw(width: 19, height: 23, hotSpot: CGPoint(x: 7, y: 1.6)) { context in
        hand([(5.5, 1, 12.5), (8.5, 6.2, 12.5), (11.5, 7, 13), (14.5, 8.4, 13.5)], thumb: (CGPoint(x: 2.6, y: 11.6), CGPoint(x: 6.4, y: 16.6)),
             palmTop: 10, palmBottom: 21, in: context)
    }

    /// An open hand, for something that can be dragged; the palm the hot spot.
    static let openHand = draw(width: 20, height: 22, hotSpot: CGPoint(x: 10.5, y: 11)) { context in
        hand([(5, 3.2, 12), (8, 1.8, 12), (11, 2.4, 12), (14, 4.6, 12.5)], thumb: (CGPoint(x: 2, y: 9.6), CGPoint(x: 5.8, y: 15.4)),
             palmTop: 10, palmBottom: 20.5, in: context)
    }

    /// A closed hand, for something being dragged; the palm the hot spot.
    static let closedHand = draw(width: 20, height: 20, hotSpot: CGPoint(x: 10.5, y: 11)) { context in
        hand([(5, 6.6, 11.5), (8, 6, 11.5), (11, 6.4, 11.5), (14, 7.6, 12)], thumb: (CGPoint(x: 3, y: 11.4), CGPoint(x: 5.8, y: 14.6)),
             palmTop: 9.5, palmBottom: 18.5, in: context)
    }

    /// Four fingers `(left, top, bottom)` 3 units wide (the last 2.6), a thumb from one point to another, and the palm.
    private static func hand(_ fingers: [(CGFloat, CGFloat, CGFloat)], thumb: (CGPoint, CGPoint), palmTop: CGFloat, palmBottom: CGFloat,
                             in context: CGContext) {
        let path = CGMutablePath()
        for (index, finger) in fingers.enumerated() {
            let width: CGFloat = index == fingers.count - 1 ? 2.6 : 3
            path.addRoundedRect(in: CGRect(x: finger.0, y: finger.1, width: width, height: finger.2 - finger.1), cornerWidth: width / 2, cornerHeight: width / 2)
        }
        let left = fingers[0].0, right = fingers[fingers.count - 1].0 + 2.6
        path.addRoundedRect(in: CGRect(x: left, y: palmTop, width: right - left, height: palmBottom - palmTop), cornerWidth: 3.2, cornerHeight: 3.2)
        let angle = atan2(thumb.1.y - thumb.0.y, thumb.1.x - thumb.0.x), length = hypot(thumb.1.x - thumb.0.x, thumb.1.y - thumb.0.y)
        path.addRoundedRect(in: CGRect(x: 0, y: -1.5, width: length, height: 3), cornerWidth: 1.5, cornerHeight: 1.5,
                            transform: CGAffineTransform(translationX: thumb.0.x, y: thumb.0.y).rotated(by: angle))
        fill(path, in: context)
        // The gaps between the fingers, down to the palm.
        let gaps = CGMutablePath()
        for index in 1..<fingers.count {
            let x = fingers[index].0, top = max(fingers[index - 1].1, fingers[index].1) + 1.2
            gaps.move(to: CGPoint(x: x, y: top))
            gaps.addLine(to: CGPoint(x: x, y: palmTop + 1.4))
        }
        context.addPath(gaps)
        context.setLineWidth(0.5)
        context.setLineCap(.round)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.55))
        context.strokePath()
    }

    /// Arrows pointing both ways along a bar, the middle the hot spot.
    static let resizeLeftRight = draw(width: 24, height: 14, hotSpot: CGPoint(x: 12, y: 7)) { context in fill(doubleArrow, in: context) }
    static let resizeUpDown = draw(width: 14, height: 24, hotSpot: CGPoint(x: 7, y: 12)) { context in
        fill(doubleArrow.copy(using: [CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)])!, in: context)
    }

    private static let doubleArrow: CGPath = {
        let path = CGMutablePath()
        path.addLines(between: [(1.5, 7), (6.5, 2), (6.5, 5.2), (17.5, 5.2), (17.5, 2), (22.5, 7), (17.5, 12), (17.5, 8.8), (6.5, 8.8), (6.5, 12)]
            .map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        return path
    }()

    /// Draws a glyph `width` × `height` units, top down, its hot spot in units.
    private static func draw(width: CGFloat, height: CGFloat, hotSpot: CGPoint, _ body: (CGContext) -> Void) -> Glyph? {
        let pixels = (width: Int(width * pixelsPerUnit), height: Int(height * pixelsPerUnit))
        guard let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixels.height))
        context.scaleBy(x: pixelsPerUnit, y: -pixelsPerUnit)
        body(context)
        guard let image = context.makeImage() else { return nil }
        return Glyph(image: CIImage(cgImage: image), hotSpot: CGPoint(x: hotSpot.x * pixelsPerUnit, y: hotSpot.y * pixelsPerUnit), pixelsPerPoint: pixelsPerPoint)
    }

    /// A filled shape: dark, with a light outline and a soft shadow.
    private static func fill(_ path: CGPath, in context: CGContext) {
        // Shadows are in device pixels, whatever the transform: a little below the shape.
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 5, color: CGColor(gray: 0, alpha: 0.35))
        context.setLineJoin(.round)
        context.addPath(path)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.setLineWidth(2.4)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.drawPath(using: .fillStroke)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.addPath(path)
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fillPath()
    }

    /// Lines: dark, with a light outline and a soft shadow.
    private static func stroke(_ path: CGPath, in context: CGContext) {
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 5, color: CGColor(gray: 0, alpha: 0.35))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.setLineWidth(3.6)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.strokePath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.addPath(path)
        context.setLineWidth(1.5)
        context.setStrokeColor(CGColor(gray: 0.08, alpha: 1))
        context.strokePath()
    }
}

/// What the recorded pointer looked like over a recording, and when it was hidden. Shapes shown for less than
/// `shortest` are skipped, so a pointer passing over a link doesn't flicker.
struct VideoPointerShapes {
    static let shortest: TimeInterval = 0.08
    /// From each time on, the pointer's glyph; nil while it was hidden.
    private let changes: [(time: TimeInterval, glyph: VideoPointerGlyph.Glyph?)]

    /// `changes` are when each shape (`shapes` by id; nil hides the pointer) began showing. With none, the arrow shows
    /// throughout. A recorded shape is drawn as NeatShot's glyph of its kind, or else from its image; one missing from
    /// `shapes`, or that can't be drawn either way, as the arrow.
    init(changes: [(t: TimeInterval, id: Int?)], shapes: [Int: (kind: String?, size: CGSize, hotSpot: CGPoint, png: Data?)]) {
        var glyphs: [Int: VideoPointerGlyph.Glyph] = [:]
        for (id, shape) in shapes {
            // A shape that can't be drawn either way shows as the arrow.
            glyphs[id] = VideoPointerGlyph.glyph(for: shape.kind)
                ?? shape.png.flatMap { VideoPointerGlyph.Glyph(png: $0, size: shape.size, hotSpot: shape.hotSpot) } ?? VideoPointerGlyph.arrow
        }
        let sorted = changes.filter { $0.t.isFinite }.sorted { $0.t < $1.t }
        var kept: [(time: TimeInterval, glyph: VideoPointerGlyph.Glyph?)] = []
        var lastID: Int??
        for (index, change) in sorted.enumerated() {
            let next = index + 1 < sorted.count ? sorted[index + 1].t : .infinity
            // The first shape always counts; a brief one in between doesn't.
            guard kept.isEmpty || next - change.t >= Self.shortest, change.id != lastID else { continue }
            kept.append((change.t, change.id.flatMap { glyphs[$0] ?? VideoPointerGlyph.arrow }))
            lastID = change.id
        }
        if let first = kept.first { kept[0].time = min(first.time, 0) }
        self.changes = kept
    }

    /// The arrow throughout.
    static let arrow = VideoPointerShapes(changes: [], shapes: [:])

    /// The shapes `events` recorded; the arrow throughout for a recording that logged none.
    init(events: RecordingEvents) {
        var shapes: [Int: (kind: String?, size: CGSize, hotSpot: CGPoint, png: Data?)] = [:]
        for shape in events.cursorShapes {
            shapes[shape.id] = (shape.kind?.rawValue, CGSize(width: shape.size.width, height: shape.size.height),
                                CGPoint(x: shape.hotspot.x, y: shape.hotspot.y), Data(base64Encoded: shape.image))
        }
        self.init(changes: events.cursorChanges.map { ($0.t, $0.shape) }, shapes: shapes)
    }

    /// The glyph at `time` (seconds of the recording), or nil while the pointer was hidden.
    func glyph(at time: TimeInterval) -> VideoPointerGlyph.Glyph? {
        guard !changes.isEmpty else { return VideoPointerGlyph.arrow }
        var low = 0, high = changes.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if changes[middle].time <= time { low = middle } else { high = middle - 1 }
        }
        return changes[low].glyph
    }
}

/// A click ring in `VideoClickStyle.points` (4 pixels a point): a thin ring in the click color, lightly filled.
enum VideoClickGlyph {
    static func image(color hex: String) -> CIImage? {
        guard let color = (NSColor(hexString: hex) ?? NSColor(hexString: RecordingOptions().clickColor))?.usingColorSpace(.sRGB) else { return nil }
        let side = Int(VideoClickStyle.points * 4)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // As the recording's rings: inset 4 points, a 3-point line, filled at 18%.
        let ring = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 16, dy: 16)
        context.setFillColor(color.withAlphaComponent(0.18).cgColor)
        context.fillEllipse(in: ring)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(12)
        context.strokeEllipse(in: ring)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}

// MARK: - AVFoundation

/// The kept parts of a recording back to back, with its sound tracks, for the preview and exports, and a click sound
/// at each of `clicks` (seconds of the recording) kept.
struct VideoEditComposition {
    let composition: AVMutableComposition
    let video: AVMutableCompositionTrack
    let audio: [(track: AVMutableCompositionTrack, role: RecordingAudioRole)]
    let clickTrack: AVMutableCompositionTrack?
    /// The camera recorded beside the video, cut and sped up as it is; nil without one, or when none of it is kept.
    let camera: AVMutableCompositionTrack?

    /// `camera` is the camera's track with the part of the video's timeline it covers (`RecordingCameraWriter`).
    init(videoTrack: AVAssetTrack, audioTracks: [(track: AVAssetTrack, role: RecordingAudioRole)], timeMap: VideoTimeMap,
         keeps: (RecordingAudioRole) -> Bool = { _ in true }, clicks: (sound: VideoClickSound.Track, times: [TimeInterval])? = nil,
         camera: (track: AVAssetTrack, range: CMTimeRange)? = nil) throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoExportError.noVideo
        }
        let cameraTrack = camera == nil ? nil : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        var filmed = false
        var pairs: [(source: AVAssetTrack, track: AVMutableCompositionTrack, role: RecordingAudioRole)] = []
        for entry in audioTracks where keeps(entry.role) {
            guard let added = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            pairs.append((entry.track, added, entry.role))
        }
        var at = CMTime.zero
        for (part, rate) in zip(timeMap.parts, timeMap.rates) {
            let range = CMTimeRange(start: CMTime(seconds: part.lowerBound, preferredTimescale: 6000), end: CMTime(seconds: part.upperBound, preferredTimescale: 6000))
            try video.insertTimeRange(range, of: videoTrack, at: at)
            // The camera where it was filmed; before it came on, and after it stopped, nothing.
            if let camera, let cameraTrack {
                let shown = range.intersection(camera.range), end = CMTimeAdd(at, range.duration)
                var filled = at
                if shown.duration > .zero {
                    let start = CMTimeAdd(at, CMTimeSubtract(shown.start, range.start))
                    if start > at { cameraTrack.insertEmptyTimeRange(CMTimeRange(start: at, end: start)) }
                    if (try? cameraTrack.insertTimeRange(shown, of: camera.track, at: start)) != nil {
                        filmed = true
                        filled = CMTimeAdd(start, shown.duration)
                    } else { filled = start }
                }
                if filled < end { cameraTrack.insertEmptyTimeRange(CMTimeRange(start: filled, end: end)) }
            }
            // A sound track shorter than the video simply ends; a part sped up is silent.
            for pair in pairs {
                if rate == 1 { try? pair.track.insertTimeRange(range, of: pair.source, at: at) }
                else { pair.track.insertEmptyTimeRange(CMTimeRange(start: at, duration: range.duration)) }
            }
            if rate == 1 {
                at = CMTimeAdd(at, range.duration)
            } else {
                let played = CMTime(seconds: (part.upperBound - part.lowerBound) / rate, preferredTimescale: 6000)
                composition.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: played)
                at = CMTimeAdd(at, played)
            }
        }
        // Placed in the edited video's time, after the speed-ups are scaled, so a click sounds the same in one.
        var clickTrack: AVMutableCompositionTrack?
        if let clicks, clicks.sound.range.duration > .zero,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let total = composition.duration, length = clicks.sound.range.duration
            var end = CMTime.zero
            for time in clicks.times.filter({ $0.isFinite && timeMap.contains($0) }).sorted() {
                let at = CMTime(seconds: timeMap.outputTime(at: time), preferredTimescale: 48_000)
                // A click still sounding keeps the next from starting over it.
                guard at >= end, CMTimeAdd(at, length) <= total else { continue }
                if at > end { track.insertEmptyTimeRange(CMTimeRange(start: end, end: at)) }
                try? track.insertTimeRange(clicks.sound.range, of: clicks.sound.track, at: at)
                end = CMTimeAdd(at, length)
            }
            if end > .zero { clickTrack = track } else { composition.removeTrack(track) }
        }
        if let cameraTrack, !filmed { composition.removeTrack(cameraTrack) }
        self.camera = filmed ? cameraTrack : nil
        self.composition = composition
        self.video = video
        audio = pairs.map { ($0.track, $0.role) }
        self.clickTrack = clickTrack
    }

    /// The volumes the sound plays at: the recording's tracks at `volume` (0 muted, 1 as recorded, louder through
    /// `VideoAudioGain`), the clicks at `VideoClickSound.volume`.
    func audioMix(volume: (RecordingAudioRole) -> Double) -> AVMutableAudioMix? {
        var inputs = audio.map { entry in
            let parameters = AVMutableAudioMixInputParameters(track: entry.track)
            let level = max(0, volume(entry.role))
            // Louder than recorded through a tap, which keeps the loudest samples from clipping.
            parameters.setVolume(Float(min(1, level)), at: .zero)
            if level > 1.001 { parameters.audioTapProcessor = VideoAudioGain.tap(gain: level) }
            return parameters
        }
        if let clickTrack {
            let parameters = AVMutableAudioMixInputParameters(track: clickTrack)
            parameters.setVolume(VideoClickSound.volume, at: .zero)
            inputs.append(parameters)
        }
        guard !inputs.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = inputs
        return mix
    }

    /// Frames drawn by `scene` at `renderSize` pixels.
    func videoComposition(scene: VideoSceneSource, renderSize: CGSize, framesPerSecond: Int) -> AVMutableVideoComposition {
        let videoComposition = AVMutableVideoComposition()
        switch scene.renderer.range {
        case .standard:
            videoComposition.customVideoCompositorClass = VideoSceneCompositor.self
        case .toneMapped:
            // No colors of its own: asked for Rec. 709, AVFoundation would bring the frames into range itself before
            // the compositor sees them. The compositor tags what it draws.
            videoComposition.customVideoCompositorClass = VideoSceneToneMappingCompositor.self
        case .hdr:
            videoComposition.customVideoCompositorClass = VideoSceneHDRCompositor.self
            videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_2020
            videoComposition.colorTransferFunction = AVVideoTransferFunction_SMPTE_ST_2084_PQ
            videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_2020
        }
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, min(120, framesPerSecond))))
        scene.frameDuration = 1 / Double(max(1, min(120, framesPerSecond)))
        videoComposition.instructions = [VideoSceneInstruction(timeRange: CMTimeRange(start: .zero, duration: composition.duration),
                                                               trackID: video.trackID, cameraTrackID: camera?.trackID, scene: scene)]
        return videoComposition
    }
}

/// NeatShot's click sound, made here rather than recorded: a short bright tick over a soft knock, about as loud as a
/// mouse heard from a desk.
enum VideoClickSound {
    static let length: TimeInterval = 0.04
    static let volume: Float = 0.7

    /// The sound as a file in the temporary folder, written the first time it's asked for.
    static let url: URL? = {
        let folder = FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent("NeatShot Click 1.caf")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let rate = 48_000.0, count = Int(rate * length)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        // The same noise each time, so the sound is too.
        var seed: UInt32 = 0x2545_F491, previous: Float = 0, peak: Float = 0
        for index in 0..<count {
            let t = Double(index) / rate
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(Int32(bitPattern: seed)) / Float(Int32.max)
            // Noise with its low end taken out, gone in a couple of milliseconds: the tick.
            let tick = (noise - previous) * Float(exp(-t / 0.0012))
            previous = noise
            let knock = sin(2 * .pi * 2_300 * t) * exp(-t / 0.003) * 0.5 + sin(2 * .pi * 850 * t) * exp(-t / 0.007) * 0.35
            // The last 5 ms fade to nothing, so the sound never ends in a step.
            let fade = Float(min(1, (length - t) / 0.005))
            samples[index] = (tick * 0.4 + Float(knock)) * fade
            peak = max(peak, abs(samples[index]))
        }
        // Peaks at -6 dBFS.
        for index in 0..<count { samples[index] *= 0.5 / max(0.0001, peak) }
        let partial = folder.appendingPathComponent("NeatShot Click \(UUID().uuidString).caf")
        do {
            let file = try AVAudioFile(forWriting: partial, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        } catch { return nil }
        // Moved into place whole, so a second app never reads it half written.
        if (try? FileManager.default.moveItem(at: partial, to: url)) == nil { try? FileManager.default.removeItem(at: partial) }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()

    /// Only read once loaded, which AVFoundation allows from any thread. The asset is kept: a track doesn't keep it.
    struct Track: @unchecked Sendable { let asset: AVURLAsset; let track: AVAssetTrack; let range: CMTimeRange }

    /// The sound's track, to place at the clicks.
    static func track() async -> Track? {
        guard let url else { return nil }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let range = try? await track.load(.timeRange) else { return nil }
        return Track(asset: asset, track: track, range: range)
    }
}

/// What the compositor draws with. The editor replaces the renderer while it plays, so a change shows at once.
final class VideoSceneSource: @unchecked Sendable {
    private let lock = NSLock()
    private var currentRenderer: VideoSceneRenderer
    let timeMap: VideoTimeMap
    /// The video track's preferred transform, applied to its frames.
    let orientation: CGAffineTransform

    /// A frame's length in the exported video, for motion blur; set by the video composition drawing with it.
    private var currentFrameDuration: TimeInterval = 0
    /// The most moments a blurred frame averages: fewer for the editor's preview, so it plays smoothly.
    let samples: Int

    init(renderer: VideoSceneRenderer, timeMap: VideoTimeMap, orientation: CGAffineTransform = .identity, samples: Int = 8) {
        currentRenderer = renderer; self.timeMap = timeMap; self.orientation = orientation; self.samples = samples
    }

    var frameDuration: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return currentFrameDuration }
        set { lock.lock(); currentFrameDuration = newValue; lock.unlock() }
    }

    var renderer: VideoSceneRenderer {
        get { lock.lock(); defer { lock.unlock() }; return currentRenderer }
        set { lock.lock(); currentRenderer = newValue; lock.unlock() }
    }

    /// The exported video's frame at `time` (output time), with the camera's picture at that time.
    func image(for frame: CIImage, camera: CIImage? = nil, at time: TimeInterval, canvas: CGSize) -> CIImage {
        var source = frame
        if !orientation.isIdentity {
            source = source.transformed(by: orientation)
            source = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY))
        }
        return renderer.image(for: source, camera: camera, at: timeMap.sourceTime(at: time), canvas: canvas, shutter: frameDuration, samples: samples)
    }
}

final class VideoSceneInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    /// The camera's track, drawn in the bubble.
    let cameraTrackID: CMPersistentTrackID?
    let scene: VideoSceneSource

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, cameraTrackID: CMPersistentTrackID? = nil, scene: VideoSceneSource) {
        self.timeRange = timeRange; self.trackID = trackID; self.cameraTrackID = cameraTrackID; self.scene = scene
        requiredSourceTrackIDs = [NSNumber(value: trackID)] + (cameraTrackID.map { [NSNumber(value: $0)] } ?? [])
        super.init()
    }
}

/// Draws each frame with the instruction's `VideoSceneSource` on the GPU, for playback, frame requests and exports alike.
class VideoSceneCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// One Metal-backed context for every compositor; Core Image contexts are thread-safe.
    static let context = CIContext(options: [.cacheIntermediates: false, .name: "NeatShot.VideoScene"])
    private static func pixels(_ format: OSType) -> [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [format], kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable]()]
    }
    private let queue = DispatchQueue(label: "ENShot.VideoScene.render", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0

    /// The frames' colors in and out (see the subclasses).
    class var range: VideoColorRange { .standard }
    /// An HDR recording's frames are read with all ten bits, so its gradients don't band.
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        Self.pixels(Self.range == .standard ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        Self.pixels(Self.range == .hdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA)
    }
    /// An HDR recording's frames come as recorded, for the renderer to bring into range or keep; otherwise AVFoundation
    /// brings them into standard range first, its own way, the white turning gray.
    var supportsHDRSourceFrames: Bool { Self.range != .standard }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        lock.lock(); let started = generation; lock.unlock()
        queue.async { [self] in
            lock.lock(); let cancelled = generation != started; lock.unlock()
            if cancelled { request.finishCancelledRequest(); return }
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? VideoSceneInstruction,
                      let source = request.sourceFrame(byTrackID: instruction.trackID),
                      let output = request.renderContext.newPixelBuffer() else {
                    request.finish(with: VideoExportError.failed(L("The video couldn't be written.")))
                    return
                }
                let size = request.renderContext.size
                // Where the camera wasn't filmed, there's no picture of it.
                let camera = instruction.cameraTrackID.flatMap { request.sourceFrame(byTrackID: $0) }.map { CIImage(cvPixelBuffer: $0) }
                let image = instruction.scene.image(for: CIImage(cvPixelBuffer: source), camera: camera, at: request.compositionTime.seconds, canvas: size)
                CVBufferPropagateAttachments(source, output)
                VideoHDR.tag(output, Self.range)
                let space = VideoHDR.space(Self.range) ?? CVImageBufferGetColorSpace(source)?.takeUnretainedValue() ?? CGColorSpace(name: CGColorSpace.sRGB)!
                Self.context.render(image, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: space)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        lock.lock(); generation += 1; lock.unlock()
    }

    /// A still frame drawn the same way (the editor's paused frame, GIF frames).
    static func render(_ image: CIImage, size: CGSize) -> CGImage? {
        context.createCGImage(image, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

/// An HDR recording's frames drawn in standard range, Rec. 709 (the renderer brings them into range).
final class VideoSceneToneMappingCompositor: VideoSceneCompositor, @unchecked Sendable {
    override class var range: VideoColorRange { .toneMapped }
}

/// An HDR recording's frames drawn in HDR, BT.2020 with the PQ curve, as the recording is.
final class VideoSceneHDRCompositor: VideoSceneCompositor, @unchecked Sendable {
    override class var range: VideoColorRange { .hdr }
}
