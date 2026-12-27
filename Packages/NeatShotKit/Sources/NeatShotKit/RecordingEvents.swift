import Cocoa
import CoreMedia

// What happened while a screen recording ran: the pointer, clicks and keys, on the video's own timeline.
// The video editor reads it for automatic zoom and a smoothed pointer. The engine collects it while recording
// (`RecordingEventLog`, fed by `RecordingInputSource`) and writes it beside the video as `events.json`.

/// A recording's `events.json`. Times are seconds of video: 0 is the first frame and pauses are already cut out, so
/// they match the player's time. Points are relative to the recorded area's top-left corner, x right and y down; they
/// can fall outside the area when the pointer leaves it. A recorded window that moves is followed, so points stay
/// where they are in the video.
struct RecordingEvents: Codable, Equatable {
    static let fileName = "events.json"
    /// Raised only for changes older readers would misread; added fields keep the version. 2: the pointer is no longer
    /// drawn into the video by default, and its shapes are here instead (`cursorShapes`), which a version 1 reader
    /// would replace with a plain arrow.
    static let currentVersion = 2

    struct Size: Codable, Equatable { var width: Double; var height: Double }
    struct Rect: Codable, Equatable { var x: Double; var y: Double; var width: Double; var height: Double }
    enum SourceKind: String, Codable { case display, window, area, phone }
    enum MouseButton: String, Codable { case left, right, other }

    struct Source: Codable, Equatable {
        var kind: SourceKind
        /// The recorded area as recording started, in global screen points with the main display's top-left corner at 0, 0.
        var frame: Rect
        /// The display's backing scale.
        var scale: Double
        /// The video's pixels. Pixels per point are `videoSize.width / frame.width`: less than `scale` when the
        /// codec's size limit made the video smaller.
        var videoSize: Size
        var displayID: UInt32
        var windowID: UInt32?
        var app: String?
        /// The pointer size set in Accessibility settings, 1 to 4; nil in files from before it was written.
        var cursorScale: Double? = nil
        /// The phone a phone recording (`kind` `.phone`) was made of, for the editor's device frame (`PhoneBezel`);
        /// nil for the Mac's screen and in files from before it was written.
        var device: Device? = nil
    }

    /// A phone, as its device frame is drawn: no product artwork, just its kind's shape in a frame color.
    struct Device: Codable, Equatable {
        enum Kind: String, Codable { case iPhone, iPad, android }
        enum FrameColor: String, Codable { case graphite, silver, gold }
        var kind: Kind
        var frameColor: FrameColor
    }

    /// What NeatShot drew into the video itself, so the editor doesn't draw it a second time.
    struct InVideo: Codable, Equatable {
        var cursor: Bool
        var clicks: Bool
        var keys: Bool
        var camera: Bool
    }

    /// Written as `[t, x, y]`: there are many.
    struct CursorSample: Codable, Equatable {
        var t: Double, x: Double, y: Double
        init(t: Double, x: Double, y: Double) { self.t = t; self.x = x; self.y = y }
        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            t = try values.decode(Double.self); x = try values.decode(Double.self); y = try values.decode(Double.self)
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.unkeyedContainer()
            try values.encode(t); try values.encode(x); try values.encode(y)
        }
    }

    struct Click: Codable, Equatable {
        var t: Double
        var x: Double
        var y: Double
        var button: MouseButton
        /// When the button went up; nil when it was still down as the recording ended.
        var end: Double?
        /// 2 for the second click of a double-click.
        var count: Int
    }

    /// A key as the keystroke display shows it ("⌘C", or "A" when every key is shown), live or in the editor. Only while
    /// Show Keystrokes is on and Input Monitoring is allowed; never in a password field.
    struct Key: Codable, Equatable { var t: Double; var text: String }

    /// A stretch of typing: presses of keys that aren't shortcuts, each less than `RecordingEventLog.typingGap` after
    /// the one before. Only when and how many, never which keys; never in a password field. Only while Input
    /// Monitoring is allowed.
    struct Typing: Codable, Equatable { var t: Double; var end: Double; var keys: Int }

    /// The camera, recorded beside the video instead of drawn into it (`RecordingCameraWriter`): `file` is in the
    /// video's folder, on the video's own timeline.
    struct Camera: Codable, Equatable {
        var file: String
        var size: Size
        /// Whether the live bubble showed a mirror image, as it does: drawn the same, the file is flipped. The file is
        /// as the camera sees.
        var mirrored: Bool
        /// The live bubble's shape; nil when not known (a recovered recording).
        var shape: CameraShape?
        /// Where the live bubble was as recording stopped, in the area's top-left points; nil when not known.
        var frame: Rect?
        /// The live bubble's corner radius, as a fraction of its shorter side (0.5 for a circle); nil when not known.
        var cornerRadius: Double?
    }

    /// A moment flagged while recording, with Add Marker on the controls or its shortcut, for the editor to show.
    struct Marker: Codable, Equatable { var t: Double }

    /// A standard pointer, which the editor can draw sharp at any size (`systemCursor`).
    enum CursorKind: String, Codable, CaseIterable {
        case arrow, iBeam, iBeamVertical, pointingHand, openHand, closedHand, crosshair, operationNotAllowed, dragCopy, dragLink,
             contextualMenu, disappearingItem, resizeLeft, resizeRight, resizeLeftRight, resizeUp, resizeDown, resizeUpDown
    }

    struct Point: Codable, Equatable { var x: Double; var y: Double }

    /// What the pointer looked like. `size` and `hotspot` are points, the hotspot from the image's top-left corner;
    /// `image` is a base64 PNG, with two or more pixels per point.
    struct CursorShape: Codable, Equatable {
        var id: Int
        /// The standard pointer it is; nil for any other, and for a kind this version doesn't know.
        var kind: CursorKind?
        var size: Size
        var hotspot: Point
        var image: String

        init(id: Int, kind: CursorKind?, size: Size, hotspot: Point, image: String) {
            self.id = id; self.kind = kind; self.size = size; self.hotspot = hotspot; self.image = image
        }

        private enum CodingKeys: String, CodingKey { case id, kind, size, hotspot, image }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(Int.self, forKey: .id)
            kind = (try? values.decodeIfPresent(CursorKind.self, forKey: .kind)) ?? nil
            size = try values.decode(Size.self, forKey: .size)
            hotspot = try values.decode(Point.self, forKey: .hotspot)
            image = try values.decode(String.self, forKey: .image)
        }
    }

    /// From `t` on, the pointer looks like the shape with the id `shape`; without one it is hidden.
    struct CursorChange: Codable, Equatable { var t: Double; var shape: Int? }

    var version = currentVersion
    var duration: Double
    var framesPerSecond: Int
    var source: Source
    var inVideo: InVideo
    /// What the user chose to show in the result, drawn into the video or by whatever hands it out; nil in files from
    /// before version 2.
    var shows: InVideo?
    var cursor: [CursorSample] = []
    var clicks: [Click] = []
    var keys: [Key] = []
    /// Empty in files from before it was written, and when Input Monitoring isn't allowed.
    var typing: [Typing] = []
    var markers: [Marker] = []
    /// The pointer's looks, each once, and when they changed; the first change is at 0. Both are empty in files from
    /// before version 2, and when the system didn't tell; the editor then draws an arrow.
    var cursorShapes: [CursorShape] = []
    var cursorChanges: [CursorChange] = []
    /// nil when the camera is drawn into the video (`inVideo.camera`) or was off.
    var camera: Camera?
    /// Hex color of the click rings, as Recording Settings had it; nil in files from before it was written.
    var clickColor: String?

    init(duration: Double, framesPerSecond: Int, source: Source, inVideo: InVideo, shows: InVideo? = nil) {
        self.duration = duration; self.framesPerSecond = framesPerSecond; self.source = source; self.inVideo = inVideo; self.shows = shows
    }

    private enum CodingKeys: String, CodingKey {
        case version, duration, framesPerSecond, source, inVideo, shows, cursor, clicks, keys, typing, markers, cursorShapes, cursorChanges, camera
        case clickColor
    }

    /// Lists a newer version may leave out read as empty.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        duration = try values.decode(Double.self, forKey: .duration)
        framesPerSecond = try values.decode(Int.self, forKey: .framesPerSecond)
        source = try values.decode(Source.self, forKey: .source)
        inVideo = try values.decode(InVideo.self, forKey: .inVideo)
        shows = try? values.decodeIfPresent(InVideo.self, forKey: .shows)
        cursor = try values.decodeIfPresent([CursorSample].self, forKey: .cursor) ?? []
        clicks = try values.decodeIfPresent([Click].self, forKey: .clicks) ?? []
        keys = try values.decodeIfPresent([Key].self, forKey: .keys) ?? []
        typing = try values.decodeIfPresent([Typing].self, forKey: .typing) ?? []
        markers = try values.decodeIfPresent([Marker].self, forKey: .markers) ?? []
        cursorShapes = try values.decodeIfPresent([CursorShape].self, forKey: .cursorShapes) ?? []
        cursorChanges = try values.decodeIfPresent([CursorChange].self, forKey: .cursorChanges) ?? []
        // A camera this version can't read is left out, not the whole file.
        camera = (try? values.decodeIfPresent(Camera.self, forKey: .camera)) ?? nil
        clickColor = (try? values.decodeIfPresent(String.self, forKey: .clickColor)) ?? nil
    }

    /// The shape the pointer has at a moment of the video; nil while it is hidden, or when the file has no shapes.
    func cursorShape(at t: Double) -> CursorShape? {
        guard let change = cursorChanges.last(where: { $0.t <= t }) ?? cursorChanges.first, let id = change.shape else { return nil }
        return cursorShapes.first { $0.id == id }
    }

    /// The frame rate the recording was made at, without reading the rest of the file.
    static func framesPerSecond(at url: URL) -> Int? {
        struct Header: Decodable { var version: Int; var framesPerSecond: Int }
        guard let data = try? Data(contentsOf: url), let header = try? JSONDecoder().decode(Header.self, from: data),
              header.version <= currentVersion else { return nil }
        return header.framesPerSecond
    }

    /// nil when the file is missing or damaged, or was written by a newer version this one can't read.
    static func load(from url: URL) -> RecordingEvents? {
        guard let data = try? Data(contentsOf: url), let events = try? JSONDecoder().decode(RecordingEvents.self, from: data),
              events.version <= currentVersion else { return nil }
        return events
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

extension RecordingEvents.CursorKind {
    var systemCursor: NSCursor {
        switch self {
        case .arrow: return .arrow
        case .iBeam: return .iBeam
        case .iBeamVertical: return .iBeamCursorForVerticalLayout
        case .pointingHand: return .pointingHand
        case .openHand: return .openHand
        case .closedHand: return .closedHand
        case .crosshair: return .crosshair
        case .operationNotAllowed: return .operationNotAllowed
        case .dragCopy: return .dragCopy
        case .dragLink: return .dragLink
        case .contextualMenu: return .contextualMenu
        case .disappearingItem: return .disappearingItem
        case .resizeLeft: return .resizeLeft
        case .resizeRight: return .resizeRight
        case .resizeLeftRight: return .resizeLeftRight
        case .resizeUp: return .resizeUp
        case .resizeDown: return .resizeDown
        case .resizeUpDown: return .resizeUpDown
        }
    }
}

// MARK: - Collecting

/// What the pointer and mouse did, from `RecordingInputSource`. Points are in global AppKit coordinates.
enum RecordingInputEvent: Equatable {
    case move(CGPoint)
    case down(RecordingEvents.MouseButton, CGPoint, count: Int)
    case up(RecordingEvents.MouseButton)
    /// The pointer looks different; nil when it was hidden.
    case shape(RecordingCursorShape?)
}

/// Delivers the pointer and the mouse buttons while a recording runs. The handler may be called on any thread.
protocol RecordingInputSource: AnyObject {
    func start(_ handler: @escaping (RecordingInputEvent) -> Void)
    func stop()
}

/// A pointer image read from the system while recording.
struct RecordingCursorShape: Equatable {
    var kind: RecordingEvents.CursorKind?
    /// Points.
    var size: CGSize
    /// From the image's top-left corner, in points.
    var hotspot: CGPoint
    var png: Data
    /// The same for the same picture and hotspot, within one run of the app.
    var fingerprint: Int

    /// nil for a cursor without a picture.
    init?(_ cursor: NSCursor) {
        guard let fingerprint = Self.fingerprint(of: cursor), let bitmap = Self.bitmap(cursor), let image = bitmap.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return nil }
        let size = cursor.image.size
        self.init(kind: Self.closestKind(to: cursor)?.kind, size: size, hotspot: cursor.hotSpot, png: png, fingerprint: fingerprint)
    }

    init(kind: RecordingEvents.CursorKind?, size: CGSize, hotspot: CGPoint, png: Data, fingerprint: Int) {
        self.kind = kind; self.size = size; self.hotspot = hotspot; self.png = png; self.fingerprint = fingerprint
    }

    /// Whether the pointer looks different, without encoding it: drawn at one pixel per point, cheap enough for ten
    /// times a second.
    static func fingerprint(of cursor: NSCursor) -> Int? {
        let size = cursor.image.size
        guard let bitmap = render(cursor.image, width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))),
              let data = bitmap.data else { return nil }
        var hasher = Hasher()
        hasher.combine(size.width); hasher.combine(size.height)
        hasher.combine(cursor.hotSpot.x); hasher.combine(cursor.hotSpot.y)
        hasher.combine(bytes: UnsafeRawBufferPointer(start: data, count: bitmap.bytesPerRow * bitmap.height))
        return hasher.finalize()
    }

    /// The picture at its sharpest, two to four pixels per point.
    private static func bitmap(_ cursor: NSCursor) -> CGContext? {
        let image = cursor.image
        let scale = min(4, max(2, image.representations.map { CGFloat($0.pixelsWide) / max(image.size.width, 1) }.max() ?? 2))
        return render(image, width: Int((image.size.width * scale).rounded()), height: Int((image.size.height * scale).rounded()))
    }

    private static func render(_ image: NSImage, width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 1024, height <= 1024,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return context
    }

    /// The picture squeezed to 16 × 16, for comparing.
    private static func thumbnail(_ image: NSImage) -> [UInt8]? {
        guard let context = render(image, width: 16, height: 16), let data = context.data else { return nil }
        return [UInt8](UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * 16))
    }

    private struct Standard { var kind: RecordingEvents.CursorKind; var aspect: CGFloat; var hotspot: CGPoint; var thumbnail: [UInt8] }

    /// The standard pointers, as this system draws them.
    private static let standards: [Standard] = RecordingEvents.CursorKind.allCases.compactMap { kind in
        let cursor = kind.systemCursor, size = cursor.image.size
        guard size.width > 0, size.height > 0, let thumbnail = RecordingCursorShape.thumbnail(cursor.image) else { return nil }
        return Standard(kind: kind, aspect: size.width / size.height,
                        hotspot: CGPoint(x: cursor.hotSpot.x / size.width, y: cursor.hotSpot.y / size.height), thumbnail: thumbnail)
    }

    /// The standard pointer a cursor looks like: the same proportions and hotspot, and nearly the same picture at any
    /// size (the pointer can be made larger in Accessibility settings). `difference` is 0 for the same picture, 1 at most.
    static func closestKind(to cursor: NSCursor) -> (kind: RecordingEvents.CursorKind, difference: Double)? {
        let size = cursor.image.size
        guard size.width > 0, size.height > 0, let thumbnail = thumbnail(cursor.image) else { return nil }
        let aspect = size.width / size.height
        let hotspot = CGPoint(x: cursor.hotSpot.x / size.width, y: cursor.hotSpot.y / size.height)
        var best: (kind: RecordingEvents.CursorKind, difference: Double)?
        for standard in standards where abs(standard.aspect - aspect) <= 0.08 * standard.aspect
            && abs(standard.hotspot.x - hotspot.x) <= 0.08 && abs(standard.hotspot.y - hotspot.y) <= 0.08 {
            let total = zip(standard.thumbnail, thumbnail).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            let difference = Double(total) / Double(thumbnail.count * 255)
            if difference < 0.06, difference < best?.difference ?? .infinity { best = (standard.kind, difference) }
        }
        return best
    }
}

/// Turns the pointer, read again and again, into `.shape` events: one each time it looks different, the first at once.
/// Each look is encoded once.
final class RecordingCursorTracker {
    private var shapes: [Int: RecordingCursorShape] = [:]
    private var current: Int?
    private var hasStarted = false

    /// nil while the pointer looks as it did; `cursor` is nil when the pointer is hidden.
    func event(for cursor: NSCursor?) -> RecordingInputEvent? {
        let fingerprint = cursor.flatMap(RecordingCursorShape.fingerprint(of:))
        guard !hasStarted || fingerprint != current else { return nil }
        hasStarted = true
        current = fingerprint
        guard let cursor, let fingerprint else { return .shape(nil) }
        if shapes[fingerprint] == nil { shapes[fingerprint] = RecordingCursorShape(cursor) }
        return .shape(shapes[fingerprint])
    }
}

/// Collects a recording's events from any thread, in host time; `events(timeline:…)` puts them on the video's timeline.
final class RecordingEventLog: @unchecked Sendable {
    /// The recorded area in global AppKit coordinates; points are stored relative to its top-left corner at the time.
    private var area: CGRect
    private let lock = NSLock()
    private var moves: [(time: CMTime, point: CGPoint)] = []
    private var downs: [(time: CMTime, point: CGPoint, button: RecordingEvents.MouseButton, count: Int)] = []
    private var ups: [(time: CMTime, button: RecordingEvents.MouseButton)] = []
    private var keys: [(time: CMTime, text: String)] = []
    private var typed: [CMTime] = []
    private var marks: [CMTime] = []
    /// Each look once; a change names its index, nil while the pointer is hidden.
    private var shapes: [RecordingCursorShape] = []
    private var shapeChanges: [(time: CMTime, shape: Int?)] = []
    /// How much of each list `journalChunk()` has handed out.
    private var journaled = (moves: 0, downs: 0, ups: 0, keys: 0, typed: 0, marks: 0, shapes: 0, shapeChanges: 0)
    /// Presses further apart than this are separate stretches of typing.
    static let typingGap = 1.0

    init(area: CGRect) { self.area = area }

    /// The recorded window moved, and the area with it.
    func move(to area: CGRect) { lock.lock(); self.area = area; lock.unlock() }

    /// Top-left based points in the area.
    private func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - area.minX, y: area.maxY - point.y) }

    func record(_ event: RecordingInputEvent, at time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .move(let point):
            let point = local(point)
            // A pointer at rest adds nothing.
            if let last = moves.last?.point, abs(last.x - point.x) < 0.25, abs(last.y - point.y) < 0.25 { return }
            moves.append((time, point))
        case let .down(button, point, count): downs.append((time, local(point), button, count))
        case .up(let button): ups.append((time, button))
        case .shape(let shape):
            let index = shape.map { shape in
                shapes.firstIndex { $0.fingerprint == shape.fingerprint } ?? { shapes.append(shape); return shapes.count - 1 }()
            }
            if let last = shapeChanges.last, last.shape == index { return }
            shapeChanges.append((time, index))
        }
    }

    func key(_ text: String, at time: CMTime) { lock.lock(); keys.append((time, text)); lock.unlock() }

    /// A key that isn't a shortcut was pressed.
    func typed(at time: CMTime) { lock.lock(); typed.append(time); lock.unlock() }

    /// The user flagged this moment (`RecordingEvents.Marker`).
    func mark(at time: CMTime) { lock.lock(); marks.append(time); lock.unlock() }

    /// The events on the video's timeline. The pointer before the first frame or during a pause is where the video
    /// picks up, and looks as it does then; clicks and keys then are left out, as is anything after `duration`.
    func events(timeline: RecordingTimeline, duration: TimeInterval, framesPerSecond: Int, source: RecordingEvents.Source,
                inVideo: RecordingEvents.InVideo, shows: RecordingEvents.InVideo? = nil) -> RecordingEvents {
        lock.lock(); defer { lock.unlock() }
        func ms(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        func tenth(_ value: CGFloat) -> Double { (Double(value) * 10).rounded() / 10 }
        /// A moment that is in the video.
        func shown(_ time: CMTime) -> Double? {
            guard !timeline.isPaused(time), let start = timeline.start, timeline.fileTime(time) >= start,
                  let t = timeline.videoTime(time), t <= duration else { return nil }
            return ms(t)
        }
        var result = RecordingEvents(duration: ms(duration), framesPerSecond: framesPerSecond, source: source, inVideo: inVideo, shows: shows)
        for move in moves {
            guard let t = timeline.videoTime(move.time).map(ms), t <= duration else { continue }
            let sample = RecordingEvents.CursorSample(t: t, x: tenth(move.point.x), y: tenth(move.point.y))
            // Moves cut out with a pause (or made before the first frame) share one time: the last is where the video goes on.
            if result.cursor.last?.t == t { result.cursor[result.cursor.count - 1] = sample } else { result.cursor.append(sample) }
        }
        var pendingUps = ups
        for down in downs {
            let upIndex = pendingUps.firstIndex { $0.button == down.button && $0.time >= down.time }
            let up = upIndex.map { pendingUps.remove(at: $0) }
            guard let t = shown(down.time) else { continue }
            let end = up.flatMap { timeline.videoTime($0.time) }.map { ms(min($0, duration)) }
            result.clicks.append(RecordingEvents.Click(t: t, x: tenth(down.point.x), y: tenth(down.point.y), button: down.button, end: end,
                                                       count: max(1, down.count)))
        }
        result.keys = keys.compactMap { key in shown(key.time).map { RecordingEvents.Key(t: $0, text: key.text) } }
        for t in typed.compactMap(shown).sorted() {
            if let last = result.typing.last, t - last.end < Self.typingGap {
                result.typing[result.typing.count - 1].end = t
                result.typing[result.typing.count - 1].keys += 1
            } else {
                result.typing.append(RecordingEvents.Typing(t: t, end: t, keys: 1))
            }
        }
        result.markers = Array(Set(marks.compactMap(shown))).sorted().map { RecordingEvents.Marker(t: $0) }
        // Like the pointer's position: changes cut out with a pause share one time, and the last one counts.
        for change in shapeChanges {
            guard let t = timeline.videoTime(change.time).map(ms), t <= duration else { continue }
            if result.cursorChanges.last?.t == t { result.cursorChanges.removeLast() }
            if let last = result.cursorChanges.last, last.shape == change.shape { continue }
            result.cursorChanges.append(RecordingEvents.CursorChange(t: t, shape: change.shape))
        }
        let used = Set(result.cursorChanges.compactMap(\.shape))
        result.cursorShapes = shapes.indices.filter(used.contains).map { Self.shape(shapes[$0], id: $0) }
        return result
    }

    private static func shape(_ shape: RecordingCursorShape, id: Int) -> RecordingEvents.CursorShape {
        RecordingEvents.CursorShape(id: id, kind: shape.kind, size: .init(width: shape.size.width, height: shape.size.height),
                                    hotspot: .init(x: shape.hotspot.x, y: shape.hotspot.y), image: shape.png.base64EncodedString())
    }

    // MARK: Journal

    /// What was logged since the last call, for `events.partial`.
    func journalChunk() -> RecordingEventJournal.Chunk {
        lock.lock(); defer { lock.unlock() }
        typealias Chunk = RecordingEventJournal.Chunk
        func seconds(_ time: CMTime) -> Double { time.seconds }
        var chunk = Chunk()
        chunk.moves = moves[journaled.moves...].map { .init(t: seconds($0.time), x: Double($0.point.x), y: Double($0.point.y)) }
        chunk.downs = downs[journaled.downs...].map { .init(t: seconds($0.time), x: Double($0.point.x), y: Double($0.point.y), button: $0.button, count: $0.count) }
        chunk.ups = ups[journaled.ups...].map { .init(t: seconds($0.time), button: $0.button) }
        chunk.keys = keys[journaled.keys...].map { .init(t: seconds($0.time), text: $0.text) }
        chunk.typed = typed[journaled.typed...].map(seconds)
        chunk.marks = marks[journaled.marks...].map(seconds)
        chunk.shapes = (journaled.shapes..<shapes.count).map { Self.shape(shapes[$0], id: $0) }
        chunk.shapeChanges = shapeChanges[journaled.shapeChanges...].map { .init(t: seconds($0.time), shape: $0.shape) }
        journaled = (moves.count, downs.count, ups.count, keys.count, typed.count, marks.count, shapes.count, shapeChanges.count)
        return chunk
    }

    /// The log a crashed recording's `events.partial` held.
    init(journal chunks: [RecordingEventJournal.Chunk]) {
        area = .zero
        func time(_ seconds: Double) -> CMTime { RecordingEventJournal.time(seconds) }
        for chunk in chunks {
            moves += chunk.moves.map { (time: time($0.t), point: CGPoint(x: $0.x, y: $0.y)) }
            downs += chunk.downs.map { (time: time($0.t), point: CGPoint(x: $0.x, y: $0.y), button: $0.button, count: $0.count) }
            ups += chunk.ups.map { (time: time($0.t), button: $0.button) }
            keys += chunk.keys.map { (time: time($0.t), text: $0.text) }
            typed += chunk.typed.map(time)
            marks += chunk.marks.map(time)
            for shape in chunk.shapes where shape.id == shapes.count {
                shapes.append(RecordingCursorShape(kind: shape.kind, size: CGSize(width: shape.size.width, height: shape.size.height),
                                                   hotspot: CGPoint(x: shape.hotspot.x, y: shape.hotspot.y),
                                                   png: Data(base64Encoded: shape.image) ?? Data(), fingerprint: shape.id))
            }
            let known = shapes.count
            shapeChanges += chunk.shapeChanges.map { (time: time($0.t), shape: $0.shape.flatMap { $0 < known ? $0 : nil }) }
        }
    }
}

/// `events.partial`, beside a recording in progress: every two seconds, what the log collected since and the writer's
/// timeline, as a line of JSON. A recording cut short by a crash still gets its `events.json` from it
/// (`RecordingRecovery`); a finished one deletes it.
final class RecordingEventJournal {
    static let fileName = "events.partial"

    /// A line of the file. The first has the header, each later one the events since the line before and the timeline
    /// then. Times are host-clock seconds; points are already relative to the recorded area.
    struct Chunk: Codable {
        struct Header: Codable {
            var framesPerSecond: Int
            var source: RecordingEvents.Source
            var inVideo: RecordingEvents.InVideo
            var shows: RecordingEvents.InVideo?
            var clickColor: String? = nil
        }
        struct Down: Codable { var t: Double; var x: Double; var y: Double; var button: RecordingEvents.MouseButton; var count: Int }
        struct Up: Codable { var t: Double; var button: RecordingEvents.MouseButton }
        struct Timeline: Codable {
            /// File seconds of the first frame.
            var start: Double?
            /// Host seconds, `[start]` for a pause still open.
            var pauses: [[Double]]
        }
        var header: Header?
        var moves: [RecordingEvents.CursorSample] = []
        var downs: [Down] = []
        var ups: [Up] = []
        var keys: [RecordingEvents.Key] = []
        var typed: [Double] = []
        var marks: [Double] = []
        var shapes: [RecordingEvents.CursorShape] = []
        var shapeChanges: [RecordingEvents.CursorChange] = []
        var timeline: Timeline?

        init() {}

        private enum CodingKeys: String, CodingKey { case header, moves, downs, ups, keys, typed, marks, shapes, shapeChanges, timeline }

        /// A list a line from another version doesn't have reads as empty.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            header = try values.decodeIfPresent(Header.self, forKey: .header)
            moves = try values.decodeIfPresent([RecordingEvents.CursorSample].self, forKey: .moves) ?? []
            downs = try values.decodeIfPresent([Down].self, forKey: .downs) ?? []
            ups = try values.decodeIfPresent([Up].self, forKey: .ups) ?? []
            keys = try values.decodeIfPresent([RecordingEvents.Key].self, forKey: .keys) ?? []
            typed = try values.decodeIfPresent([Double].self, forKey: .typed) ?? []
            marks = try values.decodeIfPresent([Double].self, forKey: .marks) ?? []
            shapes = try values.decodeIfPresent([RecordingEvents.CursorShape].self, forKey: .shapes) ?? []
            shapeChanges = try values.decodeIfPresent([RecordingEvents.CursorChange].self, forKey: .shapeChanges) ?? []
            timeline = try values.decodeIfPresent(Timeline.self, forKey: .timeline)
        }
    }

    private let url: URL
    private let queue = DispatchQueue(label: "ENShot.RecordingEventJournal", qos: .utility)
    /// Used on `queue` only.
    private var handle: FileHandle?

    /// Starts the file with its header; nil when it can't be written, and the recording goes on without it.
    init?(folder: URL, header: Chunk.Header) {
        url = folder.appendingPathComponent(Self.fileName)
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
        var first = Chunk()
        first.header = header
        append(first)
    }

    /// Adds a line, on the journal's own queue.
    func append(_ chunk: Chunk) {
        queue.async { [self] in
            guard let handle, var line = try? JSONEncoder().encode(chunk) else { return }
            line.append(0x0A)
            try? handle.write(contentsOf: line)
        }
    }

    /// Lets go of the file after the lines still being written; `deleting` once `events.json` is written.
    func close(deleting: Bool) {
        queue.async { [self] in
            try? handle?.close()
            handle = nil
            if deleting { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Waits for the lines being written (tests).
    func drain() { queue.sync {} }

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 1_000_000_000) }

    /// The events of a recording that stopped without writing `events.json`, for a video `duration` long; nil without
    /// a header, or before the first frame was saved. A line cut short by the crash is left out.
    static func events(at url: URL, duration: TimeInterval) -> RecordingEvents? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let chunks = data.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(Chunk.self, from: Data($0)) }
        guard let header = chunks.first?.header, let saved = chunks.last(where: { $0.timeline != nil })?.timeline,
              let start = saved.start else { return nil }
        let pauses = saved.pauses.compactMap { pause in
            pause.first.map { RecordingTimeline.Pause(start: time($0), end: pause.count > 1 ? time(pause[1]) : nil) }
        }
        let timeline = RecordingTimeline(start: time(start), pauses: pauses)
        var events = RecordingEventLog(journal: chunks).events(timeline: timeline, duration: duration, framesPerSecond: header.framesPerSecond,
                                                               source: header.source, inVideo: header.inVideo, shows: header.shows)
        events.clickColor = header.clickColor
        return events
    }
}

extension RecordingEventJournal.Chunk.Timeline {
    init(_ timeline: RecordingTimeline) {
        start = timeline.start?.seconds
        pauses = timeline.pauses.map { [$0.start.seconds] + ($0.end.map { [$0.seconds] } ?? []) }
    }
}

/// The real pointer: its position about 60 times a second while it moves, its looks ten times a second, and presses
/// and releases in other apps (a click on NeatShot's own controls isn't part of what is recorded).
final class SystemRecordingInput: RecordingInputSource {
    static let interval: DispatchTimeInterval = .microseconds(16_667)
    static let shapeInterval: TimeInterval = 0.1
    private let queue = DispatchQueue(label: "ENShot.RecordingInput", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    /// On the main thread: NSCursor is AppKit.
    private var shapeTimer: Timer?
    private var monitor: Any?
    /// Read and written on `queue` only.
    private var last: CGPoint?

    func start(_ handler: @escaping (RecordingInputEvent) -> Void) {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, let location = CGEvent(source: nil)?.location else { return }
            // Quartz counts from the main display's top-left corner, AppKit from its bottom-left.
            let point = CGPoint(x: location.x, y: CGDisplayBounds(CGMainDisplayID()).height - location.y)
            guard point != self.last else { return }
            self.last = point
            handler(.move(point))
        }
        timer.resume()
        self.timer = timer
        let tracker = RecordingCursorTracker()
        let shapeTimer = Timer(timeInterval: Self.shapeInterval, repeats: true) { _ in
            if let event = tracker.event(for: NSCursor.currentSystem) { handler(event) }
        }
        RunLoop.main.add(shapeTimer, forMode: .common)
        shapeTimer.fire()
        self.shapeTimer = shapeTimer
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            let button: RecordingEvents.MouseButton
            switch event.type {
            case .leftMouseDown, .leftMouseUp: button = .left
            case .rightMouseDown, .rightMouseUp: button = .right
            default: button = .other
            }
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown: handler(.down(button, NSEvent.mouseLocation, count: event.clickCount))
            default: handler(.up(button))
            }
        }
    }

    func stop() {
        timer?.cancel(); timer = nil
        shapeTimer?.invalidate(); shapeTimer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        queue.async { self.last = nil }
    }

    deinit { timer?.cancel(); shapeTimer?.invalidate(); if let monitor { NSEvent.removeMonitor(monitor) } }
}
