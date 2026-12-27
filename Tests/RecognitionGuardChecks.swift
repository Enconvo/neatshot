import Cocoa
import Vision

/// Vision on macOS 27 sometimes never returns from a text reading (`VisionGuard`). Reproduced on the mini with a
/// sideways capture, 3780 × 426 pixels, about once in 600 readings at background priority; every reading after it in
/// the process stalls too. A reading that stalls is left behind, later ones fail at once, and nothing stays held.
func runRecognitionGuardChecks() throws {
    let image = try wideCapture()
    let languages = ["en-US"]
    defer { VisionGuard.performerForTesting = nil; VisionGuard.timeoutForTesting = nil; VisionGuard.resetForTesting() }
    let alone = try CaptureRecognition.recognize(image, languages: languages)
    /// Whether `text` has most of the table's column headers.
    func readsTable(_ text: String) -> Bool { headers(text).count >= 12 }
    check(readsTable(alone.text) && !VisionGuard.hasStalled, "a sideways capture is read (\(headers(alone.text).count) of 24 headers)")

    // Vision that stalls, as it did on the mini. Each call records the priority it ran at.
    let stuck = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var calls: [qos_class_t] = []
    VisionGuard.timeoutForTesting = 1
    VisionGuard.performerForTesting = { _, _ in
        lock.withLock { calls.append(qos_class_self()) }
        stuck.wait()
    }
    func calledCount() -> Int { lock.withLock { calls.count } }
    var started = Date()
    do {
        _ = try CaptureRecognition.recognize(image, languages: languages)
        check(false, "a reading that stalls must fail")
    } catch {
        check(error is RecognitionError && Date().timeIntervalSince(started) < 5 && VisionGuard.hasStalled
              && error.localizedDescription == "Text recognition stopped responding. Quit and reopen NeatShot to read text again.",
              "a reading that stalls fails after the timeout with a clear message (\(error.localizedDescription))")
    }
    // Later readings would stall too: they fail at once, without asking Vision.
    started = Date()
    let again = Result { try CaptureRecognition.recognize(image, languages: languages) }
    let guarded = Result { try CaptureRecognition.perform([VNRecognizeTextRequest()], on: image) }
    check(Date().timeIntervalSince(started) < 0.5 && calledCount() == 1
          && (try? again.get()) == nil && (try? guarded.get()) == nil,
          "after a stall, readings fail at once instead of waiting (\(calledCount()) calls, \(String(format: "%.2f", Date().timeIntervalSince(started))) s)")

    // Indexing keeps its turn: a serial queue whose reading stalled runs the next item.
    VisionGuard.resetForTesting()
    let queue = DispatchQueue(label: "test.recognition", qos: .utility)
    var queued: [Error] = []
    let group = DispatchGroup()
    for _ in 0..<2 {
        queue.async(group: group) {
            do { _ = try CaptureRecognition.recognize(image, languages: languages) } catch { lock.withLock { queued.append(error) } }
        }
    }
    check(group.wait(timeout: .now() + 10) == .success && lock.withLock { queued.count == 2 && queued.allSatisfy { $0 is RecognitionError } }
          && calledCount() == 2, "a stalled reading doesn't hold the queue it ran on")

    // Never below utility: readings at background priority stalled most often. A small image is read in one pass.
    let small = image.cropping(to: CGRect(x: 0, y: 0, width: 600, height: 400)) ?? image
    VisionGuard.resetForTesting()
    VisionGuard.performerForTesting = { _, _ in lock.withLock { calls.append(qos_class_self()) } }
    lock.withLock { calls = [] }
    for qos in [DispatchQoS.QoSClass.background, .utility, .userInitiated] {
        DispatchQueue.global(qos: qos).async(group: group) { _ = try? CaptureRecognition.recognize(small, languages: languages) }
        _ = group.wait(timeout: .now() + 10)
    }
    let priorities = lock.withLock { calls }
    check(priorities == [QOS_CLASS_UTILITY, QOS_CLASS_UTILITY, QOS_CLASS_USER_INITIATED],
          "Vision runs at utility priority or above (\(priorities.map(\.rawValue)))")

    // History after a stall: new captures and the resumed indexing stay unread, quietly, and are read next launch.
    let store = CaptureStore(directory: TestEnv.temporary.appendingPathComponent("guard-history", isDirectory: true))
    VisionGuard.resetForTesting()
    VisionGuard.performerForTesting = { _, _ in stuck.wait() }
    _ = try? CaptureRecognition.recognize(image, languages: languages)
    lock.withLock { calls = [] }
    VisionGuard.performerForTesting = { _, _ in lock.withLock { calls.append(qos_class_self()) } }
    let document = try CaptureDocument(image: image, logicalSize: NSSize(width: image.width / 2, height: image.height / 2))
    try store.save(document)
    var resumed = false
    started = Date()
    CaptureRecognition.resumePendingIndexing(store: store, pause: 0) { resumed = true }
    while !resumed, Date().timeIntervalSince(started) < 10 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    let resumeSeconds = Date().timeIntervalSince(started)
    check(resumed && resumeSeconds < 2 && calledCount() == 0 && store.unrecognizedIDs().count == 1,
          "after a stall, History stops reading quietly and keeps the capture for the next launch (resumed \(resumed) in "
          + String(format: "%.2f s", resumeSeconds) + ", \(calledCount()) readings, \(store.unrecognizedIDs().count) unread)")
    // The next launch: nothing has stalled, and the capture is read.
    VisionGuard.performerForTesting = nil; VisionGuard.timeoutForTesting = nil; VisionGuard.resetForTesting()
    resumed = false
    CaptureRecognition.resumePendingIndexing(store: store, pause: 0) { resumed = true }
    started = Date()
    while !resumed, Date().timeIntervalSince(started) < 60 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    check(store.unrecognizedIDs().isEmpty && ((try? store.entries(matching: "Col").count) ?? 0) == 1,
          "the next launch reads the capture History kept")
    // The readings left behind end late, and nothing waits for them any more.
    for _ in 0..<8 { stuck.signal() }
    Thread.sleep(forTimeInterval: 0.5)

    // Real Vision: History's indexer (utility) beside a reading at background priority, the pair that stalled first.
    var texts: [String] = []
    for _ in 1...12 {
        for qos in [DispatchQoS.QoSClass.utility, .background] {
            DispatchQueue.global(qos: qos).async(group: group) {
                let text = (try? CaptureRecognition.recognize(image, languages: languages).text) ?? ""
                lock.withLock { texts.append(text) }
            }
        }
        guard group.wait(timeout: .now() + 120) == .success else { check(false, "two readings at once finish"); return }
    }
    check(texts.count == 24 && texts.allSatisfy(readsTable), "two readings at once both finish, round after round")
}

/// The column numbers of the "Col NN" headers in `text`.
private func headers(_ text: String) -> Set<Int> {
    guard let pattern = try? NSRegularExpression(pattern: #"col\s*(\d{1,2})"#, options: .caseInsensitive) else { return [] }
    return Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
        Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }
    })
}

/// A sideways capture of a wide table: 3780 × 426 pixels, column headers and rows of figures.
private func wideCapture() throws -> CGImage {
    let width = 3780, height = 426
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CaptureError.imageUnavailable
    }
    context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    // Vision reads a wide image scaled down to its working size, so the text is large.
    let header = NSFont.systemFont(ofSize: 40, weight: .semibold), body = NSFont.monospacedDigitSystemFont(ofSize: 34, weight: .regular)
    for column in 0..<24 {
        let x = CGFloat(12 + column * 157)
        ("Col \(String(format: "%02d", column + 1))" as NSString).draw(at: NSPoint(x: x, y: CGFloat(height - 60)),
                                                                     withAttributes: [.font: header, .foregroundColor: NSColor.black])
        for row in 0..<5 {
            ("\((column + 1) * 37 + row * 11)" as NSString).draw(at: NSPoint(x: x, y: CGFloat(height - 140 - row * 64)),
                                                                withAttributes: [.font: body, .foregroundColor: NSColor.darkGray])
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let image = context.makeImage() else { throw CaptureError.imageUnavailable }
    return image
}
