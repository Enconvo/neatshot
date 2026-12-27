import Foundation

// Captions for a recording: the words heard on its microphone, timed in seconds of the recording, grouped into the
// lines shown over the video. They are kept beside the recording as captions.json, so a user's corrections survive,
// and written as SRT or WebVTT for an exported video. CaptionTranscriber.swift hears the words; CaptionRenderer.swift
// draws the lines.

/// A word heard, in seconds of the recording. `text` carries the punctuation around it ("there,").
struct CaptionWord: Codable, Equatable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
    /// 0…1, when the recognizer gave one.
    var confidence: Double?
}

/// One caption: up to `CaptionGrouping.maxRows` rows shown together from `start` to `end` (seconds of the recording).
struct CaptionLine: Codable, Equatable {
    var start: TimeInterval
    var end: TimeInterval
    /// Top row first. A row has no line breaks of its own.
    var rows: [String]
    /// The words shown, as indices into `RecordingCaptions.words`, so the one being said can stand out; nil once the
    /// text was edited.
    var words: Range<Int>?

    /// The rows as one run of text.
    var text: String { rows.dropFirst().reduce(rows.first ?? "") { CaptionText.joined($0, $1) } }
}

/// How words are grouped into lines. The defaults follow common subtitle practice: 42 characters a row (16 for
/// Chinese and Japanese), two rows, shown for 0.8 to 6 seconds.
struct CaptionGrouping: Codable, Equatable {
    var maxCharactersPerRow = 42
    /// For characters as wide as a Chinese or Japanese one.
    var maxWideCharactersPerRow = 16
    var maxRows = 2
    var minDuration: TimeInterval = 0.8
    var maxDuration: TimeInterval = 6
    /// A silence at least this long between two words ends a line.
    var pause: TimeInterval = 0.6

    /// How long a line stays after its last word, when the next doesn't follow at once.
    static let linger: TimeInterval = 0.4

    init() {}

    private enum CodingKeys: String, CodingKey { case maxCharactersPerRow, maxWideCharactersPerRow, maxRows, minDuration, maxDuration, pause }

    /// Missing or out-of-range values read as the defaults.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CaptionGrouping()
        func read<T: Decodable & Comparable>(_ key: CodingKeys, _ fallback: T, _ range: ClosedRange<T>) -> T {
            guard let value = (try? values.decodeIfPresent(T.self, forKey: key)) ?? nil, range.contains(value) else { return fallback }
            return value
        }
        maxCharactersPerRow = read(.maxCharactersPerRow, defaults.maxCharactersPerRow, 8...200)
        maxWideCharactersPerRow = read(.maxWideCharactersPerRow, defaults.maxWideCharactersPerRow, 4...100)
        maxRows = read(.maxRows, defaults.maxRows, 1...4)
        minDuration = read(.minDuration, defaults.minDuration, 0...10)
        maxDuration = read(.maxDuration, defaults.maxDuration, 1...60)
        pause = read(.pause, defaults.pause, 0.05...10)
    }

    /// The lines for `words` (in order, as `RecordingCaptions` keeps them), none longer than the recording's
    /// `duration` when given.
    ///
    /// A line ends at a pause, before it would need more rows or last longer than allowed, and at the end of a
    /// sentence once it has been shown long enough or is half full. When a line fills up, it breaks after a comma in
    /// its second half rather than mid-phrase. Each line then stays a moment after its last word, at least
    /// `minDuration` in all, without running into the next.
    func lines(for words: [CaptionWord], duration: TimeInterval? = nil) -> [CaptionLine] {
        var groups: [[Int]] = [], current: [Int] = []
        for index in words.indices {
            guard let last = current.last, let first = current.first else { current = [index]; continue }
            let word = words[index], previous = words[last]
            let shown = previous.end - words[first].start
            if word.start - previous.end >= pause || word.end - words[first].start > maxDuration {
                groups.append(current); current = [index]; continue
            }
            if rows(for: (current + [index]).map { words[$0].text }) == nil {
                // Full: break after the last comma in its second half, carrying the words after it along.
                if let comma = current.indices.last(where: { $0 >= current.count / 2 && $0 < current.count - 1 && CaptionText.endsClause(words[current[$0]].text) }) {
                    groups.append(Array(current[...comma]))
                    current = Array(current[(comma + 1)...])
                    if rows(for: (current + [index]).map { words[$0].text }) != nil { current.append(index); continue }
                }
                groups.append(current); current = [index]; continue
            }
            if CaptionText.endsSentence(previous.text), shown >= minDuration || fill(current.map { words[$0].text }) >= 0.5 {
                groups.append(current); current = [index]; continue
            }
            current.append(index)
        }
        if !current.isEmpty { groups.append(current) }

        var lines: [CaptionLine] = groups.map { group in
            let texts = group.map { words[$0].text }
            let rows = (rows(for: texts) ?? [texts]).map { CaptionText.joined($0) }
            return CaptionLine(start: words[group[0]].start, end: words[group[group.count - 1]].end, rows: rows,
                               words: group[0]..<(group[group.count - 1] + 1))
        }
        for index in lines.indices {
            let next = index + 1 < lines.count ? lines[index + 1].start : (duration ?? .infinity)
            let end = min(max(lines[index].end + Self.linger, lines[index].start + minDuration), next)
            lines[index].end = max(end, lines[index].start + 0.05)
        }
        return lines
    }

    /// `text` broken into rows the way the grouping would, for a line whose words were edited by hand.
    func rows(for text: String) -> [String] {
        let tokens = CaptionText.tokens(text)
        guard !tokens.isEmpty else { return [] }
        if let rows = rows(for: tokens) { return rows.map { CaptionText.joined($0) } }
        // Too long for the rows: filled one after another, as many as it takes.
        var rows: [[String]] = [[]]
        for token in tokens {
            if !rows[rows.count - 1].isEmpty, fill(rows[rows.count - 1] + [token]) > 1 { rows.append([]) }
            rows[rows.count - 1].append(token)
        }
        return rows.map { CaptionText.joined($0) }
    }

    /// How much of a row `words` fill when joined: 1 is full.
    func fill(_ words: [String]) -> Double {
        var narrow = 0, wide = 0
        for character in CaptionText.joined(words) {
            if CaptionText.isWide(character) { wide += 1 } else { narrow += 1 }
        }
        return Double(narrow) / Double(maxCharactersPerRow) + Double(wide) / Double(maxWideCharactersPerRow)
    }

    /// `words` in at most `maxRows` rows, or nil when they don't fit. One row when they fit in one; two balanced
    /// rows otherwise, broken after punctuation where that keeps them about even. A word longer than a row has a row
    /// of its own.
    func rows(for words: [String]) -> [[String]]? {
        guard !words.isEmpty else { return [] }
        func fits(_ row: ArraySlice<String>) -> Bool { row.count == 1 || fill(Array(row)) <= 1 }
        if fits(words[...]) { return [words] }
        guard maxRows >= 2, words.count >= 2 else { return nil }
        if maxRows == 2 {
            var best: (score: Double, split: Int)?
            for split in 1..<words.count {
                let top = words[..<split], bottom = words[split...]
                guard fits(top), fits(bottom) else { continue }
                var score = abs(fill(Array(top)) - fill(Array(bottom)))
                if CaptionText.endsSentence(words[split - 1]) { score -= 0.25 } else if CaptionText.endsClause(words[split - 1]) { score -= 0.15 }
                // A slightly longer bottom row reads more easily.
                if fill(Array(bottom)) >= fill(Array(top)) { score -= 0.02 }
                if best.map({ score < $0.score }) ?? true { best = (score, split) }
            }
            return best.map { [Array(words[..<$0.split]), Array(words[$0.split...])] }
        }
        var rows: [[String]] = [[]]
        for word in words {
            if !rows[rows.count - 1].isEmpty, !fits(ArraySlice(rows[rows.count - 1] + [word])) {
                guard rows.count < maxRows else { return nil }
                rows.append([])
            }
            rows[rows.count - 1].append(word)
        }
        return rows
    }
}

/// Spacing and punctuation of caption text, in any language.
enum CaptionText {
    /// Characters as wide as a Chinese or Japanese one: Han, kana, Hangul, and full-width forms and punctuation.
    static func isWide(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        switch value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA960...0xA97F,
             0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD: return true
        default: return false
        }
    }

    private static let closing: Set<Character> = [",", ".", "!", "?", ";", ":", "%", ")", "]", "}", "…", "、", "。", "，", "．", "！", "？", "；", "：", "）", "」", "』", "】", "”", "’"]
    private static let opening: Set<Character> = ["(", "[", "{", "（", "「", "『", "【", "“", "‘", "¿", "¡"]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", "。", "！", "？", "．"]
    private static let clauseEnds: Set<Character> = [",", ";", ":", "—", "–", "、", "，", "；", "："]
    /// Closing quotes and brackets that can follow the punctuation that ends a sentence or clause.
    private static let trailing: Set<Character> = ["\"", "'", ")", "]", "”", "’", "」", "』", "）"]

    /// Whether a word is all punctuation, which goes onto the word before it.
    static func isPunctuation(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
    }

    static func endsSentence(_ word: String) -> Bool { word.reversed().first { !trailing.contains($0) }.map(sentenceEnds.contains) ?? false }
    static func endsClause(_ word: String) -> Bool { word.reversed().first { !trailing.contains($0) }.map(clauseEnds.contains) ?? false }

    /// `left` and `right` as they read: with a space between, except before closing punctuation, after opening
    /// punctuation, and between two wide characters.
    static func joined(_ left: String, _ right: String) -> String {
        guard let last = left.last, let first = right.first else { return left + right }
        if closing.contains(first) || opening.contains(last) || (isWide(last) && isWide(first)) { return left + right }
        return left + " " + right
    }

    static func joined(_ words: [String]) -> String { words.dropFirst().reduce(words.first ?? "") { joined($0, $1) } }

    /// Text typed into a caption, as the words to break into rows: split at spaces, and wide text a character at a
    /// time, with punctuation kept on the character before it.
    static func tokens(_ text: String) -> [String] {
        var tokens: [String] = []
        for piece in text.split(whereSeparator: { $0.isWhitespace }) {
            var latin = ""
            let first = tokens.count
            for character in piece {
                if closing.contains(character), latin.isEmpty, tokens.count > first {
                    tokens[tokens.count - 1].append(character)
                } else if isWide(character) {
                    if !latin.isEmpty { tokens.append(latin); latin = "" }
                    tokens.append(String(character))
                } else {
                    latin.append(character)
                }
            }
            if !latin.isEmpty { tokens.append(latin) }
        }
        return tokens
    }

    /// Timed pieces of text as a recognizer gives them, as words: whitespace dropped, punctuation put onto the word
    /// before it (or the one after, when it opens), and a piece holding several words shared out by length over its
    /// time. Times that aren't finite are dropped; the words come out in order of time.
    static func words(from pieces: [(text: String, start: TimeInterval, end: TimeInterval, confidence: Double?)]) -> [CaptionWord] {
        var words: [CaptionWord] = [], opening = ""
        for piece in pieces where piece.start.isFinite && piece.end.isFinite {
            let parts = piece.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
            guard !parts.isEmpty else { continue }
            let start = max(0, piece.start), end = max(start, piece.end)
            let lengths = parts.map { Double(max(1, $0.count)) }, total = lengths.reduce(0, +)
            var at = start
            for (part, length) in zip(parts, lengths) {
                let next = at + (end - start) * length / total
                defer { at = next }
                if isPunctuation(part) {
                    // Opening punctuation, or a quote before any word, goes onto the next word.
                    if part.allSatisfy(Self.opening.contains) || (words.isEmpty && part.allSatisfy { $0 == "\"" || $0 == "'" }) {
                        opening += part
                    } else if !words.isEmpty {
                        words[words.count - 1].text += part
                    }
                    continue
                }
                words.append(CaptionWord(text: opening + part, start: at, end: next, confidence: piece.confidence))
                opening = ""
            }
        }
        return words.sorted { $0.start < $1.start }
    }
}

/// A recording's captions, as kept in `captions.json` beside it.
struct RecordingCaptions: Codable, Equatable {
    static let fileName = "captions.json"
    static let currentVersion = 1

    var version = Self.currentVersion
    /// The spoken language, as a BCP 47 tag ("en-US").
    var language: String
    /// Every word heard, in order.
    var words: [CaptionWord]
    /// The captions shown, in order and never overlapping.
    var lines: [CaptionLine]
    /// The user changed the lines: making captions again keeps them unless asked to replace them.
    var edited = false
    /// How `lines` were grouped from `words`.
    var grouping = CaptionGrouping()
    /// What heard the words (`CaptionTranscriber.Engine`), and when.
    var engine: String?
    var createdAt: Date?

    /// Captions grouped from `words` (any order) by `grouping`, for a recording `duration` seconds long when known.
    init(language: String, words: [CaptionWord], grouping: CaptionGrouping = CaptionGrouping(), duration: TimeInterval? = nil,
         engine: String? = nil, createdAt: Date? = nil) {
        self.language = language
        self.words = Self.cleaned(words)
        self.grouping = grouping
        self.engine = engine
        self.createdAt = createdAt
        lines = grouping.lines(for: self.words, duration: duration)
    }

    private enum CodingKeys: String, CodingKey { case version, language, words, lines, edited, grouping, engine, createdAt }

    /// Unknown fields are ignored and missing ones read as the defaults; words and lines that aren't usable are left
    /// out, so a file edited elsewhere still opens.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? values.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion
        language = (try? values.decodeIfPresent(String.self, forKey: .language)) ?? ""
        words = Self.cleaned(((try? values.decodeIfPresent([Lenient<CaptionWord>].self, forKey: .words)) ?? nil)?.compactMap(\.value) ?? [])
        lines = Self.cleaned(((try? values.decodeIfPresent([Lenient<CaptionLine>].self, forKey: .lines)) ?? nil)?.compactMap(\.value) ?? [], words: words.count)
        edited = (try? values.decodeIfPresent(Bool.self, forKey: .edited)) ?? false
        grouping = (try? values.decodeIfPresent(CaptionGrouping.self, forKey: .grouping)) ?? CaptionGrouping()
        engine = (try? values.decodeIfPresent(String.self, forKey: .engine)) ?? nil
        createdAt = (try? values.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
    }

    private static func cleaned(_ words: [CaptionWord]) -> [CaptionWord] {
        words.compactMap { word in
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.start.isFinite, word.end.isFinite else { return nil }
            let start = max(0, word.start)
            return CaptionWord(text: text, start: start, end: max(start, word.end), confidence: word.confidence.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil })
        }.sorted { $0.start < $1.start }
    }

    /// Lines in order of time, each ending after it starts and before the next starts, without empty rows.
    private static func cleaned(_ lines: [CaptionLine], words: Int) -> [CaptionLine] {
        var kept: [CaptionLine] = []
        for var line in lines.sorted(by: { $0.start < $1.start }) where line.start.isFinite && line.end.isFinite {
            line.rows = line.rows.flatMap { $0.components(separatedBy: .newlines) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            line.start = max(0, line.start)
            if let last = kept.last { line.start = max(line.start, last.end) }
            if let range = line.words, range.lowerBound < 0 || range.upperBound > words { line.words = nil }
            guard !line.rows.isEmpty, line.end - line.start >= 0.01 else { continue }
            kept.append(line)
        }
        return kept
    }

    // MARK: Reading the lines

    /// The line shown at `time` (seconds of the recording), or nil between lines.
    func lineIndex(at time: TimeInterval) -> Int? { Self.lineIndex(in: lines, at: time) }

    static func lineIndex(in lines: [CaptionLine], at time: TimeInterval) -> Int? {
        // The last line starting at or before `time`.
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        guard low > 0, time < lines[low - 1].end else { return nil }
        return low - 1
    }

    /// The lines as the exported video shows them: in its time, without what was cut away or sped up (sped-up parts
    /// play without sound). A line left with less than 0.2 s of its sound is dropped.
    func lines(for timeMap: VideoTimeMap) -> [CaptionLine] { Self.lines(lines, for: timeMap) }

    static func lines(_ lines: [CaptionLine], for timeMap: VideoTimeMap) -> [CaptionLine] {
        lines.compactMap { line in
            let heard = zip(timeMap.parts, timeMap.rates).compactMap { part, rate -> ClosedRange<TimeInterval>? in
                let lower = max(line.start, part.lowerBound), upper = min(line.end, part.upperBound)
                return rate == 1 && upper > lower ? lower...upper : nil
            }
            guard let first = heard.first, let last = heard.last,
                  heard.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= 0.2 else { return nil }
            var shown = line
            shown.start = timeMap.outputTime(at: first.lowerBound)
            shown.end = timeMap.outputTime(at: last.upperBound)
            return shown
        }
    }

    // MARK: Editing

    /// Replaces a line's text, broken into rows again; empty text removes the line.
    mutating func setText(_ text: String, ofLine index: Int) {
        guard lines.indices.contains(index) else { return }
        let rows = grouping.rows(for: text)
        if rows.isEmpty { lines.remove(at: index) } else if rows != lines[index].rows {
            lines[index].rows = rows
            lines[index].words = nil
        } else { return }
        edited = true
    }

    /// Moves a line, kept after the line before it and before the one after, and at least 0.1 s long. Its words move
    /// and stretch with it, so the word lit as it's said stays the one heard.
    mutating func setTimes(start: TimeInterval, end: TimeInterval, ofLine index: Int) {
        guard lines.indices.contains(index), start.isFinite, end.isFinite else { return }
        let earliest = index > 0 ? lines[index - 1].end : 0
        let latest = index + 1 < lines.count ? lines[index + 1].start : .infinity
        guard latest - earliest >= 0.1 else { return }
        let from = min(max(start, earliest), latest - 0.1)
        let to = min(max(end, from + 0.1), latest)
        let old = lines[index]
        guard from != old.start || to != old.end else { return }
        if let range = old.words, range.upperBound <= words.count {
            let scale = (to - from) / max(0.001, old.end - old.start)
            func moved(_ time: TimeInterval) -> TimeInterval { min(max(from + (time - old.start) * scale, from), to) }
            for word in range {
                words[word].start = moved(words[word].start)
                words[word].end = moved(words[word].end)
            }
        }
        lines[index].start = from
        lines[index].end = to
        edited = true
    }

    mutating func removeLine(at index: Int) {
        guard lines.indices.contains(index) else { return }
        lines.remove(at: index)
        edited = true
    }

    /// The lines grouped again from the words, which discards changes made to them.
    mutating func regroup(_ grouping: CaptionGrouping, duration: TimeInterval? = nil) {
        self.grouping = grouping
        lines = grouping.lines(for: words, duration: duration)
        edited = false
    }

    // MARK: Files

    static func load(from url: URL) -> RecordingCaptions? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RecordingCaptions.self, from: data)
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// The captions as a subtitle file, for the exported video when `timeMap` is given, else for the recording.
    func file(_ format: CaptionFormat, timeMap: VideoTimeMap? = nil) -> String {
        let shown = timeMap.map { lines(for: $0) } ?? lines
        return format == .srt ? CaptionFile.srt(shown) : CaptionFile.webVTT(shown)
    }
}

/// An element of a list that reads as nil when it can't be read, so one bad entry doesn't lose the others.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

enum CaptionFormat: String, CaseIterable {
    case srt, webVTT

    var fileExtension: String { self == .srt ? "srt" : "vtt" }
}

/// SubRip and WebVTT text for caption lines.
enum CaptionFile {
    static func srt(_ lines: [CaptionLine]) -> String {
        var text = "", number = 0
        for line in lines {
            let rows = cueRows(line)
            guard !rows.isEmpty else { continue }
            number += 1
            let (start, end) = milliseconds(line)
            text += "\(number)\n\(timestamp(start, ",")) --> \(timestamp(end, ","))\n" + rows.joined(separator: "\n") + "\n\n"
        }
        return text
    }

    static func webVTT(_ lines: [CaptionLine]) -> String {
        var text = "WEBVTT\n\n"
        for line in lines {
            let rows = cueRows(line).map { $0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
            guard !rows.isEmpty else { continue }
            let (start, end) = milliseconds(line)
            text += "\(timestamp(start, ".")) --> \(timestamp(end, "."))\n" + rows.joined(separator: "\n") + "\n\n"
        }
        return text
    }

    /// Rows without line breaks or empty ones: a blank line would end the cue.
    private static func cueRows(_ line: CaptionLine) -> [String] {
        line.rows.flatMap { $0.components(separatedBy: .newlines) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Whole milliseconds, the end at least one after the start.
    private static func milliseconds(_ line: CaptionLine) -> (Int, Int) {
        let start = Int((max(0, line.start) * 1000).rounded())
        return (start, max(start + 1, Int((max(0, line.end) * 1000).rounded())))
    }

    /// "01:02:03,456" (SRT) or "01:02:03.456" (WebVTT).
    static func timestamp(_ milliseconds: Int, _ separator: Character) -> String {
        let hours = milliseconds / 3_600_000, minutes = milliseconds / 60_000 % 60, seconds = milliseconds / 1000 % 60
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, seconds, String(separator), milliseconds % 1000)
    }
}

/// Why captions couldn't be made.
enum CaptionError: LocalizedError, Equatable {
    case noRecording
    case noMicrophone
    case permissionDenied
    case unsupportedLanguage(String)
    case unavailable
    case modelUnavailable
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noRecording: L("The recording's file is missing.")
        case .noMicrophone: L("This recording has no microphone sound to make captions from.")
        case .permissionDenied: L("Captions need Speech Recognition. Allow NeatShot in System Settings › Privacy & Security › Speech Recognition.")
        case .unsupportedLanguage(let identifier):
            L("Captions can't be made in %@ on this Mac.", Locale.current.localizedString(forIdentifier: identifier) ?? identifier)
        case .unavailable: L("Speech recognition isn't available on this Mac.")
        case .modelUnavailable: L("The speech model couldn't be downloaded. Check your connection and try again.")
        case .failed(let reason): reason
        }
    }
}

extension Notification.Name {
    /// Posted on the main thread after a recording's captions are saved or removed; `object` is the store and
    /// `userInfo["id"]` the recording's UUID.
    static let recordingCaptionsChanged = Notification.Name("ENShot.RecordingCaptionsChanged")
}

// MARK: - In history

extension CaptureStore {
    func captionsURL(_ id: UUID) -> URL { folder(id).appendingPathComponent(RecordingCaptions.fileName) }

    /// The captions kept for a recording; nil without any (or when the file can't be read).
    func captions(for id: UUID) -> RecordingCaptions? { RecordingCaptions.load(from: captionsURL(id)) }

    /// Keeps `captions` beside the recording, or removes them for nil. Main thread.
    func setCaptions(_ captions: RecordingCaptions?, for id: UUID) throws {
        guard FileManager.default.fileExists(atPath: folder(id).path) else { throw CocoaError(.fileNoSuchFile) }
        if let captions {
            try captions.write(to: captionsURL(id))
        } else if FileManager.default.fileExists(atPath: captionsURL(id).path) {
            try FileManager.default.removeItem(at: captionsURL(id))
        }
        NotificationCenter.default.post(name: .recordingCaptionsChanged, object: self, userInfo: ["id": id])
    }

    /// Makes captions for a recording from its microphone and keeps them. Captions the user edited are kept, and
    /// returned as they are, unless `replacingEdited`. `progress` (0…1) is called on any thread.
    @MainActor
    func generateCaptions(for id: UUID, locale: Locale? = nil, replacingEdited: Bool = false,
                          progress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingCaptions {
        let duration = entry(id)?.duration
        return try await generateCaptions(for: id, replacingEdited: replacingEdited) { video in
            try await CaptionTranscriber.transcribe(recording: video, locale: locale, duration: duration, progress: progress)
        }
    }

    /// `generateCaptions` with what hears the recording handed in (checks).
    @MainActor
    func generateCaptions(for id: UUID, replacingEdited: Bool,
                          transcribe: (URL) async throws -> RecordingCaptions) async throws -> RecordingCaptions {
        if !replacingEdited, let kept = captions(for: id), kept.edited { return kept }
        guard let video = videoURL(for: id) else { throw CaptionError.noRecording }
        let made = try await transcribe(video)
        try setCaptions(made, for: id)
        return made
    }
}
