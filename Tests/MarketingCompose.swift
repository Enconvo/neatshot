import Cocoa

/// Social cards, Product Hunt and App Store pictures, composed from the renders in marketing/screens.
/// Output (under build/tests/marketing): og/, social/, producthunt/, appstore/, press/, hero/.
struct MktCompose {
    let root: URL
    let languages: [String]

    /// The wordmark and icon on every card, so a renamed product only needs a rerun:
    /// ENSHOT_MARKETING_NAME="New Name" ENSHOT_MARKETING_ICON=path/to/icon.png (project-relative or absolute).
    static let productName = ProcessInfo.processInfo.environment["ENSHOT_MARKETING_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? "NeatShot"
    static let iconPath = ProcessInfo.processInfo.environment["ENSHOT_MARKETING_ICON"].flatMap { $0.isEmpty ? nil : $0 } ?? "Resources/AppIcon.png"

    static let webLocales = ["en", "zh-hans", "zh-hant", "ja", "ko", "es", "fr", "de", "pt-br", "ru"]

    /// The rendered app language whose screenshots a website locale uses.
    func screenLanguage(_ locale: String) -> String {
        let rendered = Set(languages.map(mktSlug))
        return rendered.contains(locale) ? locale : (locale == "zh-hant" && rendered.contains("zh-hans") ? "zh-hans" : "en")
    }

    func shot(_ name: String, _ locale: String, dark: Bool = false) -> CGImage? {
        mktLoad(root.appendingPathComponent("screens/\(screenLanguage(locale))/\(dark ? "dark" : "light")/\(name).png"))
    }

    func write(_ image: CGImage, _ path: String) throws {
        try mktWritePNG(image, to: root.appendingPathComponent(path))
        print("marketing: \(path) \(image.width)×\(image.height)")
    }

    var icon: CGImage {
        let url = Self.iconPath.hasPrefix("/") ? URL(fileURLWithPath: Self.iconPath) : TestEnv.projectDirectory.appendingPathComponent(Self.iconPath)
        return mktLoad(url)!
    }

    func renderAll() throws {
        try press()
        try hero()
        for locale in Self.webLocales {
            let copy = MktCardCopy.of(locale)
            try write(heroCard(NSSize(width: 1200, height: 630), copy, locale, dark: false), "og/og-\(locale).png")
            try write(heroCard(NSSize(width: 1600, height: 900), copy, locale, dark: true), "social/x-\(locale).png")
            try write(squareCard(copy, locale), "social/square-\(locale).png")
        }
        for locale in ["en", "zh-hans"] where Self.webLocales.contains(locale) {
            for (index, slide) in MktSlide.all.enumerated() {
                try write(slideImage(NSSize(width: 1270, height: 760), slide, locale), String(format: "producthunt/gallery-%02d-\(locale).png", index + 1))
            }
        }
        for locale in ["en", "zh-hans", "ja"] {
            for (index, slide) in MktSlide.all.enumerated() {
                try write(slideImage(NSSize(width: 2880, height: 1800), slide, locale), String(format: "appstore/\(locale)/%02d-\(slide.id).png", index + 1))
            }
        }
    }

    // MARK: Hero

    /// The website hero: the annotating overlay on the sample desktop, cropped below the menu bar to 16:10, 2400×1500.
    func hero() throws {
        let crop = CGRect(x: 24 * 2, y: 30 * 2, width: 1392 * 2, height: 870 * 2)
        for slug in languages.map(mktSlug) {
            for dark in [false, true] {
                guard let screen = mktLoad(root.appendingPathComponent("screens/\(slug)/\(dark ? "dark" : "light")/overlay-annotate.png")),
                      let cropped = screen.cropping(to: crop) else { continue }
                try write(mktDraw(NSSize(width: 2400, height: 1500), scale: 1) { mktImage(cropped, $0) }, "hero/hero\(dark ? "-dark" : "").\(slug).png")
            }
        }
    }

    // MARK: Icon

    /// The icon on the macOS grid: an 824/1024 rounded square with its shadow.
    func drawIcon(_ rect: NSRect, shadow: Bool = true) {
        let body = rect.insetBy(dx: rect.width * 100 / 1024, dy: rect.height * 100 / 1024)
        let radius = body.width * 0.2237
        if shadow { mktShadow(rect.width * 0.03, y: rect.width * 0.012, alpha: 0.3) { mktFill(body, NSColor(hex: 0x0A2FA8), radius: radius) } }
        mktClip(body, radius: radius) { mktImage(icon, body) }
        mktStroke(body, NSColor(white: 1, alpha: 0.12), radius: radius, width: max(1, rect.width / 512))
    }

    func press() throws {
        try write(mktDraw(NSSize(width: 1024, height: 1024), scale: 1) { drawIcon($0) }, "press/app-icon-1024.png")
        try write(mktDraw(NSSize(width: 512, height: 512), scale: 1) { drawIcon($0) }, "press/app-icon-512.png")
        try write(icon, "press/app-icon-fullbleed-1024.png")
        // Product Hunt shows the thumbnail in its own rounded frame: the artwork fills it.
        try write(mktDraw(NSSize(width: 240, height: 240), scale: 1) { rect in mktImage(icon, rect) }, "producthunt/thumbnail-240.png")
    }

    // MARK: Backgrounds and type

    func background(_ rect: NSRect, dark: Bool) {
        if dark {
            NSGradient(colors: [NSColor(hex: 0x0D0D0F), NSColor(hex: 0x13151B)])!.draw(in: rect, angle: -90)
        } else {
            NSGradient(colors: [NSColor(hex: 0xF7F7F8), NSColor(hex: 0xEDEEF2)])!.draw(in: rect, angle: -90)
        }
        let glow = NSGradient(colors: [NSColor(hex: 0x1F5BFF, alpha: dark ? 0.30 : 0.16), NSColor(hex: 0x1F5BFF, alpha: 0)])!
        let center = NSPoint(x: rect.maxX - rect.width * 0.18, y: rect.minY + rect.height * 0.25)
        glow.draw(fromCenter: center, radius: 0, toCenter: center, radius: rect.width * 0.55, options: [])
        let blue = NSGradient(colors: [NSColor(hex: 0x8AAEFF, alpha: dark ? 0.16 : 0.18), NSColor(hex: 0x8AAEFF, alpha: 0)])!
        let left = NSPoint(x: rect.minX + rect.width * 0.05, y: rect.maxY)
        blue.draw(fromCenter: left, radius: 0, toCenter: left, radius: rect.width * 0.45, options: [])
    }

    /// The largest font size ≤ `size` at which `text` fits `width` within `lines` lines.
    func fitted(_ text: String, size: CGFloat, weight: NSFont.Weight, locale: String, width: CGFloat, lines: Int) -> NSFont {
        var size = size
        while size > 10 {
            let font = mktFont(size, weight, lang: locale)
            let height = NSAttributedString(string: text, attributes: [.font: font])
                .boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
            // One line of this font, CJK fonts included, is taller than its point size.
            let line = NSAttributedString(string: "Ag国あ", attributes: [.font: font]).boundingRect(with: NSSize(width: 10_000, height: 10_000),
                                                                                                options: [.usesLineFragmentOrigin, .usesFontLeading]).height
            if height <= line * CGFloat(lines) + 1 { return font }
            size -= 1
        }
        return mktFont(size, weight, lang: locale)
    }

    func ink(_ dark: Bool) -> NSColor { dark ? NSColor(hex: 0xF4F4F5) : NSColor(hex: 0x151517) }
    func muted(_ dark: Bool) -> NSColor { dark ? NSColor(hex: 0xB0B0B5) : NSColor(hex: 0x4D4D52) }
    /// Theme.brandText: the accent for text.
    func accent(_ dark: Bool) -> NSColor { dark ? NSColor(hex: 0x9BBAFF) : NSColor(hex: 0x1446D1) }

    /// Icon and name.
    func brand(at point: NSPoint, height: CGFloat, dark: Bool) {
        drawIcon(NSRect(x: point.x - height * 0.1, y: point.y - height * 0.1, width: height * 1.2, height: height * 1.2), shadow: true)
        mktText(Self.productName, NSPoint(x: point.x + height * 1.22, y: point.y + height * 0.14), .systemFont(ofSize: height * 0.56, weight: .bold), ink(dark))
    }

    /// Fact chips: Free · macOS 14+ · …
    @discardableResult
    func chips(_ all: [String], at point: NSPoint, height: CGFloat, locale: String, dark: Bool, centeredIn width: CGFloat? = nil,
               maxWidth: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let font = mktFont(height * 0.44, .semibold, lang: locale)
        let gap = height * 0.3
        // Facts that don't fit are left out from the end.
        var items = all
        func measure(_ items: [String]) -> CGFloat { items.map { mktTextWidth($0, font) + height * 0.9 }.reduce(0, +) + gap * CGFloat(items.count - 1) }
        while items.count > 1, measure(items) > maxWidth { items.removeLast() }
        let widths = items.map { mktTextWidth($0, font) + height * 0.9 }
        let total = measure(items)
        var x = width.map { point.x + ($0 - total) / 2 } ?? point.x
        for (index, item) in items.enumerated() {
            let chip = NSRect(x: x, y: point.y, width: widths[index], height: height)
            mktFill(chip, index == 0 ? NSColor(hex: 0x1F5BFF) : (dark ? NSColor(white: 1, alpha: 0.08) : .white), radius: height / 2)
            if index != 0 { mktStroke(chip, dark ? NSColor(white: 1, alpha: 0.14) : NSColor(hex: 0xDCDCE0), radius: height / 2) }
            mktText(item, NSPoint(x: chip.minX, y: chip.minY + (height - font.ascender + font.descender) / 2 - 1), font,
                    index == 0 ? .white : ink(dark), width: chip.width, align: .center)
            x += widths[index] + gap
        }
        return total
    }

    /// A screenshot with a soft shadow: window shots keep their own rounded corners, desktop shots get a screen's.
    func placeShot(_ image: CGImage, in rect: NSRect, desktop: Bool, dark: Bool, crop: CGRect? = nil) {
        let source = crop.flatMap { image.cropping(to: $0) } ?? image
        let radius = desktop ? max(8, rect.width * 0.012) : 0
        let shadowRadius = rect.width * 0.035
        if desktop {
            mktShadow(shadowRadius, y: shadowRadius * 0.4, alpha: dark ? 0.6 : 0.28) { mktFill(rect, .black, radius: radius) }
            mktClip(rect, radius: radius) { mktImage(source, rect) }
            mktStroke(rect, NSColor(white: dark ? 1 : 0, alpha: dark ? 0.18 : 0.1), radius: radius, width: max(1, rect.width / 1400))
        } else {
            mktShadow(shadowRadius, y: shadowRadius * 0.4, alpha: dark ? 0.6 : 0.28) { mktImage(source, rect) }
        }
    }

    func fit(_ size: CGSize, in box: NSRect, align: (CGFloat, CGFloat) = (0.5, 0.5)) -> NSRect {
        let scale = min(box.width / size.width, box.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: box.minX + (box.width - w) * align.0, y: box.minY + (box.height - h) * align.1, width: w, height: h)
    }

    // MARK: Cards

    /// Text on the left, the annotated capture bleeding off the right edge.
    func heroCard(_ size: NSSize, _ copy: MktCardCopy, _ locale: String, dark: Bool) -> CGImage {
        let annotate = shot("overlay-annotate", locale, dark: dark)
        return mktDraw(size, scale: 1) { rect in
            background(rect, dark: dark)
            let unit = size.width / 1200
            let pad = 64 * unit
            let column = size.width * 0.45
            brand(at: NSPoint(x: pad, y: pad), height: 52 * unit, dark: dark)
            var y = pad + 100 * unit
            let eyebrowFont = mktFont(20 * unit, .semibold, lang: locale)
            let eyebrow = mktText(copy.eyebrow, NSPoint(x: pad, y: y), eyebrowFont, accent(dark), width: column)
            y += eyebrow.height + 12 * unit
            let headlineFont = fitted(copy.headline, size: 58 * unit, weight: .bold, locale: locale, width: column, lines: 3)
            let headline = mktText(copy.headline, NSPoint(x: pad, y: y), headlineFont, ink(dark), width: column, lineHeight: headlineFont.pointSize * 1.12)
            y += headline.height + 18 * unit
            let subFont = fitted(copy.sub, size: 21 * unit, weight: .regular, locale: locale, width: column, lines: 4)
            mktText(copy.sub, NSPoint(x: pad, y: y), subFont, muted(dark), width: column, lineHeight: subFont.pointSize * 1.42)
            chips(copy.facts, at: NSPoint(x: pad, y: size.height - pad - 40 * unit), height: 40 * unit, locale: locale, dark: dark, maxWidth: column + 24 * unit)
            if let annotate {
                // The selection and toolbar part of the desktop, at a readable size.
                let crop = CGRect(x: 70 * 2, y: 92 * 2, width: 1060 * 2, height: 790 * 2)
                let height = size.height - 2 * pad + 30 * unit
                let width = height * crop.width / crop.height
                placeShot(annotate, in: NSRect(x: pad + column + 48 * unit, y: pad - 10 * unit, width: width, height: height), desktop: true, dark: dark, crop: crop)
            }
        }
    }

    /// Centered text at the top, the beautified editor below it.
    func squareCard(_ copy: MktCardCopy, _ locale: String) -> CGImage {
        let size = NSSize(width: 1080, height: 1080)
        let editor = shot("editor-beautify", locale)
        return mktDraw(size, scale: 1) { rect in
            background(rect, dark: false)
            let pad: CGFloat = 72
            let brandWidth: CGFloat = 48 * 1.22 + mktTextWidth(Self.productName, .systemFont(ofSize: 48 * 0.56, weight: .bold))
            brand(at: NSPoint(x: (size.width - brandWidth) / 2, y: pad), height: 48, dark: false)
            var y = pad + 88
            let headline1 = copy.headline.replacingOccurrences(of: "\n", with: " ")
            let headlineFont = fitted(headline1, size: 64, weight: .bold, locale: locale, width: size.width - 2 * pad, lines: 2)
            let headline = mktText(headline1, NSPoint(x: pad, y: y), headlineFont, ink(false), width: size.width - 2 * pad, align: .center,
                                   lineHeight: headlineFont.pointSize * 1.12)
            y += headline.height + 16
            let subFont = fitted(copy.sub, size: 24, weight: .regular, locale: locale, width: size.width - 2 * pad - 40, lines: 3)
            let sub = mktText(copy.sub, NSPoint(x: pad + 20, y: y), subFont, muted(false), width: size.width - 2 * pad - 40, align: .center,
                              lineHeight: subFont.pointSize * 1.4)
            y += sub.height + 28
            chips(copy.facts, at: NSPoint(x: 0, y: y), height: 40, locale: locale, dark: false, centeredIn: size.width, maxWidth: size.width - 2 * pad)
            y += 40 + 44
            if let editor {
                let width = size.width - 2 * 56
                let height = width * CGFloat(editor.height) / CGFloat(editor.width)
                placeShot(editor, in: NSRect(x: 56, y: y, width: width, height: height), desktop: false, dark: false)
            }
        }
    }

    // MARK: Slides

    func slideImage(_ size: NSSize, _ slide: MktSlide, _ locale: String) -> CGImage {
        let text = slide.text(locale)
        return mktDraw(size, scale: 1) { rect in
            background(rect, dark: false)
            let unit = size.width / 1270
            let pad = 48 * unit
            var y = pad
            let titleFont = fitted(text.title, size: 44 * unit, weight: .bold, locale: locale, width: size.width - 4 * pad, lines: 1)
            let title = mktText(text.title, NSPoint(x: pad, y: y), titleFont, ink(false), width: size.width - 2 * pad, align: .center)
            y += title.height + 10 * unit
            let subFont = fitted(text.sub, size: 20 * unit, weight: .regular, locale: locale, width: size.width - 6 * pad, lines: 2)
            let sub = mktText(text.sub, NSPoint(x: 3 * pad, y: y), subFont, muted(false), width: size.width - 6 * pad, align: .center,
                              lineHeight: subFont.pointSize * 1.4)
            y += sub.height + 30 * unit
            let box = NSRect(x: pad * 1.5, y: y, width: size.width - 3 * pad, height: size.height - y - pad * 0.9)
            let main = shot(slide.main, locale)
            if let second = slide.second, let back = shot(second, locale), let main {
                // Two shots: the desktop behind, the window in front and to the right.
                let backRect = fit(CGSize(width: back.width, height: back.height), in: NSRect(x: box.minX, y: box.minY, width: box.width * 0.74, height: box.height * 0.92), align: (0, 0))
                placeShot(back, in: backRect, desktop: slide.secondIsDesktop, dark: false)
                let frontRect = fit(CGSize(width: main.width, height: main.height), in: NSRect(x: box.minX + box.width * 0.36, y: box.minY + box.height * 0.18, width: box.width * 0.64, height: box.height * 0.82), align: (1, 1))
                placeShot(main, in: frontRect, desktop: slide.mainIsDesktop, dark: false)
            } else if let main {
                placeShot(main, in: fit(CGSize(width: main.width, height: main.height), in: box, align: (0.5, 0)), desktop: slide.mainIsDesktop, dark: false)
            }
        }
    }
}

// MARK: - Copy for the cards

struct MktCardCopy {
    let eyebrow: String, headline: String, sub: String, facts: [String]

    static func of(_ locale: String) -> MktCardCopy {
        switch locale {
        case "zh-hans": return MktCardCopy(eyebrow: "Mac 截图与录屏工具", headline: "截图、标注、录屏，一气呵成。",
                                           sub: "区域、窗口与长截图，11 种标注工具，本地文字识别，MP4 / GIF 录屏。免费、原生，数据留在本机。",
                                           facts: ["免费", "macOS 14+", "Apple 芯片与 Intel", "无需账号"])
        case "zh-hant": return MktCardCopy(eyebrow: "Mac 截圖與螢幕錄影工具", headline: "截圖、標註、錄影，一氣呵成。",
                                           sub: "區域、視窗與長截圖，11 種標註工具，本機文字辨識，MP4 / GIF 螢幕錄影。免費、原生，資料留在本機。",
                                           facts: ["免費", "macOS 14+", "Apple 晶片與 Intel", "無需帳號"])
        case "ja": return MktCardCopy(eyebrow: "Mac のスクリーンショット＆画面収録", headline: "撮る。描く。録る。",
                                      sub: "範囲・ウインドウ・スクロールキャプチャ、11 種類の注釈ツール、オンデバイスの文字認識、MP4 / GIF の画面収録。無料・ネイティブ・ローカル完結。",
                                      facts: ["無料", "macOS 14 以降", "Apple シリコン & Intel", "アカウント不要"])
        case "ko": return MktCardCopy(eyebrow: "Mac용 스크린샷 및 화면 녹화", headline: "캡처하고, 표시하고,\n녹화하세요.",
                                      sub: "영역·윈도우·스크롤 캡처, 11가지 주석 도구, 기기 내 텍스트 인식, MP4/GIF 화면 녹화. 무료, 네이티브, 로컬 우선.",
                                      facts: ["무료", "macOS 14 이상", "Apple 실리콘 및 Intel", "계정 불필요"])
        case "es": return MktCardCopy(eyebrow: "Capturas y grabación de pantalla para Mac", headline: "Captura.\nAnota.\nGraba.",
                                      sub: "Capturas de área, ventana y con desplazamiento, 11 herramientas de anotación, OCR en el dispositivo y grabación en MP4/GIF. Gratis, nativa y local.",
                                      facts: ["Gratis", "macOS 14+", "Apple Silicon e Intel", "Sin cuenta"])
        case "fr": return MktCardCopy(eyebrow: "Captures et enregistrement d’écran pour Mac", headline: "Capturez.\nAnnotez.\nEnregistrez.",
                                      sub: "Captures de zone, de fenêtre et défilantes, 11 outils d’annotation, OCR sur l’appareil et enregistrement MP4/GIF. Gratuite, native et locale.",
                                      facts: ["Gratuit", "macOS 14+", "Apple Silicon et Intel", "Sans compte"])
        case "de": return MktCardCopy(eyebrow: "Screenshots und Bildschirmaufnahmen für den Mac", headline: "Aufnehmen.\nMarkieren.\nAufzeichnen.",
                                      sub: "Bereich, Fenster und scrollende Screenshots, 11 Markierungswerkzeuge, Texterkennung auf dem Gerät und MP4/GIF-Aufnahmen. Kostenlos, nativ und lokal.",
                                      facts: ["Kostenlos", "macOS 14+", "Apple Silicon & Intel", "Kein Konto"])
        case "pt-br": return MktCardCopy(eyebrow: "Capturas e gravação de tela para Mac", headline: "Capture.\nAnote.\nGrave.",
                                         sub: "Capturas de área, janela e com rolagem, 11 ferramentas de anotação, OCR no próprio Mac e gravação em MP4/GIF. Grátis, nativo e local.",
                                         facts: ["Grátis", "macOS 14+", "Apple Silicon e Intel", "Sem conta"])
        case "ru": return MktCardCopy(eyebrow: "Скриншоты и запись экрана для Mac", headline: "Снимайте.\nРазмечайте.\nЗаписывайте.",
                                      sub: "Области, окна и длинные скриншоты, 11 инструментов разметки, распознавание текста на устройстве и запись MP4/GIF. Бесплатно, нативно, локально.",
                                      facts: ["Бесплатно", "macOS 14+", "Apple Silicon и Intel", "Без аккаунта"])
        default: return MktCardCopy(eyebrow: "Screenshots and screen recording for Mac", headline: "Capture it.\nMark it up.\nRecord it.",
                                    sub: "Area, window and scrolling captures, 11 annotation tools, on-device text recognition and MP4/GIF recording. Free, native and local-first.",
                                    facts: ["Free", "macOS 14+", "Apple Silicon & Intel", "No account"])
        }
    }
}

struct MktSlide {
    let id: String
    let main: String
    let mainIsDesktop: Bool
    let second: String?
    let secondIsDesktop: Bool
    let copy: [String: (title: String, sub: String)]

    func text(_ locale: String) -> (title: String, sub: String) {
        copy[locale] ?? copy[locale == "zh-hant" ? "zh-hans" : "en"]!
    }

    static let all: [MktSlide] = [
        MktSlide(id: "capture", main: "overlay-select", mainIsDesktop: true, second: nil, secondIsDesktop: false, copy: [
            "en": ("Capture anything on screen", "Area, window or full screen. The window under the pointer is detected, and a pixel loupe lines up every edge."),
            "zh-hans": ("想截哪里，就截哪里", "区域、窗口、全屏随心切换；悬停自动识别窗口，像素放大镜精确对齐边缘。"),
            "ja": ("画面のどこでも、すぐ撮れる", "範囲・ウインドウ・全画面。ポインタの下のウインドウを自動で検出し、ピクセルルーペで端まで正確に。")]),
        MktSlide(id: "annotate", main: "overlay-annotate", mainIsDesktop: true, second: nil, secondIsDesktop: false, copy: [
            "en": ("Mark it up right where you captured it", "Eleven annotation tools on the selection: arrows, numbered steps, highlighter, mosaic, blur, text and more."),
            "zh-hans": ("截完即标，无需切换窗口", "选区上直接使用 11 种标注工具：箭头、步骤编号、荧光笔、马赛克、模糊、文字等。"),
            "ja": ("撮ったその場で注釈を", "選択範囲の上で 11 種類の注釈ツール。矢印、番号、蛍光ペン、モザイク、ぼかし、テキストなど。")]),
        MktSlide(id: "text", main: "ocr", mainIsDesktop: false, second: "scroll", secondIsDesktop: true, copy: [
            "en": ("Copy text out of any picture", "On-device text and QR code recognition, and scrolling captures of whole pages."),
            "zh-hans": ("图片里的文字，一键复制", "本地识别文字与二维码，还能滚动截取整页长图。"),
            "ja": ("画像の文字を、そのままコピー", "オンデバイスで文字と QR コードを認識。ページ全体のスクロールキャプチャにも対応。")]),
        MktSlide(id: "record", main: "video-editor", mainIsDesktop: false, second: "record-setup", secondIsDesktop: true, copy: [
            "en": ("Record your screen, then trim it", "MP4 or GIF with microphone, system sound, clicks and keystrokes, and a built-in editor to trim and export."),
            "zh-hans": ("录屏，然后直接剪辑", "MP4 或 GIF，可录麦克风与系统声音、显示点击与按键；内置编辑器裁剪并导出。"),
            "ja": ("画面を収録して、そのままトリミング", "MP4 または GIF。マイク・システム音声・クリック・キー入力に対応し、内蔵エディタでトリミングして書き出し。")]),
        MktSlide(id: "history", main: "history-search", mainIsDesktop: false, second: nil, secondIsDesktop: false, copy: [
            "en": ("Find any capture by what’s in it", "History searches names, recognized text and QR codes, with screenshots and recordings in one place."),
            "zh-hans": ("按内容找回任意截图", "历史记录可按名称、识别出的文字和二维码搜索，截图与录屏集中管理。"),
            "ja": ("中身の文字で、キャプチャを探せる", "履歴は名前・認識した文字・QR コードで検索。スクリーンショットも収録も一か所に。")]),
        MktSlide(id: "guides", main: "tutorial-editor", mainIsDesktop: false, second: nil, secondIsDesktop: false, copy: [
            "en": ("Turn clicks into a step-by-step guide", "Record steps as you click, cover what’s private, and export HTML, Markdown or PDF."),
            "zh-hans": ("点几下，生成图文教程", "边点击边记录步骤，遮挡敏感信息，导出 HTML、Markdown 或 PDF。"),
            "ja": ("クリックするだけで手順書に", "クリックごとに手順を記録し、機密部分を隠して HTML・Markdown・PDF に書き出し。")])
    ]
}
