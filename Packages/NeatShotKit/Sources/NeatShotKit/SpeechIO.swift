import Cocoa
import AVFoundation

// What a spoken label records and transcribes with, whatever the engine: the microphone as 16 kHz mono pcm_s16le,
// a stream of words back, and an optional cloud speech provider (the user's own Soniox API key in
// Sources/SonioxStream.swift). Without a cloud provider or saved key, a canvas listens with this Mac's own recognizer.

extension Notification.Name {
    /// Posted on the main thread when the cloud speech key/state or on-device speech availability changes.
    static let spokenLabelServiceChanged = Notification.Name("ENShot.SpokenLabelServiceChanged")
}

/// Status of the optional cloud speech provider (user's own Soniox API key).
enum CloudSpeechState: Equatable {
    /// No API key configured: use on-device recognition only, never contact the network.
    case unconfigured
    /// Reading Keychain asynchronously off the drawing path.
    case loading
    /// A key is saved and ready to stream.
    case ready
    /// Keychain could not be read (locked or denied).
    case keyStoreError
    /// 401 unauthenticated: paused until the key changes.
    case invalidKey
    /// 403 permission_denied: key lacks real-time transcription permission; paused until the key changes.
    case permissionDenied
    /// 402: user's Soniox balance or monthly budget exhausted; paused until the key changes or explicit retry.
    case billingExhausted
    /// 429 limit_exceeded / max_concurrent_connections_reached: short pause.
    case rateLimited(until: Date)
    /// 5xx server error: short pause.
    case serverUnavailable(until: Date)
    /// Offline / connection drop: 30 s pause with NWPathMonitor recovery.
    case offline(until: Date)
}

/// Optional cloud speech engine supplied by the app (`SonioxKeyStore` in NeatShot). NeatShotKit defaults to
/// `LocalOnlySpeechProvider`, so no API key ever enters the kit. Main thread.
protocol CloudSpeechProvider: AnyObject {
    /// Increments whenever the saved key changes, is removed, or cloud access is revoked.
    var generation: Int { get }
    var state: CloudSpeechState { get }
    /// Ensures the key is loaded asynchronously off the main/drawing path. Calls `completion` on main once resolved.
    func prepare(_ completion: (() -> Void)?)
    /// Opens a cloud stream for `generation`; returns nil when unconfigured, paused, or `generation` is stale.
    func makeStream(languages: [String], generation: Int) -> SpeechStream?
    /// Records a stream failure belonging to `generation`; ignored if `generation` is stale.
    func recordFailure(_ failure: SonioxFailure, for generation: Int)
    /// Clears retryable pauses (billing, rate limit, server error, offline) or retries a failed Keychain read.
    func retry()
}

extension CloudSpeechProvider {
    var isReady: Bool { state == .ready }
    func prepare() { prepare(nil) }
}

/// Default provider inside NeatShotKit: local-only, never contacts the network or Keychain.
final class LocalOnlySpeechProvider: CloudSpeechProvider {
    var generation: Int { 0 }
    var state: CloudSpeechState { .unconfigured }
    func prepare(_ completion: (() -> Void)?) { completion?() }
    func makeStream(languages: [String], generation: Int) -> SpeechStream? { nil }
    func recordFailure(_ failure: SonioxFailure, for generation: Int) {}
    func retry() {}
}

/// The first message of a stream, how the audio comes and what to listen for, and the languages to listen for.
enum SonioxConfig {
    static let sampleRate = 16_000
    static let defaultModel = "stt-rt-v6"
    /// Hard audio cap: 30 seconds of 16 kHz mono Int16 PCM (960,000 bytes).
    static let maxAudioBytes = 30 * sampleRate * MemoryLayout<Int16>.size

    /// Endpoint detection on: Soniox says when the speech has ended, most often well before the app's own pause; the
    /// label still waits out a pause to think (`SpokenLabelSession.endpointQuiet`). Never includes an API key.
    static func payload(model: String = defaultModel, languages: [String]) -> Data {
        var body: [String: Any] = ["model": model, "audio_format": "pcm_s16le", "sample_rate": sampleRate, "num_channels": 1,
                                   "enable_endpoint_detection": true]
        let hints = languageHints(languages)
        if !hints.isEmpty { body["language_hints"] = hints }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// The languages Soniox takes as hints. Any other code fails the stream.
    static let supported: Set<String> = [
        "af", "sq", "ar", "az", "eu", "be", "bn", "bs", "bg", "ca", "zh", "hr", "cs", "da", "nl", "en",
        "et", "fi", "fr", "gl", "de", "el", "gu", "he", "hi", "hu", "id", "it", "ja", "kn", "kk", "ko",
        "lv", "lt", "mk", "ms", "ml", "mr", "no", "fa", "pl", "pt", "pa", "ro", "ru", "sr", "sk", "sl",
        "es", "sw", "sv", "tl", "ta", "te", "th", "tr", "uk", "ur", "vi", "cy"
    ]

    /// macOS codes Soniox knows under another name.
    static let aliases: [String: String] = ["nb": "no", "nn": "no", "fil": "tl", "iw": "he", "in": "id", "yue": "zh", "wuu": "zh", "zsm": "ms"]

    /// Base language codes ("zh-Hans-CN" → "zh"), once each, in order, keeping only the ones Soniox takes.
    static func languageHints(_ languages: [String]) -> [String] {
        var seen = Set<String>()
        return languages.compactMap { language in
            let raw = language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
            let base = aliases[raw] ?? raw
            return supported.contains(base) && seen.insert(base).inserted ? base : nil
        }
    }

    /// The Mac's languages in order, then NeatShot's, with English when neither has it: at most 4.
    static func hints(preferred: [String], app: String) -> [String] {
        var languages = preferred + [app]
        if !languages.contains(where: { $0.lowercased().hasPrefix("en") }) { languages.append("en") }
        return Array(languageHints(languages).prefix(4))
    }

    static var preferredLanguages: [String] { hints(preferred: Locale.preferredLanguages, app: L10n.currentCode) }

    /// Whether Chinese on this Mac is written in Traditional characters: the first Chinese of its languages, else NeatShot's.
    static var writesTraditionalChinese: Bool {
        (Locale.preferredLanguages + [L10n.currentCode]).first { $0.lowercased().hasPrefix("zh") }.map(isTraditional) ?? false
    }

    static func isTraditional(_ code: String) -> Bool {
        let code = code.lowercased()
        return code.contains("hant") || ["zh-tw", "zh-hk", "zh-mo"].contains { code.hasPrefix($0) }
    }

    /// Soniox writes Chinese in Simplified characters: Traditional for a Mac set to it.
    static func inScript(_ text: String, traditional: Bool) -> String {
        guard traditional, text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return text }
        return text.applyingTransform(StringTransform(rawValue: "Hans-Hant"), reverse: false) ?? text
    }
}

/// Why a cloud or local stream ended without its words.
enum SonioxFailure: Equatable {
    /// 401 unauthenticated: invalid or revoked API key.
    case invalidKey
    /// 403 permission_denied: key lacks real-time transcription permission.
    case permissionDenied
    /// 402: account balance or monthly budget exhausted.
    case billing
    /// 429: limit_exceeded or max_concurrent_connections_reached.
    case rateLimited
    /// 500 / 503 or other 5xx server error.
    case serverError(Int)
    /// 408 request_timeout.
    case timeout
    /// 413 maximum duration reached.
    case maxDuration
    /// The connection couldn't be made, or broke.
    case connection
    /// Any other server error, with its code.
    case refused(Int?)
}

enum SpeechStreamEvent: Equatable {
    /// Everything heard so far, with the words Soniox may still change.
    case words(String)
    /// Soniox heard the speech end, having heard `heard` seconds of the audio: every word so far is final, though more
    /// may still be said.
    case endpoint(String, heard: TimeInterval)
    /// The last words, all final.
    case finished(String)
    case failed(SonioxFailure)
}

/// A spoken label's audio on its way to the recognizer, and the words that come back on the main thread.
protocol SpeechStream: AnyObject {
    var onEvent: ((SpeechStreamEvent) -> Void)? { get set }
    /// Connects. `config` goes first, ahead of the audio.
    func open(config: Data)
    /// 16 kHz mono pcm_s16le.
    func send(_ audio: Data)
    /// No more audio: asks for the last words.
    func finish()
    func cancel()
}

/// What records a spoken label. Checks put a fake in.
protocol SpeechMicrophone: AnyObject {
    /// `onAudio` gets each piece on the main thread: 16 kHz mono pcm_s16le, its level (0 at -60 dBFS, 1 at 0 dBFS)
    /// and how many seconds it lasts.
    func start(onAudio: @escaping (Data, Double, TimeInterval) -> Void) throws
    func stop()
}

/// The Mac's input through AVAudioEngine, converted to 16 kHz mono Int16 on the audio thread.
/// Enforces a hard PCM byte limit (`maxAudioBytes`) right in the audio tap so capture stops at 30 s even if main stalls.
final class MicrophoneCapture: SpeechMicrophone {
    enum Failure: Error { case unavailable }

    /// Hard PCM cap: 30 seconds of 16 kHz mono Int16 (960,000 bytes).
    static var maxAudioBytes = SonioxConfig.maxAudioBytes

    private final class TapState: @unchecked Sendable {
        private let lock = NSLock()
        private var capturedBytes = 0
        private var stopped = false
        let limit: Int

        init(limit: Int) { self.limit = limit }

        func stop() {
            lock.lock()
            stopped = true
            lock.unlock()
        }

        /// Trims `pcm` to the remaining byte budget; returns nil once stopped or full, and whether this chunk hit the cap.
        func accept(_ pcm: Data, seconds: TimeInterval) -> (data: Data, seconds: TimeInterval, hitLimit: Bool)? {
            lock.lock()
            defer { lock.unlock() }
            let frameBytes = MemoryLayout<Int16>.size
            guard !stopped else { return nil }
            let remaining = limit - capturedBytes
            guard remaining >= frameBytes else {
                stopped = true
                return nil
            }
            let allowed = min(pcm.count, (remaining / frameBytes) * frameBytes)
            guard allowed > 0 else {
                stopped = true
                return nil
            }
            capturedBytes += allowed
            let hitLimit = capturedBytes >= limit
            if hitLimit { stopped = true }
            if allowed < pcm.count {
                let scaled = pcm.count > 0 ? seconds * Double(allowed) / Double(pcm.count) : 0
                return (pcm.prefix(allowed), scaled, true)
            }
            return (pcm, seconds, hitLimit)
        }
    }

    private let engine = AVAudioEngine()
    private var running = false
    private var tapState: TapState?
    private static let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(SonioxConfig.sampleRate), channels: 1, interleaved: true)!

    deinit { stop() }

    func start(onAudio: @escaping (Data, Double, TimeInterval) -> Void) throws {
        guard !running else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let converter = AVAudioConverter(from: format, to: Self.output) else { throw Failure.unavailable }
        let output = Self.output
        let state = TapState(limit: Self.maxAudioBytes)
        tapState = state
        // About a tenth of a second at a time: often enough for the level, seldom enough for the main thread.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format) { [weak self] buffer, _ in
            let level = Self.level(buffer)
            let seconds = Double(buffer.frameLength) / format.sampleRate
            guard let pcm = Self.convert(buffer, with: converter, to: output),
                  let accepted = state.accept(pcm, seconds: seconds) else { return }
            DispatchQueue.main.async {
                onAudio(accepted.data, level, accepted.seconds)
                if accepted.hitLimit { self?.stop() }
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            state.stop()
            tapState = nil
            input.removeTap(onBus: 0)
            throw Failure.unavailable
        }
        running = true
    }

    func stop() {
        tapState?.stop()
        tapState = nil
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// One tap buffer as 16 kHz Int16 bytes. The input block hands the buffer over once, then says there's no more
    /// for now, so the converter keeps its resampling state between buffers.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> Data? {
        guard let converted = Self.converted(buffer, with: converter, to: format), let samples = converted.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(converted.frameLength) * MemoryLayout<Int16>.size)
    }

    /// The same, as a buffer in `format`.
    static func converted(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var handed = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            if handed {
                outStatus.pointee = .noDataNow
                return nil
            }
            handed = true
            outStatus.pointee = .haveData
            return buffer
        }
        return status != .error && converted.frameLength > 0 ? converted : nil
    }

    /// Root-mean-square loudness of the first channel, from 0 at -60 dBFS to 1 at 0 dBFS.
    static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += channel[index] * channel[index] }
        return level(rms: Double((sum / Float(count)).squareRoot()))
    }

    static func level(rms: Double) -> Double {
        let decibels = 20 * log10(max(rms, 0.000_001))
        return min(1, max(0, (decibels + 60) / 60))
    }
}
