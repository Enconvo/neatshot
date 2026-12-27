import AVFoundation
import Speech

/// Hears a recording's microphone on this Mac and turns it into timed words; nothing leaves the Mac. On macOS 26 and
/// later it uses SpeechAnalyzer's SpeechTranscriber, downloading the language's model the first time. Before that, or
/// for a language SpeechTranscriber doesn't have, it uses SFSpeechRecognizer on device, which needs the user's
/// Speech Recognition permission (`NSSpeechRecognitionUsageDescription`).
enum CaptionTranscriber {
    enum Engine: String, CaseIterable {
        /// SpeechAnalyzer's SpeechTranscriber: macOS 26 and later.
        case speechTranscriber
        /// SFSpeechRecognizer, on device only.
        case speechRecognizer
    }

    /// Whether captions can be made now, and if not, what's in the way.
    enum Availability: Equatable {
        case ready
        /// The language's speech model is downloaded the first time captions are made.
        case needsModel
        /// Speech Recognition permission hasn't been asked for yet; making captions asks.
        case needsPermission
        /// The user turned Speech Recognition off for NeatShot.
        case denied
        case unsupportedLanguage
        case unavailable
    }

    /// The microphone is read at this rate for recognition: what speech models work at.
    static let sampleRate = 16_000.0

    /// The engine that makes captions in `locale` on this Mac; nil when none can.
    static func engine(for locale: Locale) async -> Engine? {
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable, await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil {
            return .speechTranscriber
        }
        if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition { return .speechRecognizer }
        return nil
    }

    /// Whether the engine needs the user's Speech Recognition permission.
    static func needsPermission(_ engine: Engine) -> Bool { engine == .speechRecognizer }

    /// The languages captions can be made in on this Mac, each once: SpeechTranscriber's, and those SFSpeechRecognizer
    /// hears on device.
    static func languages() async -> [Locale] {
        var found: [Locale] = [], seen: Set<String> = []
        func add(_ locale: Locale) { if seen.insert(locale.identifier(.bcp47)).inserted { found.append(locale) } }
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            for locale in await SpeechTranscriber.supportedLocales { add(locale) }
        }
        for locale in SFSpeechRecognizer.supportedLocales().sorted(by: { $0.identifier < $1.identifier })
        where !seen.contains(locale.identifier(.bcp47)) && SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true {
            add(locale)
        }
        return found
    }

    /// The one of `languages` nearest to `wanted`: the same language, then the same script (Simplified or Traditional
    /// Chinese), then the same region, then where the language is mostly spoken. nil when none speaks it.
    static func closest(to wanted: Locale, in languages: [Locale]) -> Locale? {
        let full = Locale.Language(identifier: wanted.language.maximalIdentifier)
        guard let code = full.languageCode else { return nil }
        let region = wanted.region ?? full.region
        let home = Locale.Language(identifier: Locale.Language(languageCode: code).maximalIdentifier).region
        func score(_ locale: Locale) -> Int? {
            let candidate = Locale.Language(identifier: locale.language.maximalIdentifier)
            guard candidate.languageCode == code else { return nil }
            return (candidate.script == full.script ? 4 : 0) + (locale.region == region ? 2 : 0) + (locale.region == home ? 1 : 0)
        }
        return languages.compactMap { locale in score(locale).map { (locale, $0) } }.max { $0.1 < $1.1 }?.0
    }

    /// Whether captions can be made in `locale` (the user's own when nil) right now.
    static func availability(locale: Locale? = nil) async -> Availability {
        let locale = locale ?? .current
        guard let engine = await engine(for: locale) else {
            if #available(macOS 26.0, *), SpeechTranscriber.isAvailable { return .unsupportedLanguage }
            return SFSpeechRecognizer.supportedLocales().isEmpty ? .unavailable : .unsupportedLanguage
        }
        if needsPermission(engine) {
            switch SFSpeechRecognizer.authorizationStatus() {
            case .notDetermined: return .needsPermission
            case .denied, .restricted: return .denied
            default: break
            }
        }
        if engine == .speechTranscriber, #available(macOS 26.0, *),
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
           await AssetInventory.status(forModules: [makeTranscriber(supported)]) < .installed {
            return .needsModel
        }
        return .ready
    }

    /// Asks for Speech Recognition permission when it hasn't been asked for (`asks`), and throws
    /// `CaptionError.permissionDenied` unless it's given.
    static func ensurePermission(asks: Bool = true) async throws {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return
        case .notDetermined:
            guard asks else { throw CaptionError.permissionDenied }
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard status == .authorized else { throw CaptionError.permissionDenied }
        default:
            throw CaptionError.permissionDenied
        }
    }

    /// Captions for the recording at `url`, from its microphone track, in `locale` (the user's own when nil), timed in
    /// seconds of the recording. `duration` is the recording's length when known. `engine` picks one instead of the
    /// best available; `asksPermission` false fails rather than asking. `progress` (0…1) is called on any thread.
    static func transcribe(recording url: URL, locale: Locale? = nil, duration: TimeInterval? = nil, engine chosen: Engine? = nil,
                           asksPermission: Bool = true, progress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingCaptions {
        let locale = locale ?? .current
        let available = await engine(for: locale)
        guard let engine = chosen ?? available else { throw CaptionError.unsupportedLanguage(locale.identifier) }
        if needsPermission(engine) { try await ensurePermission(asks: asksPermission) }
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("NeatShot-captions-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: audio) }
        let length = try await microphoneAudio(of: url, to: audio)
        progress?(0.05)
        let heard: (words: [CaptionWord], language: String)
        switch engine {
        case .speechTranscriber:
            guard #available(macOS 26.0, *) else { throw CaptionError.unavailable }
            heard = try await transcriberWords(audio: audio, length: length, locale: locale, progress: progress)
        case .speechRecognizer:
            heard = try await recognizerWords(audio: audio, locale: locale)
        }
        progress?(1)
        // Whole seconds, as captions.json keeps it.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        return RecordingCaptions(language: heard.language, words: heard.words, duration: duration ?? length, engine: engine.rawValue, createdAt: now)
    }

    // MARK: The microphone

    /// Writes the recording's microphone track to `destination` as 16 kHz mono PCM (a CAF file), timed as the
    /// recording: where the track starts late or has a gap, it's filled with silence. Returns the recording's length.
    /// Throws `CaptionError.noMicrophone` when there's no microphone track (`VideoExport.audioRoles`).
    static func microphoneAudio(of recording: URL, to destination: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: recording)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { throw CaptionError.noRecording }
        let roles = await VideoExport.audioRoles(of: tracks)
        guard let index = roles.firstIndex(of: .microphone) else { throw CaptionError.noMicrophone }
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let source = Source(asset: asset, track: tracks[index])
        // Reading and resampling an hour takes a while: not on a thread Swift concurrency shares.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try write(source.track, of: source.asset, to: destination) })
            }
        }
        return duration.isFinite ? duration : 0
    }

    /// A loaded track, read on one thread at a time.
    private struct Source: @unchecked Sendable { let asset: AVAsset; let track: AVAssetTrack }

    private static func write(_ track: AVAssetTrack, of asset: AVAsset, to destination: URL) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true) else {
            throw CaptionError.noMicrophone
        }
        reader.add(output)
        let file = try AVAudioFile(forWriting: destination, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        guard reader.startReading() else { throw CaptionError.failed(reader.error?.localizedDescription ?? L("The recording's file is missing.")) }
        var written: AVAudioFramePosition = 0
        while let sample = output.copyNextSampleBuffer() {
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            if time.isNumeric {
                let position = AVAudioFramePosition((time.seconds * sampleRate).rounded())
                // More than 10 ms missing: silence, so what follows keeps its time.
                if position - written > AVAudioFramePosition(sampleRate / 100) {
                    try writeSilence(frames: position - written, format: format, to: file)
                    written = position
                }
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
            guard status == noErr else { throw CaptionError.failed(NSError(domain: NSOSStatusErrorDomain, code: Int(status)).localizedDescription) }
            try file.write(from: buffer)
            written += AVAudioFramePosition(frames)
        }
        if reader.status == .failed { throw CaptionError.failed(reader.error?.localizedDescription ?? "") }
    }

    private static func writeSilence(frames: AVAudioFramePosition, format: AVAudioFormat, to file: AVAudioFile) throws {
        var left = frames
        let chunk = AVAudioFrameCount(sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
        // A new buffer's memory isn't promised to be zero.
        if let samples = buffer.int16ChannelData { samples[0].update(repeating: 0, count: Int(chunk)) }
        while left > 0 {
            buffer.frameLength = AVAudioFrameCount(min(AVAudioFramePosition(chunk), left))
            try file.write(from: buffer)
            left -= AVAudioFramePosition(buffer.frameLength)
        }
    }

    // MARK: SpeechTranscriber

    @available(macOS 26.0, *)
    private static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    @available(macOS 26.0, *)
    private static func transcriberWords(audio url: URL, length: TimeInterval, locale: Locale,
                                         progress: (@Sendable (Double) -> Void)?) async throws -> (words: [CaptionWord], language: String) {
        guard SpeechTranscriber.isAvailable else { throw CaptionError.unavailable }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw CaptionError.unsupportedLanguage(locale.identifier) }
        let transcriber = makeTranscriber(supported)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .unsupported:
            throw CaptionError.unsupportedLanguage(locale.identifier)
        case .installed:
            break
        default:
            do {
                try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
            } catch {
                throw CaptionError.modelUnavailable
            }
        }
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collecting = Task { () throws -> [CaptionWord] in
            var pieces: [(text: String, start: TimeInterval, end: TimeInterval, confidence: Double?)] = []
            for try await result in transcriber.results {
                pieces += timedPieces(result.text)
                if length > 0 { progress?(0.05 + 0.95 * min(1, max(0, result.range.end.seconds / length))) }
            }
            return CaptionText.words(from: pieces)
        }
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collecting.cancel()
            throw CaptionError.failed(error.localizedDescription)
        }
        return (try await collecting.value, supported.identifier(.bcp47))
    }

    /// The timed runs of a transcriber's text; untimed text (spaces, punctuation) goes with the run before it.
    @available(macOS 26.0, *)
    static func timedPieces(_ text: AttributedString) -> [(text: String, start: TimeInterval, end: TimeInterval, confidence: Double?)] {
        var pieces: [(text: String, start: TimeInterval, end: TimeInterval, confidence: Double?)] = []
        var untimed = ""
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self], range.start.isNumeric, range.end.isNumeric {
                pieces.append((untimed + piece, range.start.seconds, range.end.seconds, run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self]))
                untimed = ""
            } else if pieces.isEmpty {
                untimed += piece
            } else {
                pieces[pieces.count - 1].text += piece
            }
        }
        return pieces
    }

    // MARK: SFSpeechRecognizer

    private static func recognizerWords(audio url: URL, locale: Locale) async throws -> (words: [CaptionWord], language: String) {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw CaptionError.unsupportedLanguage(locale.identifier)
        }
        // Results come on this queue; the main one could be waiting for them.
        recognizer.queue = OperationQueue()
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        let finished = Once(), running = RunningTask()
        let words: [CaptionWord] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                running.task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        let pieces = result.bestTranscription.segments.map {
                            (text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration, confidence: Optional(Double($0.confidence)))
                        }
                        finished.run { continuation.resume(returning: CaptionText.words(from: pieces)) }
                    } else if let error {
                        // "No speech detected" means no words, not a failure.
                        let silent = (error as NSError).code == 1110
                        finished.run { silent ? continuation.resume(returning: []) : continuation.resume(throwing: CaptionError.failed(error.localizedDescription)) }
                    }
                }
            }
        } onCancel: {
            running.task?.cancel()
        }
        withExtendedLifetime(recognizer) {}
        return (words, locale.identifier(.bcp47))
    }
}

/// Runs a body at most once, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

/// The recognition going on, for cancelling it from another thread.
private final class RunningTask: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SFSpeechRecognitionTask?

    var task: SFSpeechRecognitionTask? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}
