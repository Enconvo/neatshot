import CoreImage
import Foundation

/// Readies the video editor's drawing while a finished recording waits on its quick card. Core Image's first frame in
/// the editor's look loads its Metal device, compiles the kernels and loads the shadow's blur: in the test run on the
/// mini, the editor's first open took 413 ms from loading a recording to showing it, and 118 ms after this.
/// Once a launch, in the background, and not while a recording is going.
enum EditorWarmUp {
    private static let lock = NSLock()
    private static var done = false

    #if DEBUG
    static var isDoneForTesting: Bool { lock.withLock { done } }
    static func resetForTesting() { lock.withLock { done = false } }
    #endif

    /// `completion` is called once it's done, on a background queue, or at once when there was nothing to do.
    static func run(completion: (() -> Void)? = nil) {
        guard !RecordingWriter.isRecordingNow() else { completion?(); return }
        let first = lock.withLock { () -> Bool in
            guard !done else { return false }
            done = true
            return true
        }
        guard first else { completion?(); return }
        DispatchQueue.global(qos: .utility).async {
            defer { completion?() }
            let size = CGSize(width: 640, height: 400), canvas = CGSize(width: 320, height: 200)
            let frame = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(origin: .zero, size: size))
            // As recorded, then on a backdrop with rounded corners and a shadow, as the looks draw it.
            for look in [VideoLook(), VideoLook.presets[1].look] {
                var edit = VideoEdit()
                edit.look = look
                let renderer = VideoSceneRenderer(edit: edit, sourceSize: size, duration: 1, events: nil)
                _ = VideoSceneCompositor.render(renderer.image(for: frame, at: 0, canvas: canvas, shutter: 1.0 / 30), size: canvas)
            }
        }
    }
}
