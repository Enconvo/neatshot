import AVFoundation
import Speech

// Spoken labels on this Mac alone, used by default when no Soniox API key is saved or when Soniox can't be reached:
// SpeechAnalyzer's SpeechTranscriber (macOS 26 and later) in the Mac's language, when that language's model is already
// on the Mac (captions, or another app, downloaded it). Nothing is downloaded for a label, and nothing leaves the Mac.

/// Whether on-device spoken label recognition is ready on this Mac, and why not when it isn't.
enum LocalSpeechAvailability: Equatable {
    /// Checking whether an on-device speech model is installed (macOS 26+).
    case checking
    /// Ready to transcribe on this Mac.
    case available
    /// macOS 26+ without an installed speech model for the Mac's language (or SpeechTranscriber unavailable).
    case modelNotInstalled
    /// On-device recognition requires macOS 26 or later.
    case requiresMacOS26
}

/// This Mac's own recognizer, used by default or when the cloud service can't hear a label. Checks put a fake in.
protocol LocalSpeechSource: AnyObject {
    /// Finds out in the background whether labels can be transcribed on this Mac.
    func look()
    var availability: LocalSpeechAvailability { get }
    var isAvailable: Bool { get }
    /// Runs `completion` on the main thread once availability is resolved (at once when already known).
    func prepare(_ completion: @escaping () -> Void)
    /// A stream to this Mac's recognizer; nil without one.
    func makeStream() -> SpeechStream?
}

extension LocalSpeechSource {
    var isAvailable: Bool { availability == .available }
}

/// Which language this Mac transcribes labels in on its own. Main thread: the lookup's answer comes back there, hence
/// the unchecked Sendable.
final class LocalSpeech: LocalSpeechSource, @unchecked Sendable {
    static let shared = LocalSpeech()
    /// A model installed later (captions download one) is found by the next canvas after this long.
    static let lookAgainAfter: TimeInterval = 60

    /// SpeechTranscriber's locale for the Mac's language; nil until found, or when there's none.
    private(set) var locale: Locale?
    private var looking = false
    private var lookedAt: Date?
    private var waiters: [() -> Void] = []

    var availability: LocalSpeechAvailability {
        guard #available(macOS 26.0, *) else { return .requiresMacOS26 }
        guard lookedAt != nil else { return .checking }
        return locale != nil ? .available : .modelNotInstalled
    }

    var isAvailable: Bool { availability == .available }

    func prepare(_ completion: @escaping () -> Void) {
        if availability != .checking {
            completion()
            return
        }
        waiters.append(completion)
        look()
    }

    func look() {
        guard #available(macOS 26.0, *), !looking, lookedAt.map({ -$0.timeIntervalSinceNow > Self.lookAgainAfter }) ?? true else { return }
        looking = true
        let languages = Locale.preferredLanguages + [L10n.currentCode]
        Task {
            let found = await Self.installedLocale(for: languages)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let previous = self.availability
                self.locale = found
                self.looking = false
                self.lookedAt = Date()
                let pending = self.waiters
                self.waiters = []
                pending.forEach { $0() }
                if self.availability != previous || !pending.isEmpty {
                    NotificationCenter.default.post(name: .spokenLabelServiceChanged, object: self)
                }
            }
        }
    }

    func makeStream() -> SpeechStream? {
        guard #available(macOS 26.0, *), let locale else { return nil }
        return LocalSpeechStream(locale: locale)
    }

    /// The first of `languages` SpeechTranscriber knows, when its model is on this Mac. Only the first: a label
    /// spoken in it would come out as nonsense in another.
    @available(macOS 26.0, *)
    static func installedLocale(for languages: [String]) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        for language in languages {
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else { continue }
            // AssetInventory says a module is only supported even once its model is installed; the installed list is right.
            let installed = await SpeechTranscriber.installedLocales
            return installed.contains { $0.identifier(.bcp47) == supported.identifier(.bcp47) } ? supported : nil
        }
        return nil
    }
}

/// A spoken label heard by SpeechTranscriber, as a SpeechStream: the same 16 kHz pcm_s16le audio in, and the words
/// so far, then the last ones, out on the main thread. Main thread: the recognizer's words come back there, hence the
/// unchecked Sendable.
@available(macOS 26.0, *)
final class LocalSpeechStream: SpeechStream, @unchecked Sendable {
    var onEvent: ((SpeechStreamEvent) -> Void)?
    private let locale: Locale
    private var audio: AsyncStream<Data>.Continuation?
    private var work: Task<Void, Never>?
    private var ended = false

    init(locale: Locale) { self.locale = locale }

    deinit {
        audio?.finish()
        work?.cancel()
    }

    /// Starts the recognizer. `config` is Soniox's and isn't needed here.
    func open(config: Data) {
        guard work == nil, !ended else { return }
        let (pieces, audio) = AsyncStream<Data>.makeStream()
        self.audio = audio
        let locale = self.locale
        let deliver: @Sendable (SpeechStreamEvent) -> Void = { [weak self] event in
            guard let stream = self else { return }
            DispatchQueue.main.async { stream.emit(event) }
        }
        work = Task {
            let outcome: SpeechStreamEvent
            do {
                let text = try await Self.transcribe(pieces, locale: locale) { words in
                    deliver(.words(words))
                }
                outcome = .finished(text)
            } catch {
                outcome = .failed(.refused(nil))
            }
            deliver(outcome)
        }
    }

    func send(_ audio: Data) {
        guard !ended, !audio.isEmpty else { return }
        self.audio?.yield(audio)
    }

    func finish() { audio?.finish() }

    func cancel() {
        guard !ended else { return }
        ended = true
        audio?.finish()
        work?.cancel()
    }

    private func emit(_ event: SpeechStreamEvent) {
        guard !ended else { return }
        if case .words = event {} else { ended = true }
        onEvent?(event)
    }

    /// Makes a converter when `target` differs from `source`; throws when conversion is required but unavailable,
    /// so source-format audio is never fed into an analyzer prepared for another format.
    static func converter(from source: AVAudioFormat, to target: AVAudioFormat,
                          make: (AVAudioFormat, AVAudioFormat) -> AVAudioConverter? = { AVAudioConverter(from: $0, to: $1) }) throws -> AVAudioConverter? {
        if target == source { return nil }
        guard let converter = make(source, target) else { throw CaptionError.unavailable }
        return converter
    }

    /// Converts `buffer` to `target` using `converter` when conversion is needed; returns nil instead of falling back
    /// to `buffer` in the wrong format if conversion fails.
    static func prepareBuffer(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter?, target: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        return MicrophoneCapture.converted(buffer, with: converter, to: target)
    }

    /// Runs `feedAndFinalize` alongside `collector`, guaranteeing `collector` is cancelled and awaited (and
    /// `cancelAnalyzer` is called) on any thrown error or cancellation.
    static func runWithCollector(
        collector: Task<String, Error>,
        finishFeed: @escaping @Sendable () -> Void,
        cancelAnalyzer: @escaping @Sendable () async -> Void,
        feedAndFinalize: () async throws -> Void
    ) async throws -> String {
        do {
            return try await withTaskCancellationHandler {
                try await feedAndFinalize()
                return try await collector.value
            } onCancel: {
                finishFeed()
                collector.cancel()
                Task { await cancelAnalyzer() }
            }
        } catch {
            finishFeed()
            collector.cancel()
            await cancelAnalyzer()
            _ = try? await collector.value
            throw error
        }
    }

    /// Everything said, until the audio ends; `words` gets what's heard so far, final words and the guess after them.
    private static func transcribe(_ pieces: AsyncStream<Data>, locale: Locale, words: @escaping @Sendable (String) -> Void) async throws -> String {
        // Fast results: without them the words so far come only once the audio ends.
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(SonioxConfig.sampleRate), channels: 1, interleaved: true) else {
            throw CaptionError.unavailable
        }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) ?? source
        let converter = try Self.converter(from: source, to: format)
        try await analyzer.prepareToAnalyze(in: format)
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: input)
        let collecting = Task { () throws -> String in
            var final = "", guess = ""
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    final += text
                    guess = ""
                } else {
                    guess = text
                }
                words(final + guess)
            }
            return final.isEmpty ? guess : final
        }
        return try await runWithCollector(
            collector: collecting,
            finishFeed: { feed.finish() },
            cancelAnalyzer: { await analyzer.cancelAndFinishNow() }
        ) {
            for await piece in pieces {
                guard let buffer = buffer(piece, format: source),
                      let prepared = Self.prepareBuffer(buffer, converter: converter, target: format) else { continue }
                feed.yield(AnalyzerInput(buffer: prepared))
            }
            feed.finish()
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        }
    }

    /// pcm_s16le bytes as a buffer in `format`, 16 kHz mono Int16.
    private static func buffer(_ data: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = data.count / MemoryLayout<Int16>.size
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.int16ChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { memcpy(samples[0], base, frames * MemoryLayout<Int16>.size) }
        }
        return buffer
    }
}
