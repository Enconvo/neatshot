import Cocoa
import Vision

/// Automatic reading (G32): every language Vision reads, the user's first, detected from the text, so a Mac set to
/// English reads Japanese and Korean, in a helper and here. Before, such a Mac read neither (0% in the measurements).
func runRecognitionLanguageChecks() throws {
    let codes = ["en-US", "fr-FR", "pt-BR", "zh-Hans", "zh-Hant", "yue-Hant", "ko-KR", "ja-JP"]
    let mapped = ["zh-TW", "zh-Hans-US", "zh-HK", "en-GB", "ja", "pt-PT", "ko", "tlh"].map { RecognitionLanguages.code(for: $0, in: codes) ?? "none" }
    check(mapped == ["zh-Hant", "zh-Hans", "zh-Hant", "en-US", "ja-JP", "pt-BR", "ko-KR", "none"],
          "a Mac's language is the one of Vision's codes in its language and script (\(mapped))")

    // Read on the main thread, by the smart highlighter at each stroke and the Recognized Text window.
    var started = Date()
    let supported = RecognitionLanguages.supported
    let listing = Date().timeIntervalSince(started) * 1000
    started = Date()
    for _ in 0..<100 { _ = L10n.recognitionLanguages }
    let each = Date().timeIntervalSince(started) * 10
    print(String(format: "TIMING: Vision's languages listed in %.1f ms, once; automatic languages %.2f ms each", listing, each))
    check(each < 1, String(format: "the automatic languages take under 1 ms on the main thread (%.2f ms)", each))
    let english = RecognitionLanguages.automatic(preferring: ["en-GB", "zh-Hant-TW", "tlh"])
    check(english.detects && Array(english.codes.prefix(2)) == ["en-US", "zh-Hant"] && Set(english.codes) == Set(supported)
          && english.codes.count == supported.count && supported.contains("ko-KR"),
          "automatic is every language Vision reads, once each, the Mac's own first, detected (\(english.codes.prefix(4)) of \(english.codes.count))")
    check(L10n.recognitionLanguages.detects && !RecognitionLanguages.fixed(["en-US"]).detects
          && OCRLanguageChoice.all.first?.languages == L10n.recognitionLanguages && OCRLanguageChoice.all.dropFirst().allSatisfy { !$0.languages.detects },
          "Capture Text reads automatically unless a language is picked in the Recognized Text window")

    // After an update, a line of each of the Mac's languages is read, so Vision prepares them before the first capture.
    // Each its own image: Vision tells one language for a whole image, and read Korean below Chinese as Chinese.
    let warmUp = try CaptureRecognition.warmUpImages(preferring: ["ko-KR", "en-US", "ja-JP"]).map {
        try CaptureRecognition.recognizeHere($0, languages: .automatic(preferring: ["ko-KR"]), cancellation: RecognitionCancellation()).text
    }
    check(warmUp.count == 3 && warmUp[0].contains("Screenshots") && warmUp[1].contains("截图") && warmUp[2].contains("스크린샷"),
          "the warm-up after an update reads English, Chinese and the Mac's first two languages, each by itself (\(warmUp))")

    let english1 = RecognitionLanguages.automatic(preferring: ["en-US"])
    for name in ["Japanese", "Korean"] {
        let sample = languageSamples.first { $0.name == name }!
        let image = languageSampleImage(sample.text)
        let helped = try CaptureRecognition.recognize(image, languages: english1)
        let here = try CaptureRecognition.recognizeHere(image, languages: english1, cancellation: RecognitionCancellation())
        let fixed = try CaptureRecognition.recognize(image, languages: ["en-US"])
        let scores = [helped.text, here.text, fixed.text].map { languageAccuracy($0, sample.text) }
        check(scores[0] > 0.9 && scores[1] > 0.9 && scores[2] < 0.5,
              "an English Mac reads \(name) automatically, in a helper and here, and not when English is picked (\(scores.map { String(format: "%.0f%%", $0 * 100) }))")
    }
}

/// Which languages text recognition reads (G32): how long a reading takes, and how much of the text it gets right,
/// with the languages Vision is given and with its language detection. Only with ENSHOT_TEST_ONLY=LanguageMeasurements:
/// it reads each sample many times, and prints what it measured rather than checking it.
func runRecognitionLanguageMeasurements() throws {
    let probe = VNRecognizeTextRequest()
    probe.recognitionLevel = .accurate
    let supported = (try? probe.supportedRecognitionLanguages()) ?? []
    print("LANGUAGES: Vision text revision \(probe.revision) (supported \(VNRecognizeTextRequest.supportedRevisions.map { String($0) }.joined(separator: ", "))),"
          + " accurate reads \(supported.count): \(supported.joined(separator: " "))")
    print("LANGUAGES: this Mac prefers \(Locale.preferredLanguages.joined(separator: " "))")
    check(!supported.isEmpty, "Vision lists the languages it reads")

    func first(_ preferred: [String]) -> [String] { preferred + supported.filter { !preferred.contains($0) } }
    // The ones with detection first: a stalled reading stops every later one, and they're what ships.
    let setups = [
        LanguageSetup(name: "all, en first, detect", languages: first(["en-US", "zh-Hans"]), detects: true),
        LanguageSetup(name: "all, zh first, detect", languages: first(["zh-Hans", "en-US"]), detects: true),
        LanguageSetup(name: "all, Vision's order, detect", languages: supported, detects: true),
        LanguageSetup(name: "en-US only, detect", languages: ["en-US"], detects: true),
        LanguageSetup(name: "all, zh first, no detect", languages: first(["zh-Hans", "en-US"]), detects: false),
        LanguageSetup(name: "now, Chinese interface", languages: ["zh-Hans", "zh-Hant", "en-US", "ja-JP"], detects: false),
        LanguageSetup(name: "now, English interface", languages: ["en-US", "zh-Hans", "zh-Hant", "ja-JP"], detects: false),
    ]
    let images = languageSamples.map { ($0, languageSampleImage($0.text)) }
    var rows: [(setup: String, sample: String, first: Double, median: Double, accuracy: Double)] = []
    for setup in setups {
        for (sample, image) in images {
            var times: [Double] = [], text = "", failure: String?
            for _ in 0..<4 {
                let request = setup.request(correction: true), qr = VNDetectBarcodesRequest()
                qr.symbologies = [.qr]
                let started = Date()
                do { try CaptureRecognition.perform([request, qr], on: image) } catch { failure = "\(error)"; break }
                times.append(Date().timeIntervalSince(started) * 1000)
                text = readText(request)
            }
            if let failure { print("MEASURE: \(setup.name) | \(sample.name) | failed: \(failure)"); continue }
            let warm = times.dropFirst().sorted()
            let row = (setup: setup.name, sample: sample.name, first: times[0], median: warm[warm.count / 2], accuracy: languageAccuracy(text, sample.text))
            rows.append(row)
            print(String(format: "MEASURE: %@ | %@ | first %.0f ms | median %.0f ms | %.1f%% | %@", row.setup, row.sample, row.first, row.median, row.accuracy * 100,
                         String(text.replacingOccurrences(of: "\n", with: " / ").prefix(70))))
        }
    }
    let known: Set<String> = ["English", "Simplified Chinese", "Traditional Chinese", "Japanese", "Chinese with English"]
    for setup in setups {
        let own = rows.filter { $0.setup == setup.name }
        guard !own.isEmpty else { continue }
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        let old = own.filter { known.contains($0.sample) }, new = own.filter { !known.contains($0.sample) }
        print(String(format: "SUMMARY: %@ | Chinese, Japanese, English %.1f%% in %.0f ms | other languages %.1f%% in %.0f ms",
                     setup.name, mean(old.map(\.accuracy)) * 100, mean(old.map(\.median)), mean(new.map(\.accuracy)) * 100, mean(new.map(\.median))))
    }

    // The smart highlighter reads without language correction, and only needs where the lines and words are.
    for sample in ["English", "Simplified Chinese"] {
        guard let image = images.first(where: { $0.0.name == sample })?.1 else { continue }
        for setup in [setups[5], setups[1], LanguageSetup(name: "zh-Hans, en-US", languages: ["zh-Hans", "en-US"], detects: false)] {
            var times: [Double] = []
            for _ in 0..<6 {
                let request = setup.request(correction: false), started = Date()
                guard (try? CaptureRecognition.perform([request], on: image)) != nil else { break }
                times.append(Date().timeIntervalSince(started) * 1000)
            }
            let warm = times.dropFirst().sorted()
            print(String(format: "HIGHLIGHTER: %@ | %@ | median %.0f ms", setup.name, sample, warm.isEmpty ? -1 : warm[warm.count / 2]))
        }
    }
}

/// How long a full screen of text takes to read (G32): 1920 × 1080 at 1×, like the mini's screen, in this process
/// (waiting up to 120 s) and in new helpers (which give up after 20 s, as in the app). Only with
/// ENSHOT_TEST_ONLY=ScreenMeasurements (automatic read first in the process) or ScreenMeasurementsOld (the four
/// languages read before G32 first).
func runScreenRecognitionMeasurements(oldFirst: Bool) throws {
    let image = screenTextImage()
    let old = RecognitionLanguages.fixed(RecognitionLanguages.chineseJapaneseEnglish), automatic = RecognitionLanguages.automatic()
    VisionGuard.timeoutForTesting = 120
    defer { VisionGuard.timeoutForTesting = nil; RecognitionHelper.resetForTesting() }
    func time(_ label: String, _ work: () throws -> CaptureRecognitionResult) {
        let started = Date()
        do {
            let result = try work()
            print(String(format: "SCREEN: %@ | %.0f ms | %d lines", label, Date().timeIntervalSince(started) * 1000, result.text.split(separator: "\n").count))
        } catch { print(String(format: "SCREEN: %@ | failed after %.0f ms: %@", label, Date().timeIntervalSince(started) * 1000, "\(error)")) }
    }
    let order: [(String, RecognitionLanguages)] = oldFirst ? [("old four", old), ("automatic", automatic)] : [("automatic", automatic), ("old four", old)]
    for (name, languages) in order {
        time("here, \(name), first") { try CaptureRecognition.recognizeHere(image, languages: languages, cancellation: RecognitionCancellation()) }
        time("here, \(name), again") { try CaptureRecognition.recognizeHere(image, languages: languages, cancellation: RecognitionCancellation()) }
    }
    for (name, languages) in order {
        RecognitionHelper.resetForTesting()
        time("helper, \(name), new helper") { try CaptureRecognition.recognize(image, languages: languages) }
        time("helper, \(name), again") { try CaptureRecognition.recognize(image, languages: languages) }
    }
}

/// A 1920 × 1080 screen at 1×: a menu bar and four windows of 13-point text, about 110 lines.
private func screenTextImage() -> CGImage {
    let size = NSSize(width: 1920, height: 1080)
    let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.33, green: 0.45, blue: 0.6, alpha: 1))
    context.fill(CGRect(origin: .zero, size: size))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let font = NSFont.systemFont(ofSize: 13), ink = NSColor(white: 0.1, alpha: 1)
    NSColor(white: 0.95, alpha: 1).setFill()
    NSRect(x: 0, y: size.height - 24, width: size.width, height: 24).fill()
    ("Finder   File   Edit   View   Go   Window   Help" as NSString).draw(at: NSPoint(x: 40, y: size.height - 19), withAttributes: [.font: font, .foregroundColor: ink])
    let lines = ["enshot row 055 • token 3047", "Open Privacy & Security in System Settings to allow access.", "Invoice 4821 is due on 3 November 2026, total $1,249.50.",
                 "The quick brown fox jumps over the lazy dog.", "Desktop Icon Check.txt", "func recognize(_ image: CGImage) throws -> String"]
    for (index, window) in [NSRect(x: 60, y: 520, width: 820, height: 500), NSRect(x: 960, y: 560, width: 900, height: 460),
                            NSRect(x: 60, y: 40, width: 820, height: 440), NSRect(x: 960, y: 40, width: 900, height: 480)].enumerated() {
        NSColor.white.setFill()
        NSBezierPath(roundedRect: window, xRadius: 10, yRadius: 10).fill()
        var y = window.maxY - 40, row = index * 30
        while y > window.minY + 16 {
            let text = "\(lines[row % lines.count]) \(row)"
            (text as NSString).draw(at: NSPoint(x: window.minX + 20, y: y), withAttributes: [.font: font, .foregroundColor: ink])
            y -= 18; row += 1
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

private struct LanguageSetup {
    let name: String
    let languages: [String]
    let detects: Bool

    func request(correction: Bool) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = correction
        request.recognitionLanguages = languages
        request.automaticallyDetectsLanguage = detects
        return request
    }
}

private struct LanguageSample {
    let name: String
    let text: String
}

private let languageSamples = [
    LanguageSample(name: "English", text: "The quick brown fox jumps over the lazy dog.\nInvoice 4821 is due on 3 November 2026, total $1,249.50.\nOpen Privacy & Security in System Settings to allow access."),
    LanguageSample(name: "Simplified Chinese", text: "截图完成后，可以在编辑器里添加箭头和文字。\n文字识别在本机完成，不会上传到服务器。\n请在系统设置中允许屏幕录制权限。"),
    LanguageSample(name: "Traditional Chinese", text: "截圖完成後，可以在編輯器裡加入箭頭和文字。\n文字辨識在本機完成，不會上傳到伺服器。\n請在系統設定中允許螢幕錄製權限。"),
    LanguageSample(name: "Japanese", text: "スクリーンショットを撮ったあと、矢印や文字を追加できます。\n文字認識はこのMacの中だけで行われます。\nシステム設定で画面収録を許可してください。"),
    LanguageSample(name: "Chinese with English", text: "使用 NeatShot 截图后按 Command C 复制。\n版本 1.2.0 已发布，支持 WebP 和 HEIC 格式。\n打开 Settings 中的 Screenshots 页面。"),
    LanguageSample(name: "Korean", text: "스크린샷을 찍은 후 화살표와 텍스트를 추가할 수 있습니다.\n텍스트 인식은 이 Mac에서만 처리됩니다.\n시스템 설정에서 화면 기록을 허용하세요."),
    LanguageSample(name: "Russian", text: "Снимок экрана можно отредактировать и сохранить.\nРаспознавание текста выполняется только на этом Mac.\nРазрешите запись экрана в системных настройках."),
    LanguageSample(name: "French", text: "Après la capture, ajoutez des flèches et du texte.\nLa reconnaissance a lieu sur ce Mac, même hors ligne.\nÉlève naïf, garçon déçu : où êtes-vous allés ?"),
    LanguageSample(name: "German", text: "Nach der Aufnahme können Sie Pfeile und Text hinzufügen.\nDie Texterkennung läuft nur auf diesem Mac.\nGrößere Bildschirmfotos über die Schaltfläche öffnen."),
    LanguageSample(name: "Spanish", text: "Después de la captura, añade flechas y texto.\nEl reconocimiento se realiza solo en este Mac.\n¿Dónde está la configuración de privacidad?"),
    LanguageSample(name: "Arabic", text: "يمكنك إضافة الأسهم والنص بعد التقاط الشاشة.\nيتم التعرف على النص على هذا الجهاز فقط.\nاسمح بتسجيل الشاشة في إعدادات النظام."),
]

/// `text` at 15 points on white, two pixels to the point: a Retina screenshot of a window's text.
private func languageSampleImage(_ text: String) -> CGImage {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 6
    let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 15), .paragraphStyle: paragraph,
                                                                   .foregroundColor: NSColor(white: 0.1, alpha: 1)])
    let height = ceil(attributed.boundingRect(with: NSSize(width: 760, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    let size = NSSize(width: 800, height: height + 40)
    let context = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.scaleBy(x: 2, y: 2)
    attributed.draw(with: NSRect(x: 20, y: 20, width: 760, height: height), options: [.usesLineFragmentOrigin, .usesFontLeading])
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

/// The lines Vision read, top to bottom.
private func readText(_ request: VNRecognizeTextRequest) -> String {
    (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
        .compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

/// How much of `truth` was read: one minus the edit distance over the truth's length, counting characters without spaces,
/// lowercased and in compatibility form (a full-width comma is a comma).
func languageAccuracy(_ read: String, _ truth: String) -> Double {
    func characters(_ text: String) -> [Character] { Array(text.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }) }
    let a = characters(truth), b = characters(read)
    guard !a.isEmpty else { return b.isEmpty ? 1 : 0 }
    var previous = Array(0...b.count), current = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
        current[0] = i
        for j in stride(from: 1, through: b.count, by: 1) {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        }
        swap(&previous, &current)
    }
    return max(0, 1 - Double(previous[b.count]) / Double(a.count))
}
