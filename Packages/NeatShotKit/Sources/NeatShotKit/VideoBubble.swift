import AVFoundation

// The camera recorded beside the video (`RecordingCameraWriter`), drawn by the editor and exports as a bubble over the
// finished frame (`VideoSceneRenderer`), carried as a second video track of the edit's composition.

/// The camera recorded beside the video (`RecordingEvents.Camera`), drawn as a bubble over the finished frame, outside
/// the zoom: zooms never move or magnify it, and while zoomed in it shrinks to `zoomedSize` of itself, toward its corner.
struct VideoBubble: Codable, Equatable {
    var shows = true
    /// Its middle, in fractions of the canvas with the origin top left.
    var center = CGPoint(x: 0.86, y: 0.8)
    /// Its side, as a fraction of the canvas's shorter side.
    var size = 0.24
    var shape = CameraShape.circle
    /// The corner radius as a fraction of its side, as the live bubble had it; nil for `shape`'s. Choosing a shape
    /// clears it.
    var cornerRadius: Double?
    /// Drawn as a mirror image, as the live bubble shows it.
    var mirrors = true
    /// Its size while zoomed in, as a fraction of `size`.
    var zoomedSize = 0.7

    static let sizes = 0.1...0.5
    static let zoomedSizes = 0.4...1.0
    /// The space between a bubble in a corner and the canvas's edges, as a fraction of the shorter side.
    static let margin = 0.035
    /// The live bubble's white edge, as a fraction of its side.
    static let edge = 3.0 / 180

    enum Corner: Int, CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    private enum CodingKeys: String, CodingKey { case shows, center, size, shape, cornerRadius, mirrors, zoomedSize }

    init() {}

    /// The bubble as it showed while recording `area` (points): where it was as recording stopped, its size, shape
    /// and mirroring.
    init(recorded camera: RecordingEvents.Camera, area: CGSize) {
        shape = camera.shape ?? .circle
        cornerRadius = camera.cornerRadius.flatMap { $0.isFinite ? min(max($0, 0), 0.5) : nil }
        mirrors = camera.mirrored
        guard let frame = camera.frame, area.width > 0, area.height > 0, frame.width > 0 else { return }
        size = min(max(frame.width / min(area.width, area.height), Self.sizes.lowerBound), Self.sizes.upperBound)
        center = CGPoint(x: min(max((frame.x + frame.width / 2) / area.width, 0), 1), y: min(max((frame.y + frame.height / 2) / area.height, 0), 1))
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            let value = (try? values.decodeIfPresent(Double.self, forKey: key)) ?? fallback
            return value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        shows = (try? values.decodeIfPresent(Bool.self, forKey: .shows)) ?? true
        if let point = try? values.decodeIfPresent(CGPoint.self, forKey: .center), point.x.isFinite, point.y.isFinite {
            center = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        }
        size = number(.size, 0.24, Self.sizes)
        shape = (try? values.decodeIfPresent(CameraShape.self, forKey: .shape)) ?? .circle
        cornerRadius = (try? values.decodeIfPresent(Double.self, forKey: .cornerRadius)).flatMap { $0 }.flatMap { $0.isFinite ? min(max($0, 0), 0.5) : nil }
        mirrors = (try? values.decodeIfPresent(Bool.self, forKey: .mirrors)) ?? true
        zoomedSize = number(.zoomedSize, 0.7, Self.zoomedSizes)
    }

    /// Its corner radius as a fraction of its side.
    var roundness: Double { cornerRadius ?? shape.cornerFraction }

    /// Its square on `canvas` (pixels, Core Image's bottom-left origin) at `zoomed` of the way into a zoom: kept inside
    /// the canvas, shrinking toward the corner it's nearest.
    func rect(canvas: CGSize, zoomed: Double = 0) -> CGRect {
        let short = min(canvas.width, canvas.height)
        let full = CGFloat(size) * short
        let side = (full * CGFloat(1 - (1 - zoomedSize) * min(max(zoomed, 0), 1))).rounded()
        let x = min(max(center.x * canvas.width - full / 2, 0), max(0, canvas.width - full))
        let y = min(max((1 - center.y) * canvas.height - full / 2, 0), max(0, canvas.height - full))
        return CGRect(x: (center.x > 0.5 ? x + full - side : x).rounded(), y: (center.y < 0.5 ? y + full - side : y).rounded(), width: side, height: side)
    }

    /// Moved as little as keeps all of it on `canvas`.
    func clamped(canvas: CGSize) -> VideoBubble {
        let short = min(canvas.width, canvas.height)
        let x = min(0.5, CGFloat(size) * short / 2 / max(1, canvas.width)), y = min(0.5, CGFloat(size) * short / 2 / max(1, canvas.height))
        var copy = self
        copy.center = CGPoint(x: min(max(center.x, x), 1 - x), y: min(max(center.y, y), 1 - y))
        return copy
    }

    /// The corner it's in, if it sits where `place(in:canvas:)` puts it.
    func corner(canvas: CGSize) -> Corner? {
        Corner.allCases.first { corner in
            let placed = place(in: corner, canvas: canvas)
            return abs(placed.x - center.x) < 0.005 && abs(placed.y - center.y) < 0.005
        }
    }

    /// Where its middle goes to sit in `corner` of `canvas`, `margin` from the edges.
    func place(in corner: Corner, canvas: CGSize) -> CGPoint {
        let short = min(canvas.width, canvas.height)
        let inset = CGFloat(Self.margin + size / 2) * short
        let x = inset / max(1, canvas.width), y = inset / max(1, canvas.height)
        switch corner {
        case .topLeft: return CGPoint(x: x, y: y)
        case .topRight: return CGPoint(x: 1 - x, y: y)
        case .bottomLeft: return CGPoint(x: x, y: 1 - y)
        case .bottomRight: return CGPoint(x: 1 - x, y: 1 - y)
        }
    }
}

/// The camera's pictures by the recording's time, for frames drawn one at a time (the editor's paused frame, GIFs):
/// none outside the part of the video it was filmed in.
final class VideoBubbleFrames: @unchecked Sendable {
    private let generator: AVAssetImageGenerator
    private let range: CMTimeRange

    init(asset: AVAsset, range: CMTimeRange, tolerance: CMTime = CMTime(value: 1, timescale: 60)) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        self.range = range
    }

    /// The picture at `time` (seconds of the recording); nil where the camera wasn't filmed.
    func frame(at time: TimeInterval) async -> CGImage? {
        let moment = CMTime(seconds: time, preferredTimescale: 6000)
        guard moment >= range.start, moment <= range.end else { return nil }
        return try? await generator.image(at: moment).image
    }

    func cancel() { generator.cancelAllCGImageGeneration() }
}
