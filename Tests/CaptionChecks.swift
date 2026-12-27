import AVFoundation
import Cocoa
import Speech

/// Captions: grouping words into lines, SRT and WebVTT, the sidecar kept in history, drawing them over a frame, and
/// hearing a recording made with `say`. Hearing runs in a child copy of this binary (`CaptionChild`), so a Mac that
/// doesn't allow speech recognition to a command-line tool skips it instead of stopping the run.
func runCaptionChecks() throws {
    if let job = ProcessInfo.processInfo.environment[CaptionChild.variable] {
        CaptionChild.run(job)
        exit(0)
    }
    captionGroupingChecks()
    captionEditingChecks()
    captionFileChecks()
    try captionSidecarChecks()
    try captionRendererChecks()
    try captionTranscriptionChecks()
}

/// Words of `text`, one every `step` seconds from `start`, each `length` long.
private func spoken(_ text: String, from start: TimeInterval, step: TimeInterval = 0.3, length: TimeInterval = 0.25) -> [CaptionWord] {
    text.split(separator: " ").enumerated().map { index, word in
        CaptionWord(text: String(word), start: start + Double(index) * step, end: start + Double(index) * step + length)
    }
}

// MARK: - Grouping

private func captionGroupingChecks() {
    let grouping = CaptionGrouping()
    check(grouping.lines(for: []).isEmpty, "no words make no captions")

    let hi = grouping.lines(for: [CaptionWord(text: "Hi.", start: 1, end: 1.2)])
    check(hi.count == 1 && hi[0].rows == ["Hi."] && hi[0].start == 1 && abs(hi[0].end - 1.8) < 1e-9 && hi[0].words == 0..<1,
          "a lone word stays up for the shortest time a caption is shown (\(hi.map { ($0.start, $0.end) }))")
    check(grouping.lines(for: [CaptionWord(text: "Hi.", start: 1, end: 1.2)], duration: 1.5).first?.end == 1.5, "a caption doesn't outlast the recording")

    // "one" 0–0.25 and "two" 0.3–0.55, then "three" after 0.7 s or 0.5 s of silence.
    let paused = grouping.lines(for: spoken("one two", from: 0) + spoken("three", from: 1.25))
    check(paused.map(\.text) == ["one two", "three"] && abs(paused[0].end - 0.95) < 1e-9, "a pause ends a caption, which stays a moment after its last word")
    check(grouping.lines(for: spoken("one two", from: 0) + spoken("three", from: 1.05)).map(\.text) == ["one two three"], "a short breath doesn't end one")

    let long = spoken((1...60).map { "word\($0)" }.joined(separator: " "), from: 0)
    let lines = grouping.lines(for: long)
    let shown = lines.flatMap { $0.rows.flatMap { $0.split(separator: " ").map(String.init) } }
    check(lines.count > 3 && lines.allSatisfy { $0.rows.count <= 2 && $0.rows.allSatisfy { $0.count <= 42 } } && shown == long.map(\.text),
          "long speech is shown in captions of at most two rows of 42 characters, every word once, in order (\(lines.count) captions)")
    check(zip(lines, lines.dropFirst()).allSatisfy { $0.end <= $1.start } && lines.allSatisfy { $0.end > $0.start && $0.words != nil }
          && lines.first?.words?.lowerBound == 0 && lines.last?.words?.upperBound == long.count
          && zip(lines, lines.dropFirst()).allSatisfy { $0.words?.upperBound == $1.words?.lowerBound },
          "captions never overlap, and between them hold every word")

    let slow = spoken(Array(repeating: "so", count: 30).joined(separator: " "), from: 0, step: 0.55, length: 0.3)
    let paced = grouping.lines(for: slow)
    check(paced.count >= 3 && paced.allSatisfy { line in line.words.map { slow[$0.upperBound - 1].end - slow[$0.lowerBound].start <= 6 } ?? false },
          "slow speech without pauses still moves on to a new caption every 6 seconds (\(paced.count) captions)")

    check(grouping.lines(for: spoken("Thanks for watching this video. See you next time.", from: 0)).map(\.text)
          == ["Thanks for watching this video.", "See you next time."], "a caption ends with its sentence")
    check(grouping.lines(for: spoken("Hi. I'm Sam, and this is NeatShot.", from: 0)).map(\.text) == ["Hi. I'm Sam, and this is NeatShot."],
          "a sentence too short to read on its own shares a caption with the next")

    let comma = grouping.lines(for: spoken("When you record your screen the pointer is kept apart from the picture, so the editor can draw it smoothly.", from: 0, step: 0.2))
    check(comma.map(\.text) == ["When you record your screen the pointer is kept apart from the picture,", "so the editor can draw it smoothly."],
          "a full caption breaks after its comma rather than mid-phrase (\(comma.map(\.text)))")
    check(comma.first.map { $0.rows.count == 2 && $0.rows.allSatisfy { $0.count <= 42 } && abs($0.rows[0].count - $0.rows[1].count) <= 10 } == true,
          "two rows are about as long as each other (\(comma.first?.rows ?? []))")

    let address = "https://example.com/recordings/2026/october/a-really-long-name.mp4"
    let addressed = grouping.lines(for: spoken("see \(address) now", from: 0))
    check(addressed.flatMap(\.rows).contains(address) && addressed.map(\.text).joined(separator: " ") == "see \(address) now",
          "a word longer than a row gets a row of its own, and nothing is lost")

    let japanese = grouping.lines(for: ["今日は", "画面を", "録画して、", "字幕を", "付けます。"].enumerated().map {
        CaptionWord(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.35)
    })
    check(japanese.count == 1 && japanese[0].rows == ["今日は画面を録画して、", "字幕を付けます。"],
          "Japanese runs together without spaces, 16 characters a row, and breaks after its comma (\(japanese.map(\.rows)))")
    check(CaptionText.joined(["NeatShot", "で", "録画します。"]) == "NeatShot で録画します。" && CaptionText.joined(["Wait", "(really)", "now", "?"]) == "Wait (really) now?",
          "words join with spaces except between wide characters and before closing punctuation")
    check(CaptionText.tokens("設定を開きます。") == ["設", "定", "を", "開", "き", "ま", "す。"] && CaptionText.tokens("Hello,  world\nagain") == ["Hello,", "world", "again"],
          "typed text breaks between words, and between wide characters, keeping punctuation on the character before")
    check(CaptionText.endsSentence("there.\"") && CaptionText.endsSentence("吗？") && !CaptionText.endsSentence("Mr") && CaptionText.endsClause("so,") && !CaptionText.endsClause("so"),
          "sentence and clause endings are found past closing quotes")

    let pieces: [(text: String, start: TimeInterval, end: TimeInterval, confidence: Double?)] = [
        ("(", 0, 0, nil), ("Hello", 0.1, 0.4, 0.9), (",", 0.4, 0.4, nil), (" New York", 0.5, 1.2, 0.8), (".", 1.2, 1.2, nil),
        ("broken", .nan, 1, nil), ("  ", 2, 2, nil)
    ]
    let words = CaptionText.words(from: pieces)
    check(words.map(\.text) == ["(Hello,", "New", "York."] && abs(words[1].start - 0.5) < 1e-9 && abs(words[1].end - 0.8) < 1e-9
          && abs(words[2].end - 1.2) < 1e-9 && words[0].confidence == 0.9,
          "a recognizer's pieces become words: punctuation joins its word, and two words in one piece share its time by length")
}

private func captionEditingChecks() {
    var captions = RecordingCaptions(language: "en-US", words: spoken("Thanks for watching this video. See you next time.", from: 0))
    check(captions.lines.count == 2 && !captions.edited && captions.lines[0].words == 0..<5 && captions.lines[1].words == 5..<9,
          "new captions are grouped from their words and not edited")
    var longer = captions
    captions.setText("Thanks so much for watching this whole video, I hope it helped you", ofLine: 0)
    check(captions.edited && captions.lines[0].words == nil && captions.lines[0].rows.count == 2 && captions.lines[0].rows.allSatisfy { $0.count <= 42 }
          && captions.lines[0].text == "Thanks so much for watching this whole video, I hope it helped you",
          "edited text is broken into rows again and no longer follows the words (\(captions.lines[0].rows))")
    longer.setText("Thanks so much for watching this whole video, and I hope it helped you with your own recordings", ofLine: 0)
    check(longer.lines[0].rows.count == 3 && longer.lines[0].rows.allSatisfy { $0.count <= 42 }, "typed text too long for two rows takes a third rather than being cut")
    let next = captions.lines[1].start
    // The last line, which nothing follows, so it moves as far as asked.
    let heard = RecordingCaptions(language: "en-US", words: spoken("Thanks for watching this video. See you next time.", from: 0))
    var moved = heard
    let last = heard.lines[1]
    moved.setTimes(start: last.start + 0.5, end: last.end + 0.5, ofLine: 1)
    check(zip(moved.words[5..<9], heard.words[5..<9]).allSatisfy { abs($0.start - $1.start - 0.5) < 1e-9 && abs($0.end - $1.end - 0.5) < 1e-9 }
          && moved.words[0..<5] == heard.words[0..<5], "a caption moved by hand takes its words with it, and leaves the others")
    moved.setTimes(start: moved.lines[1].start, end: moved.lines[1].start + (last.end - last.start) / 2, ofLine: 1)
    check(moved.words[5..<9].allSatisfy { $0.start >= moved.lines[1].start && $0.end <= moved.lines[1].end }
          && abs((moved.words[8].start - moved.lines[1].start) - (heard.words[8].start - last.start) / 2) < 1e-9,
          "and shortened, its words close up with it")
    captions.setTimes(start: -5, end: 100, ofLine: 0)
    check(captions.lines[0].start == 0 && captions.lines[0].end == next, "a caption moved by hand stays between its neighbors")
    let start = captions.lines[1].start
    captions.setTimes(start: start, end: start - 3, ofLine: 1)
    check(abs(captions.lines[1].end - (start + 0.1)) < 1e-9, "and is at least a tenth of a second long")
    captions.setText("   ", ofLine: 1)
    check(captions.lines.count == 1, "emptying a caption's text removes it")
    captions.regroup(CaptionGrouping())
    check(captions.lines.count == 2 && !captions.edited && captions.lines[0].text == "Thanks for watching this video.", "grouping again starts from the words")

    let gapped = RecordingCaptions(language: "en", words: spoken("one two", from: 0) + spoken("three", from: 1.25))
    check(gapped.lineIndex(at: 0) == 0 && gapped.lineIndex(at: 0.94) == 0 && gapped.lineIndex(at: 1.1) == nil && gapped.lineIndex(at: 1.25) == 1
          && gapped.lineIndex(at: 100) == nil && gapped.lineIndex(at: -1) == nil, "the caption at a time is found, and none between them")

    var edit = VideoEdit()
    edit.cuts = [VideoCut(start: 2, end: 4)]
    edit.speeds = [VideoSpeed(start: 6, end: 8, rate: 4)]
    let map = VideoTimeMap(edit: edit, duration: 10)
    let timed = [(0.5, 1.5, "kept"), (1.7, 2.6, "straddles"), (2.5, 3.5, "cut"), (4.5, 5.5, "after"), (6.5, 7.5, "fast"), (8.5, 9.5, "end")]
        .map { CaptionLine(start: $0.0, end: $0.1, rows: [$0.2]) }
    let shown = RecordingCaptions.lines(timed, for: map)
    let expected: [(TimeInterval, TimeInterval, String)] = [(0.5, 1.5, "kept"), (1.7, 2, "straddles"), (2.5, 3.5, "after"), (5, 6, "end")]
    check(shown.count == expected.count && zip(shown, expected).allSatisfy { abs($0.start - $1.0) < 1e-9 && abs($0.end - $1.1) < 1e-9 && $0.text == $1.2 },
          "an export's captions leave out what's cut or sped up and follow its time (\(shown.map { ($0.start, $0.end, $0.text) }))")
}

// MARK: - Files

private func captionFileChecks() {
    let lines = [
        CaptionLine(start: 1, end: 3.2, rows: ["Hello there,", "how are you?"]),
        CaptionLine(start: 4, end: 5, rows: ["", " "]),
        CaptionLine(start: 3661.0456, end: 3661.0456, rows: ["Fish & <chips> --> now"])
    ]
    let srt = CaptionFile.srt(lines)
    check(srt == "1\n00:00:01,000 --> 00:00:03,200\nHello there,\nhow are you?\n\n2\n01:01:01,046 --> 01:01:01,047\nFish & <chips> --> now\n\n",
          "SRT numbers its cues, times them to the millisecond, and skips empty ones (\(srt.debugDescription))")
    let vtt = CaptionFile.webVTT(lines)
    check(vtt == "WEBVTT\n\n00:00:01.000 --> 00:00:03.200\nHello there,\nhow are you?\n\n01:01:01.046 --> 01:01:01.047\nFish &amp; &lt;chips&gt; --&gt; now\n\n",
          "WebVTT has its header, dotted times and escaped text (\(vtt.debugDescription))")
    check(CaptionFile.timestamp(360_000_000, ",") == "100:00:00,000" && CaptionFile.timestamp(59_999, ".") == "00:00:59.999",
          "timestamps carry over into minutes and hours")
    check(CaptionFile.srt([CaptionLine(start: 1, end: 2, rows: ["two\nrows"])]) == "1\n00:00:01,000 --> 00:00:02,000\ntwo\nrows\n\n",
          "a line break inside a row starts a new row, never a blank line")

    var edit = VideoEdit()
    edit.cuts = [VideoCut(start: 0, end: 1)]
    let captions = RecordingCaptions(language: "en-US", words: spoken("Thanks for watching this video. See you next time.", from: 1.5), duration: 10)
    let exported = captions.file(.srt, timeMap: VideoTimeMap(edit: edit, duration: 10))
    check(exported.hasPrefix("1\n00:00:00,500 --> ") && exported.contains("\n2\n00:00:") && captions.file(.webVTT).hasPrefix("WEBVTT\n\n00:00:01.500 --> ")
          && CaptionFormat.srt.fileExtension == "srt" && CaptionFormat.webVTT.fileExtension == "vtt",
          "subtitle files are timed for the exported video, or for the recording without an edit")
}

// MARK: - In history

private final class CaptionBox<T>: @unchecked Sendable { var value: T? }

/// Runs `work` on the main actor while the main run loop turns, as the editor would call it.
private func onMain<T>(_ work: @escaping @MainActor () async throws -> T) -> Result<T, Error>? {
    let box = CaptionBox<Result<T, Error>>()
    Task { @MainActor in
        do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
    }
    let deadline = Date(timeIntervalSinceNow: 30)
    while box.value == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return box.value
}

private func captionSidecarChecks() throws {
    let store = TestEnv.store("captions")
    let video = try makeTestVideo(name: "captions-store", seconds: 1, fps: 10, size: CGSize(width: 320, height: 180), audio: [.microphone])
    let staged = TestEnv.temporary.appendingPathComponent("captions-\(UUID().uuidString).mp4")
    try FileManager.default.copyItem(at: video, to: staged)
    let entry = try store.addRecording(RecordingResult(fileURL: staged, duration: 1, pixelSize: CGSize(width: 320, height: 180), hasMicrophone: true,
                                                       hasSystemAudio: false, stopReason: .user), title: "Captions", sourceApp: nil)
    check(store.captions(for: entry.id) == nil, "a recording starts without captions")

    let posted = CaptionBox<Int>()
    posted.value = 0
    let observer = NotificationCenter.default.addObserver(forName: .recordingCaptionsChanged, object: store, queue: nil) { note in
        if note.userInfo?["id"] as? UUID == entry.id { posted.value! += 1 }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    var captions = RecordingCaptions(language: "en-US", words: spoken("Thanks for watching this video. See you next time.", from: 0.5), duration: 10,
                                     engine: "test", createdAt: Date(timeIntervalSince1970: 1_790_000_000))
    try store.setCaptions(captions, for: entry.id)
    let url = store.captionsURL(entry.id)
    let json = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    check(url.deletingLastPathComponent().standardizedFileURL == store.folder(entry.id).standardizedFileURL && url.lastPathComponent == "captions.json"
          && ["words", "lines", "language", "edited"].allSatisfy { json?[$0] != nil } && json?["language"] as? String == "en-US" && posted.value == 1,
          "captions are kept as captions.json in the recording's folder, with the words, lines, language and whether they were edited")
    check(store.captions(for: entry.id) == captions, "captions read back as they were kept")

    captions.setText("Thanks for watching!", ofLine: 0)
    try store.setCaptions(captions, for: entry.id)
    let edited = store.captions(for: entry.id)
    check(edited?.edited == true && edited?.lines.first?.rows == ["Thanks for watching!"], "a correction is kept")

    let made = RecordingCaptions(language: "en-US", words: spoken("A fresh take.", from: 0), engine: "test", createdAt: Date(timeIntervalSince1970: 1_790_000_100))
    let calls = CaptionBox<[URL]>()
    calls.value = []
    let kept = onMain { try await store.generateCaptions(for: entry.id, replacingEdited: false, transcribe: { video in calls.value!.append(video); return made }) }
    check((try? kept?.get()) == edited && calls.value!.isEmpty && store.captions(for: entry.id) == edited,
          "making captions again keeps the user's corrections, without hearing the recording again")
    let replaced = onMain { try await store.generateCaptions(for: entry.id, replacingEdited: true, transcribe: { video in calls.value!.append(video); return made }) }
    check((try? replaced?.get()) == made && calls.value! == [store.videoURL(for: entry.id)!] && store.captions(for: entry.id) == made,
          "unless asked to replace them: then the recording's video is heard and its captions replace them")

    try store.setCaptions(nil, for: entry.id)
    check(store.captions(for: entry.id) == nil && !FileManager.default.fileExists(atPath: url.path) && posted.value == 4, "captions can be removed")
    let fresh = onMain { try await store.generateCaptions(for: entry.id, replacingEdited: false, transcribe: { video in calls.value!.append(video); return made }) }
    check((try? fresh?.get()) == made && calls.value!.count == 2, "a recording without captions is heard")

    try Data("not json".utf8).write(to: url)
    check(store.captions(for: entry.id) == nil, "an unreadable captions file reads as none")
    try Data("""
    {"version": 7, "language": "fr-FR", "edited": true, "future": {"x": 1},
     "words": [{"text": " Bonjour ", "start": 1, "end": 0.5}, {"text": "", "start": 2, "end": 3}, {"text": "broken"}],
     "lines": [{"start": 3, "end": 2, "rows": ["dropped"]}, {"start": 1, "end": 2, "rows": ["Bonjour", ""], "words": [0, 9]}, {"rows": 5}],
     "grouping": {"maxRows": 99, "pause": 1.5}}
    """.utf8).write(to: url)
    let odd = store.captions(for: entry.id)
    check(odd?.version == 7 && odd?.language == "fr-FR" && odd?.edited == true && odd?.words == [CaptionWord(text: "Bonjour", start: 1, end: 1)]
          && odd?.lines == [CaptionLine(start: 1, end: 2, rows: ["Bonjour"], words: nil)] && odd?.grouping.maxRows == 2 && odd?.grouping.pause == 1.5,
          "a captions file from elsewhere opens, without the parts that can't be used")
    check((try? store.setCaptions(made, for: UUID())) == nil, "captions aren't kept for a recording that isn't in history")
}

// MARK: - Drawing

/// A bitmap to draw into and read back, in sRGB; pixels are addressed with y going up.
private final class CaptionCanvas {
    let width: Int, height: Int
    let context: CGContext

    init(width: Int, height: Int, flipped: Bool = false) {
        self.width = width; self.height = height
        context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        if flipped {
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
        }
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    var image: CGImage { context.makeImage()! }
    var bytes: [UInt8] { Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4)) }

    func pixel(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double) {
        let data = context.data!.assumingMemoryBound(to: UInt8.self), at = (height - 1 - y) * width * 4 + x * 4
        return (Double(data[at]) / 255, Double(data[at + 1]) / 255, Double(data[at + 2]) / 255)
    }

    func save(_ name: String) throws {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
    }
}

private func luminance(_ color: (r: Double, g: Double, b: Double)) -> Double {
    func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
}

private func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

private func deviation(_ values: [Double]) -> Double {
    let mean = values.reduce(0, +) / Double(max(1, values.count))
    return sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(1, values.count)))
}

/// Saturated stripes, white and black among them, with a 2-pixel checkerboard over the lower third: about the
/// busiest picture a caption can sit on.
private func drawBusyBackground(_ context: CGContext, size: CGSize) {
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.1, 0.1), (1, 0.85, 0), (0.1, 0.8, 0.25), (0, 0.55, 1), (0.55, 0.1, 0.9), (1, 1, 1), (0, 0, 0), (1, 0.45, 0.75)]
    let stripe = size.width / CGFloat(colors.count * 2)
    for index in 0..<(colors.count * 2) {
        let color = colors[index % colors.count]
        context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: CGFloat(index) * stripe, y: 0, width: stripe.rounded(.up), height: size.height))
    }
    for y in stride(from: 0, to: Int(size.height * 0.35), by: 2) {
        for x in stride(from: 0, to: Int(size.width), by: 2) where (x / 48) % 2 == 0 {
            context.setFillColor((x / 2 + y / 2) % 2 == 0 ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: x, y: y, width: 2, height: 2))
        }
    }
}

private func captionRendererChecks() throws {
    let words = spoken("Captions make recordings easy to follow", from: 1)
        + spoken("This one runs to two rows, because it keeps going on for a while longer.", from: 5)
    let captions = RecordingCaptions(language: "en-US", words: words)
    check(captions.lines.count == 2 && captions.lines[1].rows.count == 2, "the drawing fixture has a one-row and a two-row caption")
    let renderer = CaptionRenderer(captions: captions)
    let size = CGSize(width: 1280, height: 720)
    let background = CaptionCanvas(width: 1280, height: 720)
    drawBusyBackground(background.context, size: size)
    let backgroundImage = background.image
    // The background as every frame below starts: drawn from its image.
    let plainBackground = CaptionCanvas(width: 1280, height: 720)
    plainBackground.context.draw(backgroundImage, in: plainBackground.bounds)

    for appearance in CaptionStyle.Appearance.allCases {
        let style = CaptionStyle(appearance: appearance)
        let name = "captions-\(appearance.rawValue)"
        for (time, label) in [(2.0, ""), (7.0, "-two-rows")] {
            let canvas = CaptionCanvas(width: 1280, height: 720)
            canvas.context.draw(backgroundImage, in: canvas.bounds)
            renderer.draw(at: time, in: canvas.context, rect: canvas.bounds, style: style)
            try canvas.save(name + label)
        }
        let before = CaptionCanvas(width: 1280, height: 720)
        before.context.draw(backgroundImage, in: before.bounds)
        renderer.draw(at: 0.5, in: before.context, rect: before.bounds, style: style)
        renderer.draw(at: 4.5, in: before.context, rect: before.bounds, style: style)
        check(before.bytes == plainBackground.bytes, "\(name): nothing is drawn before or between captions")

        guard let layout = renderer.layout(at: 2, in: CGRect(origin: .zero, size: size), style: style) else { check(false, "\(name): a caption is laid out"); continue }
        check(abs(layout.pill.midX - 640) <= 1 && abs(layout.pill.minY - 720 * 0.07) <= 2 && layout.pill.maxY < 720 * 0.3 && layout.alpha == 1
              && abs(layout.fontSize - 720 * 0.042) < 0.01 && layout.rows.count == 1,
              "\(name): the caption is a pill centered in the lower third (\(layout.pill))")

        // The pill's top padding, which no text reaches: how much of the picture shows through, and how the text reads on it.
        let strip = (x: Int(layout.pill.midX - layout.pill.width / 4)..<Int(layout.pill.midX + layout.pill.width / 4),
                     y: Int(layout.pill.maxY - layout.fontSize * 0.33)..<Int(layout.pill.maxY - 3))
        func sample(_ canvas: CaptionCanvas) -> [(r: Double, g: Double, b: Double)] { strip.y.flatMap { y in strip.x.map { canvas.pixel($0, y) } } }
        let drawn = CaptionCanvas(width: 1280, height: 720)
        drawn.context.draw(backgroundImage, in: drawn.bounds)
        renderer.draw(at: 2, in: drawn.context, rect: drawn.bounds, style: style)
        let behind = deviation(sample(background).map(luminance)), through = deviation(sample(drawn).map(luminance))
        check(behind > 0.2 && through < behind * 0.3,
              "\(name): the pill hides a busy picture (\(String(format: "%.3f → %.3f", behind, through)) luminance deviation)")
        let text = style.textColor.components!, alpha = Double(CaptionStyle.dimmedAlpha)
        for (gray, backdrop) in [(1.0, "white"), (0.0, "black")] {
            let plain = CaptionCanvas(width: 1280, height: 720)
            plain.context.setFillColor(CGColor(gray: gray, alpha: 1))
            plain.context.fill(plain.bounds)
            renderer.draw(at: 2, in: plain.context, rect: plain.bounds, style: style)
            let pills = sample(plain)
            let pill = (r: pills.map(\.r).reduce(0, +) / Double(pills.count), g: pills.map(\.g).reduce(0, +) / Double(pills.count), b: pills.map(\.b).reduce(0, +) / Double(pills.count))
            let full = contrast(luminance((Double(text[0]), Double(text[1]), Double(text[2]))), luminance(pill))
            let dim = contrast(luminance((Double(text[0]) * alpha + pill.r * (1 - alpha), Double(text[1]) * alpha + pill.g * (1 - alpha),
                                          Double(text[2]) * alpha + pill.b * (1 - alpha))), luminance(pill))
            check(full >= 7 && dim >= 4.5, "\(name): on \(backdrop), text is \(String(format: "%.1f", full)):1 against the pill, words not said yet \(String(format: "%.1f", dim)):1")
        }

        // Words not said yet are dimmed; without highlighting, the caption looks the same throughout.
        func frame(_ time: TimeInterval, _ style: CaptionStyle) -> [UInt8] {
            let canvas = CaptionCanvas(width: 1280, height: 720)
            canvas.context.draw(backgroundImage, in: canvas.bounds)
            renderer.draw(at: time, in: canvas.context, rect: canvas.bounds, style: style)
            return canvas.bytes
        }
        var plainStyle = style
        plainStyle.highlightsWords = false
        check(frame(1.7, style) != frame(2.9, style) && frame(1.7, plainStyle) == frame(2.9, plainStyle),
              "\(name): the words not said yet are dimmed, and only when highlighting is on")

        let overlay = renderer.overlay(at: 2, canvas: size, style: style)
        let composited = CaptionCanvas(width: 1280, height: 720)
        composited.context.draw(backgroundImage, in: composited.bounds)
        if let overlay { composited.context.draw(overlay.image, in: overlay.frame) }
        let difference = zip(composited.bytes, drawn.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 255
        check(overlay.map { $0.frame.contains(layout.pill) && $0.frame.width < 1280 } == true && difference <= 3,
              "\(name): the caption on its own, composited, matches drawing it in place (largest difference \(difference))")
    }

    // A flipped context, as in a flipped view, gets the same picture.
    let style = CaptionStyle()
    var pictures: [[UInt8]] = []
    for flipped in [false, true] {
        let canvas = CaptionCanvas(width: 640, height: 360, flipped: flipped)
        canvas.context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        canvas.context.fill(canvas.bounds)
        renderer.draw(at: 7, in: canvas.context, rect: canvas.bounds, style: style)
        pictures.append(canvas.bytes)
    }
    let flipDifference = zip(pictures[0], pictures[1]).map { abs(Int($0) - Int($1)) }.max() ?? 255
    check(flipDifference <= 2, "a caption drawn in a flipped context is the right way up, in the same place (largest difference \(flipDifference))")

    // Fading in, rising as it does, and out; lines that follow each other don't fade between them.
    let start = captions.lines[0].start
    let rect = CGRect(origin: .zero, size: size)
    let early = renderer.layout(at: start + 0.03, in: rect, style: style), settled = renderer.layout(at: start + 0.5, in: rect, style: style)
    let late = renderer.layout(at: captions.lines[0].end - 0.03, in: rect, style: style)
    check(early.map { $0.alpha < 0.8 && $0.alpha > 0 } == true && settled?.alpha == 1 && late.map { $0.alpha < 0.8 } == true
          && (early?.pill.minY ?? 0) < (settled?.pill.minY ?? 0), "a caption fades and rises in, and fades out")
    var joined = RecordingCaptions(language: "en", words: [])
    joined.lines = [CaptionLine(start: 0, end: 2, rows: ["first"]), CaptionLine(start: 2, end: 4, rows: ["second"])]
    let back = CaptionRenderer(captions: joined)
    check(back.layout(at: 1.99, in: rect, style: style)?.alpha == 1 && back.layout(at: 2.01, in: rect, style: style)?.alpha == 1
          && (back.layout(at: 3.97, in: rect, style: style)?.alpha ?? 1) < 1 && (back.layout(at: 0.02, in: rect, style: style)?.alpha ?? 1) < 1,
          "captions that follow each other change without fading")

    // A narrow, tall frame: the text shrinks to fit.
    var narrow = RecordingCaptions(language: "en", words: [])
    narrow.lines = [CaptionLine(start: 0, end: 4, rows: ["A caption far too long to fit across a phone-shaped video, all on one row"]),
                    CaptionLine(start: 4, end: 8, rows: ["今日は画面を録画して、", "字幕を付けます。"])]
    let tall = CaptionRenderer(captions: narrow)
    let portrait = CaptionCanvas(width: 720, height: 1280)
    drawBusyBackground(portrait.context, size: CGSize(width: 720, height: 1280))
    let portraitBackground = portrait.bytes
    tall.draw(at: 2, in: portrait.context, rect: portrait.bounds, style: style)
    try portrait.save("captions-vertical")
    let squeezed = tall.layout(at: 2, in: portrait.bounds, style: style)
    check(squeezed.map { $0.pill.width <= 720 * 0.9 + 1 && $0.pill.minX >= 0 && $0.fontSize < 720 * 0.042 } == true && portrait.bytes != portraitBackground,
          "a caption too wide for a vertical video is made smaller to fit (\(squeezed?.pill ?? .zero))")
    let cjk = CaptionCanvas(width: 1280, height: 720)
    cjk.context.draw(backgroundImage, in: cjk.bounds)
    tall.draw(at: 6, in: cjk.context, rect: cjk.bounds, style: CaptionStyle(appearance: .light))
    try cjk.save("captions-japanese")
    check(tall.layout(at: 6, in: rect, style: style)?.rows.count == 2 && cjk.bytes != plainBackground.bytes, "Japanese captions are drawn in two rows")
    check(tall.layout(at: 2, in: CGRect(x: 0, y: 0, width: 4, height: 4), style: style) == nil && tall.layout(at: .nan, in: rect, style: style) == nil,
          "a frame too small to hold a caption, or a time that isn't one, draws nothing")

    var cut = VideoEdit()
    cut.cuts = [VideoCut(start: 0.9, end: 3.6)]
    let edited = CaptionRenderer(captions: captions, timeMap: VideoTimeMap(edit: cut, duration: 15))
    check(edited.lines.count == 1 && edited.lines[0] == captions.lines[1], "captions whose sound is cut away aren't drawn")
}

// MARK: - Hearing

/// Hears a recording in a child copy of the test binary and reports what it heard as JSON.
private enum CaptionChild {
    static let variable = "ENSHOT_CAPTIONS_CHILD"

    struct Report: Codable {
        var authorization: Int
        var engine: String?
        var captions: RecordingCaptions?
        var error: String?
        /// Hearing isn't possible here (permission, language, model), which isn't a failure of the captions.
        var skipped: Bool
        var seconds: Double
    }

    /// `job` is the recording's path and the report's, a line each.
    static func run(_ job: String) {
        let paths = job.components(separatedBy: "\n")
        guard paths.count == 2 else { exit(2) }
        let input = URL(fileURLWithPath: paths[0]), output = URL(fileURLWithPath: paths[1])
        let started = Date()
        let box = CaptionBox<Report>()
        Task.detached {
            let locale = Locale(identifier: "en-US")
            var report = Report(authorization: SFSpeechRecognizer.authorizationStatus().rawValue,
                                engine: await CaptionTranscriber.engine(for: locale)?.rawValue, captions: nil, error: nil, skipped: false, seconds: 0)
            do {
                report.captions = try await CaptionTranscriber.transcribe(recording: input, locale: locale, asksPermission: false)
            } catch let error as CaptionError {
                report.error = error.localizedDescription
                switch error {
                case .permissionDenied, .unavailable, .modelUnavailable, .unsupportedLanguage: report.skipped = true
                default: break
                }
            } catch {
                report.error = String(describing: error)
            }
            report.seconds = Date().timeIntervalSince(started)
            box.value = report
        }
        while box.value == nil { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        try? JSONEncoder().encode(box.value!).write(to: output)
    }

    /// Runs the child for `recording`; the report, or why there's none.
    static func hear(_ recording: URL) -> (report: Report?, note: String?) {
        let output = TestEnv.temporary.appendingPathComponent("captions-child.json"), log = TestEnv.temporary.appendingPathComponent("captions-child.log")
        let process = Process()
        process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = Array(CommandLine.arguments.dropFirst())
        var environment = ProcessInfo.processInfo.environment
        environment["ENSHOT_TEST_ONLY"] = "Captions"
        environment[variable] = recording.path + "\n" + output.path
        process.environment = environment
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: log)
        process.standardOutput = handle
        process.standardError = handle
        defer { try? handle?.close() }
        do { try process.run() } catch { return (nil, "the hearing process couldn't start: \(error)") }
        // The first run on a Mac downloads the language's speech model.
        let deadline = Date(timeIntervalSinceNow: 480)
        while process.isRunning && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1)) }
        let tail = { String(((try? String(contentsOf: log, encoding: .utf8)) ?? "").suffix(600)) }
        if process.isRunning {
            process.terminate()
            return (nil, "hearing took more than 8 minutes")
        }
        if process.terminationReason == .uncaughtSignal {
            return (nil, "the hearing process was stopped by signal \(process.terminationStatus), as macOS does to a tool without permission: \(tail())")
        }
        guard let data = try? Data(contentsOf: output), let report = try? JSONDecoder().decode(Report.self, from: data) else {
            return (nil, "the hearing process exited \(process.terminationStatus) without a report: \(tail())")
        }
        return (report, nil)
    }
}

/// A recording made with `say`: two phrases on the microphone track with a pause between, and a different phrase on
/// the system audio track during the pause, which captions must not show.
private struct SpeechFixture {
    let url: URL
    /// Each phrase's words, and where its speech starts and ends in the recording.
    let phrases: [(words: [String], onset: TimeInterval, offset: TimeInterval)]
    let decoy: ClosedRange<TimeInterval>
    let duration: TimeInterval
    /// The microphone track starts late, as it can: nothing is written for it before this.
    let microphoneStart: TimeInterval

    static let scripts = ["Open the settings window and choose a new color.", "Captions make every recording easier to follow."]
    static let decoyScript = "Bananas are yellow."
    static let rate = 16_000

    /// Words compared without case or punctuation.
    static func normalized(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).map { String($0.filter { $0.isLetter || $0.isNumber }) }.filter { !$0.isEmpty }
    }

    /// Where speech starts and ends in `samples`, by 10 ms frames well above the quietest.
    static func speech(_ samples: [Float], from: Int = 0, to: Int? = nil) -> (first: Int, last: Int)? {
        let end = min(to ?? samples.count, samples.count), frame = rate / 100
        var levels: [(Int, Float)] = []
        var at = max(0, from)
        while at + frame <= end {
            var sum: Float = 0
            for index in at..<(at + frame) { sum += samples[index] * samples[index] }
            levels.append((at, sqrt(sum / Float(frame))))
            at += frame
        }
        let threshold = max(0.004, 0.06 * (levels.map(\.1).max() ?? 0))
        guard let first = levels.first(where: { $0.1 > threshold }), let last = levels.last(where: { $0.1 > threshold }) else { return nil }
        return (first.0, last.0 + frame)
    }

    static func read(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate == Double(rate),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
    }

    /// nil when `say` can't speak here.
    static func make() throws -> SpeechFixture? {
        let folder = TestEnv.temporary.appendingPathComponent("captions-speech", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func say(_ arguments: [String]) -> String? {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: output, as: UTF8.self) : nil
        }
        let voice = (say(["-v", "?"]) ?? "").contains("Samantha") ? ["-v", "Samantha"] : []
        func speak(_ text: String, _ name: String) -> [Float]? {
            let url = folder.appendingPathComponent(name + ".wav")
            guard say(voice + ["-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]) != nil else { return nil }
            return read(url)
        }
        guard let first = speak(scripts[0], "first"), let second = speak(scripts[1], "second"), let decoy = speak(decoyScript, "decoy"),
              let a = speech(first), let b = speech(second), let d = speech(decoy) else { return nil }

        func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * Double(rate))) }
        let seconds = { (samples: Int) in Double(samples) / Double(rate) }
        var microphone = silence(0.6)
        let onsetA = seconds(microphone.count + a.first), offsetA = seconds(microphone.count + a.last)
        microphone += first
        // Room for the decoy in the pause, with 0.4 s either side.
        let pause = max(1.8, seconds(d.last - d.first) + 0.8 - seconds(first.count - a.last) - seconds(b.first))
        microphone += silence(pause)
        let onsetB = seconds(microphone.count + b.first), offsetB = seconds(microphone.count + b.last)
        microphone += second + silence(0.8)
        var system = [Float](repeating: 0, count: microphone.count)
        let decoyAt = Int((offsetA + 0.4) * Double(rate)) - d.first
        for (index, sample) in decoy.enumerated() where decoyAt + index >= 0 && decoyAt + index < system.count { system[decoyAt + index] = sample }
        let fixture = SpeechFixture(url: folder.appendingPathComponent("spoken.mp4"),
                                    phrases: [(normalized(scripts[0]), onsetA, offsetA), (normalized(scripts[1]), onsetB, offsetB)],
                                    decoy: seconds(decoyAt + d.first)...seconds(decoyAt + d.last), duration: seconds(microphone.count), microphoneStart: 0.4)
        try fixture.write(microphone: microphone, system: system)
        return fixture
    }

    /// A 160 × 90 MP4 at 10 fps with AAC tracks tagged as NeatShot's microphone and system audio, as the recorder writes them.
    private func write(microphone: [Float], system: [Float]) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90])
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 90
        ])
        writer.add(video)
        var tracks: [(input: AVAssetWriterInput, samples: [Int16], start: Int)] = []
        for (role, samples, start) in [(RecordingAudioRole.microphone, microphone, microphoneStart), (.systemAudio, system, 0)] {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
            ])
            input.expectsMediaDataInRealTime = true
            input.metadata = role.trackMetadata
            writer.add(input)
            // Three times the samples, each between two of the originals.
            var upsampled = [Int16](repeating: 0, count: samples.count * 3)
            for index in upsampled.indices {
                let position = Double(index) / 3, low = Int(position), high = min(low + 1, samples.count - 1), u = Float(position - Double(low))
                upsampled[index] = Int16(max(-1, min(1, samples[low] * (1 - u) + samples[high] * u)) * 32_000)
            }
            tracks.append((input, upsampled, Int(start * 48_000)))
        }
        guard writer.startWriting() else { throw writer.error ?? CaptionError.failed("writer") }
        writer.startSession(atSourceTime: .zero)
        func ready(_ input: AVAssetWriterInput) {
            let deadline = Date(timeIntervalSinceNow: 5)
            while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
        }
        let frames = Int((duration * 10).rounded(.up)), chunk = 4_800
        for frame in 0..<frames {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!), Int32(frame * 2 % 255), CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            ready(video)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
            for track in tracks {
                let from = frame * chunk
                guard from >= track.start, from < track.samples.count else { continue }
                ready(track.input)
                track.input.append(Self.sampleBuffer(Array(track.samples[from..<min(from + chunk, track.samples.count)]), at: from))
            }
        }
        video.markAsFinished()
        tracks.forEach { $0.input.markAsFinished() }
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else { throw writer.error ?? CaptionError.failed("writer") }
    }

    private static func sampleBuffer(_ values: [Int16], at start: Int) -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                      mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                      mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: values.count * 2, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: values.count * 2, flags: 0, blockBufferOut: &block)
        values.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: values.count * 2) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: values.count,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000),
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }
}

/// Runs `work` off the main thread and waits for it.
private func awaitResult<T>(_ work: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let box = CaptionBox<Result<T, Error>>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
        done.signal()
    }
    done.wait()
    return box.value!
}

/// The longest run of words both lists share, in order.
private func commonWords(_ a: [String], _ b: [String]) -> Int {
    guard !a.isEmpty, !b.isEmpty else { return 0 }
    var previous = [Int](repeating: 0, count: b.count + 1)
    for word in a {
        var current = [Int](repeating: 0, count: b.count + 1)
        for (index, other) in b.enumerated() { current[index + 1] = word == other ? previous[index] + 1 : max(previous[index + 1], current[index]) }
        previous = current
    }
    return previous[b.count]
}

private func captionTranscriptionChecks() throws {
    let silent = try makeTestVideo(name: "captions-system-only", seconds: 1, fps: 10, size: CGSize(width: 320, height: 180), audio: [.systemAudio])
    let none = awaitResult { try await CaptionTranscriber.microphoneAudio(of: silent, to: TestEnv.temporary.appendingPathComponent("none.caf")) }
    check({ if case .failure(let error) = none { return error as? CaptionError == .noMicrophone }; return false }(),
          "a recording without a microphone track has nothing to make captions from")

    guard let fixture = try SpeechFixture.make() else {
        print("NOTE: say can't speak on this Mac; hearing a recording was skipped")
        return
    }
    let rate = Double(SpeechFixture.rate)
    let extracted = TestEnv.temporary.appendingPathComponent("captions-microphone.caf")
    let length = awaitResult { try await CaptionTranscriber.microphoneAudio(of: fixture.url, to: extracted) }
    let samples = SpeechFixture.read(extracted) ?? []
    let heardA = SpeechFixture.speech(samples, to: Int((fixture.phrases[0].offset + 0.3) * rate))
    let heardB = SpeechFixture.speech(samples, from: Int((fixture.phrases[1].onset - 0.3) * rate))
    let duringDecoy = SpeechFixture.speech(samples, from: Int(fixture.decoy.lowerBound * rate), to: Int(fixture.decoy.upperBound * rate))
    let decoy = min(samples.count, Int(fixture.decoy.lowerBound * rate))..<min(samples.count, Int(fixture.decoy.upperBound * rate))
    let peak = decoy.isEmpty ? 1 : samples[decoy].map { abs($0) }.max() ?? 1
    check(abs(((try? length.get()) ?? 0) - fixture.duration) < 0.15 && abs(Double(samples.count) / rate - fixture.duration) < 0.15,
          "the microphone is read for the whole recording (\(String(format: "%.2f of %.2f s", Double(samples.count) / rate, fixture.duration)))")
    check(heardA.map { abs(Double($0.first) / rate - fixture.phrases[0].onset) < 0.05 } == true && heardB.map { abs(Double($0.first) / rate - fixture.phrases[1].onset) < 0.05 } == true,
          "the microphone keeps the recording's time, though its track starts late (speech at \(heardA.map { Double($0.first) / rate } ?? -1) s for \(fixture.phrases[0].onset) s)")
    check(duringDecoy == nil && peak < 0.02, "the microphone track is read, not the system audio (peak \(peak) while the system audio speaks)")

    let (report, note) = CaptionChild.hear(fixture.url)
    guard let report else {
        print("NOTE: hearing a recording was skipped: \(note ?? "")")
        return
    }
    print("NOTE: hearing ran with \(report.engine ?? "no engine") in \(String(format: "%.1f", report.seconds)) s; Speech Recognition authorization \(report.authorization)")
    if report.skipped || report.captions == nil && report.error == nil {
        print("NOTE: speech recognition isn't possible here, so hearing a recording was skipped: \(report.error ?? "no result")")
        return
    }
    guard let captions = report.captions else { check(false, "hearing a recording works (\(report.error ?? ""))"); return }
    let words = captions.words
    print("NOTE: heard \"\(words.map(\.text).joined(separator: " "))\" " + words.map { String(format: "%@ %.2f–%.2f", $0.text, $0.start, $0.end) }.joined(separator: ", "))
    let heard = words.flatMap { SpeechFixture.normalized($0.text) }
    let script = fixture.phrases.flatMap(\.words)
    let accuracy = Double(commonWords(heard, script)) / Double(script.count)
    check(accuracy >= 0.8 && !heard.contains { $0.hasPrefix("banana") },
          "the spoken words are heard, and only the microphone's (\(Int(accuracy * 100))% of the script)")
    let middle = (fixture.phrases[0].offset + fixture.phrases[1].onset) / 2
    let first = words.filter { $0.start < middle }, second = words.filter { $0.start >= middle }
    func near(_ a: TimeInterval?, _ b: TimeInterval, _ tolerance: TimeInterval) -> Bool { a.map { abs($0 - b) <= tolerance } ?? false }
    check(Double(commonWords(first.flatMap { SpeechFixture.normalized($0.text) }, fixture.phrases[0].words)) >= 0.7 * Double(fixture.phrases[0].words.count)
          && Double(commonWords(second.flatMap { SpeechFixture.normalized($0.text) }, fixture.phrases[1].words)) >= 0.7 * Double(fixture.phrases[1].words.count),
          "each phrase's words are timed within it")
    check(near(first.first?.start, fixture.phrases[0].onset, 0.35) && near(second.first?.start, fixture.phrases[1].onset, 0.35)
          && near(first.last?.end, fixture.phrases[0].offset, 0.45) && near(second.last?.end, fixture.phrases[1].offset, 0.45),
          "words start and end where they're said (phrases at \(String(format: "%.2f–%.2f and %.2f–%.2f s", fixture.phrases[0].onset, fixture.phrases[0].offset, fixture.phrases[1].onset, fixture.phrases[1].offset)))")
    check(!words.contains { $0.end > fixture.phrases[0].offset + 0.25 && $0.start < fixture.phrases[1].onset - 0.25 }, "nothing is heard in the pause")
    check(captions.lines.count >= 2 && captions.lines.allSatisfy { line in line.words.map { range in range.allSatisfy { words[$0].start < middle } || range.allSatisfy { words[$0].start >= middle } } ?? false }
          && captions.language.hasPrefix("en") && captions.engine == report.engine && !captions.edited,
          "the pause between the phrases separates their captions (\(captions.lines.map(\.text)))")
}
