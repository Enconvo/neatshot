import Cocoa

/// Text read in helper processes (`RecognitionHelper`): this test binary is the helper too (`--recognize`, see
/// Tests/main.swift). A helper that stalls, hangs or closes its output is killed and the reading done again in a new
/// one; helpers leave when they're idle and when the app is gone.
func runRecognitionHelperChecks() throws {
    RecognitionHelper.startTracingReadings()
    defer {
        RecognitionHelper.stopTracingReadings()
        RecognitionHelper.resetForTesting()
        RecognitionHelper.watchdogForTesting = nil; RecognitionHelper.buildForTesting = nil; RecognitionHelper.helperEnvironmentForTesting = [:]
    }
    RecognitionHelper.resetForTesting()
    let languages = ["en-US"]
    let image = try helperTextImage(width: 1400, height: 420)
    func seconds(_ work: () throws -> Void) rethrows -> String {
        let started = Date()
        try work()
        return String(format: "%.0f ms", Date().timeIntervalSince(started) * 1000)
    }
    var here: CaptureRecognitionResult!
    let firstHere = try seconds { here = try CaptureRecognition.recognizeHere(image, languages: languages, cancellation: RecognitionCancellation()) }
    let warmHere = try seconds { _ = try CaptureRecognition.recognizeHere(image, languages: languages, cancellation: RecognitionCancellation()) }
    func read(_ image: CGImage, cancellation: RecognitionCancellation? = nil) throws -> CaptureRecognitionResult {
        try CaptureRecognition.recognize(image, languages: languages, cancellation: cancellation)
    }
    func reader() -> pid_t? { RecognitionHelper.lastReadingForTesting?.pid }

    var helped: CaptureRecognitionResult!
    let firstHelped = try seconds { helped = try read(image) }
    let warmHelped = try seconds { _ = try read(image) }
    print("TIMING: text reading 1400×420, here first \(firstHere), again \(warmHere); in a new helper \(firstHelped)"
          + " (started in \(String(format: "%.0f ms", (RecognitionHelper.lastStartForTesting ?? 0) * 1000))), again \(warmHelped)")
    let first = reader() ?? 0
    check(RecognitionHelper.isAvailable && first > 0 && first != getpid() && !here.text.isEmpty && helped.text == here.text,
          "a helper process reads the text, as reading here does (\(helped.blocks.count) blocks)")
    let successfulTrace = RecognitionHelper.readingTraceForTesting
    check(successfulTrace.contains { $0.phase == "send" && $0.width == image.width && $0.height == image.height }
          && successfulTrace.contains { $0.phase == "result" && $0.elapsed >= 0 && $0.budget > 0 },
          "opt-in reading diagnostics record helper stages, dimensions and elapsed time")
    let traceFile = TestEnv.output.appendingPathComponent("recognition-helper-trace.json")
    RecognitionHelper.writeReadingTrace(to: traceFile)
    let traceText = try String(contentsOf: traceFile, encoding: .utf8)
    func strings(in value: Any) -> [String] {
        if let text = value as? String { return [text] }
        if let fields = value as? [String: Any] { return fields.values.flatMap { strings(in: $0) } }
        if let items = value as? [Any] { return items.flatMap { strings(in: $0) } }
        return []
    }
    let recordedStrings = strings(in: try JSONSerialization.jsonObject(with: Data(traceText.utf8)))
    let privateText = [here.text] + here.blocks.flatMap(\.lines)
    check(!privateText.contains(where: recordedStrings.contains) && !traceText.contains(TestEnv.temporary.path) && !traceText.contains("base64"),
          "reading diagnostics exclude recognized text, image data and source paths")
    _ = try read(image)
    check(reader() == first, "the next reading goes to the same helper")

    for (qos, expected) in [(DispatchQoS.QoSClass.background, QOS_CLASS_UTILITY), (.userInitiated, QOS_CLASS_USER_INITIATED)] {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: qos).async { _ = try? read(image); done.signal() }
        _ = done.wait(timeout: .now() + 30)
        check(RecognitionHelper.lastReadingForTesting?.qos == expected.rawValue,
              "a reading asked for at \(qos) runs at \(expected.rawValue) in the helper (\(RecognitionHelper.lastReadingForTesting?.qos ?? 0))")
    }

    // The ways a helper fails: each is killed, and a new one reads.
    for (behavior, what) in [("stall", "stalls"), ("hang", "stops answering"), ("close", "closes its output mid-answer")] {
        RecognitionHelper.watchdogForTesting = behavior == "stall" ? nil : 2
        RecognitionHelper.testBehaviorsForTesting = [behavior]
        let old = reader() ?? 0, started = Date()
        let result = Result { try read(image) }
        let seconds = Date().timeIntervalSince(started)
        check((try? result.get())?.text == here.text && reader() != old && gone(old, within: 2) && seconds < 12,
              "a helper that \(what) is killed and the reading done in a new one (\(String(format: "%.1f", seconds)) s)")
        // Given as long as a first reading, so text Vision prepares once can finish being prepared.
        check(RecognitionHelper.sentWarmForTesting.suffix(2) == [true, false],
              "the reading done again after a helper \(what) waits as long as a first one (\(RecognitionHelper.sentWarmForTesting.suffix(2)))")
    }
    RecognitionHelper.watchdogForTesting = nil
    let recoveryTrace = RecognitionHelper.readingTraceForTesting
    check(recoveryTrace.contains { $0.phase == "stalled" }
          && recoveryTrace.contains { $0.phase == "watchdog" }
          && recoveryTrace.contains { $0.phase == "send" && $0.afterStall && !$0.warm }
          && recoveryTrace.contains { $0.phase == "result" && $0.afterStall },
          "reading diagnostics distinguish a Vision stall, an unresponsive helper and a successful cold-budget retry")

    // Stalled twice: a clear error, and History waits for the next launch; a reading that works ends that.
    RecognitionHelper.testBehaviorsForTesting = ["stall", "stall"]
    do {
        _ = try read(image)
        check(false, "a reading that stalls in two helpers must fail")
    } catch {
        let notResponding = { if case .notResponding? = error as? RecognitionError { return true }; return false }()
        check(notResponding && RecognitionHelper.keepsStalling && CaptureRecognition.readingsStall
              && error.localizedDescription == "Text recognition stopped responding. Try again.",
              "a reading that stalls in two helpers fails with a clear message, and History stops reading (\(error.localizedDescription))")
    }
    // Copy recognized text at once says so too.
    RecognitionHelper.testBehaviorsForTesting = ["stall", "stall"]
    var copied: String??
    InstantText.copy(image, settings: TestEnv.settings, clipboard: ClipboardRequest()) { copied = .some($0) }
    let copyDeadline = Date() + 30
    while copied == nil, Date() < copyDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    check(copied == .some(nil) && Toast.lastMessageForTesting == L("Couldn't recognize text")
          && Toast.detailForTesting == L("Text recognition stopped responding. Try again."),
          "copying the text at once says text recognition stopped responding (\(Toast.detailForTesting ?? "no detail"))")
    _ = try read(image)
    check(!RecognitionHelper.keepsStalling && !CaptureRecognition.readingsStall, "a reading that works again lets History read again")

    // Large pixels go through a file in the caches folder, which is gone afterwards, also when the helper was killed.
    // Only files from here count: a run killed mid-reading leaves one, which the app clears after an hour.
    let leftBefore = Set(spilledFiles())
    let large = try helperTextImage(width: 2400, height: 1800)
    let largeText = try read(large).text
    check(RecognitionHelper.lastReadingForTesting?.viaFile == true && largeText.contains("Line 01") && Set(spilledFiles()).isSubset(of: leftBefore),
          "a large image reaches the helper through a file, deleted once read")
    RecognitionHelper.watchdogForTesting = 2
    RecognitionHelper.testBehaviorsForTesting = ["hang", "hang"]
    _ = try? read(large)
    check(Set(spilledFiles()).isSubset(of: leftBefore), "the file is deleted when its helpers were killed")
    RecognitionHelper.watchdogForTesting = nil

    // Cancelled: at once, and the helper reads the next one.
    RecognitionHelper.testBehaviorsForTesting = ["slow"]
    let cancellation = RecognitionCancellation()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancellation.cancel() }
    var started = Date()
    let cancelled = Result { try read(image, cancellation: cancellation) }
    let cancelledAfter = Date().timeIntervalSince(started), cancelledIn = RecognitionHelper.lastSentToForTesting
    _ = try read(image)
    check((try? cancelled.get()) == nil && cancelledAfter < 3 && reader() == cancelledIn,
          "a cancelled reading ends in \(String(format: "%.1f", cancelledAfter)) s, and its helper reads the next one")

    // Readings at once: two helpers, and a third reading waits its turn. The main thread keeps going meanwhile.
    RecognitionHelper.testBehaviorsForTesting = ["slow", "slow", "slow"]
    let lock = NSLock()
    var texts: [String] = []
    let group = DispatchGroup()
    for _ in 0..<3 {
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let text = (try? read(image).text) ?? ""
            lock.withLock { texts.append(text) }
        }
    }
    var ticks = 0
    started = Date()
    while group.wait(timeout: .now()) == .timedOut, Date().timeIntervalSince(started) < 30 {
        DispatchQueue.main.async { ticks += 1 }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    check(lock.withLock { texts.count == 3 && texts.allSatisfy { $0 == here.text } } && RecognitionHelper.mostBusyForTesting == 2
          && RecognitionHelper.idlePIDsForTesting.count <= 2 && ticks > 10,
          "three readings at once use at most two helpers, and the main thread keeps running (\(ticks) turns)")

    // Another build answers (an update replaced the app): text is read here.
    RecognitionHelper.resetForTesting()
    RecognitionHelper.buildForTesting = "another build"
    let elsewhere = try read(image)
    check(elsewhere.text == here.text && RecognitionHelper.unavailableForTesting != nil && !RecognitionHelper.isAvailable,
          "when a helper is another build, text is read in this process")
    RecognitionHelper.buildForTesting = nil
    RecognitionHelper.resetForTesting()
    check(RecognitionHelper.isAvailable, "helpers are used again once that's over")

    // Idle helpers leave by themselves, and a new one starts for the next reading.
    RecognitionHelper.helperEnvironmentForTesting = ["ENSHOT_RECOGNIZE_IDLE": "1"]
    _ = try read(image)
    let idle = reader() ?? 0
    check(gone(idle, within: 4), "an idle helper exits by itself")
    _ = try read(image)
    check((reader() ?? idle) != idle, "the next reading starts a new helper")
    RecognitionHelper.helperEnvironmentForTesting = [:]
    RecognitionHelper.resetForTesting()

    // The app quits (here: is killed): its helper is gone within 2 s.
    let parent = Process()
    parent.executableURL = Bundle.main.executableURL
    parent.arguments = ["--recognize", "--parent-for-testing"]
    let output = Pipe()
    parent.standardOutput = output
    try parent.run()
    let line = readLine(from: output.fileHandleForReading, within: 30)
    let orphan = line.flatMap { $0.hasPrefix("helper ") ? pid_t($0.dropFirst(7)) : nil } ?? 0
    kill(parent.processIdentifier, SIGKILL)
    parent.waitUntilExit()
    check(orphan > 0 && gone(orphan, within: 2), "a helper doesn't outlive the app that started it (\(line ?? "no helper"))")
}

/// Whether `pid` has exited (and been collected) within `seconds`.
private func gone(_ pid: pid_t, within seconds: TimeInterval) -> Bool {
    guard pid > 0 else { return false }
    let deadline = Date() + seconds
    while Date() < deadline {
        if kill(pid, 0) != 0, errno == ESRCH { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return false
}

private func spilledFiles() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: RecognitionHelper.spillFolder.path)) ?? []).filter { $0.hasSuffix(".pixels") }
}

private func readLine(from handle: FileHandle, within seconds: TimeInterval) -> String? {
    var text = Data()
    let deadline = Date() + seconds
    let fd = handle.fileDescriptor
    while Date() < deadline {
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 200) > 0 else { continue }
        var byte: UInt8 = 0
        guard Darwin.read(fd, &byte, 1) == 1 else { break }
        if byte == 0x0A { break }
        text.append(byte)
    }
    return text.isEmpty ? nil : String(data: text, encoding: .utf8)
}

/// Black lines of text on white, "Line 01 …", large enough to read at any of these sizes.
private func helperTextImage(width: Int, height: Int) throws -> CGImage {
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CaptureError.imageUnavailable
    }
    context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let font = NSFont.systemFont(ofSize: 44, weight: .medium)
    for line in 0..<min(6, height / 70) {
        ("Line \(String(format: "%02d", line + 1)) reads helper text" as NSString)
            .draw(at: NSPoint(x: 30, y: CGFloat(height - 80 - line * 66)), withAttributes: [.font: font, .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let image = context.makeImage() else { throw CaptureError.imageUnavailable }
    return image
}
