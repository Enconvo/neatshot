import Cocoa
import CoreImage

// Believable desktop and app content for the launch marketing renders (MarketingChecks.swift).
// Every picture is drawn at 2x with top-left coordinates; nothing here is product UI.

// MARK: - Drawing helpers

/// Draws into a top-left-origin context `size` points large at `scale` pixels per point.
func mktDraw(_ size: NSSize, scale: CGFloat = 2, _ body: (NSRect) -> Void) -> CGImage {
    let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    body(NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

/// A font that draws the language's own glyph forms (Japanese kanji are not drawn with a Chinese font).
func mktFont(_ size: CGFloat, _ weight: NSFont.Weight = .regular, lang: String) -> NSFont {
    let bold = weight.rawValue >= NSFont.Weight.semibold.rawValue
    let medium = weight.rawValue >= NSFont.Weight.medium.rawValue
    let name: String?
    switch lang {
    case "ja": name = bold ? "HiraginoSans-W6" : (medium ? "HiraginoSans-W5" : "HiraginoSans-W3")
    case "zh-Hans", "zh-hans": name = bold ? "PingFangSC-Semibold" : (medium ? "PingFangSC-Medium" : "PingFangSC-Regular")
    case "zh-Hant", "zh-hant": name = bold ? "PingFangTC-Semibold" : (medium ? "PingFangTC-Medium" : "PingFangTC-Regular")
    case "ko": name = bold ? "AppleSDGothicNeo-Bold" : (medium ? "AppleSDGothicNeo-Medium" : "AppleSDGothicNeo-Regular")
    default: name = nil
    }
    if let name, let font = NSFont(name: name, size: size) { return font }
    return .systemFont(ofSize: size, weight: weight)
}

@discardableResult
func mktText(_ string: String, _ point: NSPoint, _ font: NSFont, _ color: NSColor, width: CGFloat? = nil,
             align: NSTextAlignment = .left, lineHeight: CGFloat? = nil, kern: CGFloat = 0) -> NSSize {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = align
    paragraph.lineBreakMode = width == nil ? .byClipping : .byWordWrapping
    if let lineHeight { paragraph.minimumLineHeight = lineHeight; paragraph.maximumLineHeight = lineHeight }
    let attributed = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph, .kern: kern])
    if let width {
        let bounds = attributed.boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        attributed.draw(with: NSRect(x: point.x, y: point.y, width: width, height: ceil(bounds.height) + 2), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return NSSize(width: width, height: ceil(bounds.height))
    }
    attributed.draw(at: point)
    return attributed.size()
}

func mktTextWidth(_ string: String, _ font: NSFont) -> CGFloat { (string as NSString).size(withAttributes: [.font: font]).width }

func mktFill(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 0) {
    color.setFill()
    if radius > 0 { NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill() } else { rect.fill() }
}

func mktStroke(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 0, width: CGFloat = 1) {
    color.setStroke()
    let path = NSBezierPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
    path.lineWidth = width
    path.stroke()
}

func mktSymbol(_ name: String, _ rect: NSRect, _ color: NSColor, weight: NSFont.Weight = .regular) {
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: rect.height, weight: weight))?.tinted(color) else { return }
    let size = image.size, scale = min(rect.width / size.width, rect.height / size.height)
    let fitted = NSRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
    image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

func mktImage(_ image: CGImage, _ rect: NSRect, fraction: CGFloat = 1) {
    NSImage(cgImage: image, size: rect.size).draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
}

func mktShadow(_ radius: CGFloat, y: CGFloat, alpha: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: alpha)
    shadow.shadowBlurRadius = radius
    // A flipped context still takes the offset in unflipped terms.
    shadow.shadowOffset = NSSize(width: 0, height: -y)
    shadow.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

func mktClip(_ rect: NSRect, radius: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

func mktTrafficLights(at origin: NSPoint) {
    for (index, color) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
        let rect = NSRect(x: origin.x + CGFloat(index) * 20, y: origin.y, width: 12, height: 12)
        NSColor(hex: UInt32(color)).setFill(); NSBezierPath(ovalIn: rect).fill()
        NSColor(white: 0, alpha: 0.12).setStroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25)); ring.lineWidth = 0.5; ring.stroke()
    }
}

func mktQRCode(_ string: String) -> CGImage {
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(Data(string.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    let output = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    return CIContext().createCGImage(output, from: output.extent)!
}

// MARK: - Palettes and sample copy

struct MktPalette {
    let dark: Bool
    var page: NSColor { dark ? NSColor(hex: 0x1E2120) : .white }
    var sidebar: NSColor { dark ? NSColor(hex: 0x252827) : NSColor(hex: 0xF6F7F6) }
    var chrome: NSColor { dark ? NSColor(hex: 0x2C2F2E) : NSColor(hex: 0xECEEED) }
    var field: NSColor { dark ? NSColor(hex: 0x3A3E3C) : .white }
    var card: NSColor { dark ? NSColor(hex: 0x262A28) : .white }
    var text: NSColor { dark ? NSColor(hex: 0xF1F3F2) : NSColor(hex: 0x171A19) }
    var secondary: NSColor { dark ? NSColor(hex: 0xA9B0AC) : NSColor(hex: 0x5D6461) }
    var line: NSColor { dark ? NSColor(hex: 0x3A3E3C) : NSColor(hex: 0xE2E5E3) }
    /// The sample sites' own chart colour: teal, so it reads as page content rather than the app's blue.
    var accent: NSColor { NSColor(hex: 0x12A594) }
    var accentSoft: NSColor { dark ? NSColor(hex: 0x1D4A45) : NSColor(hex: 0xA6E3DA) }
    var blue: NSColor { NSColor(hex: 0x2F6FDB) }
    var good: NSColor { dark ? NSColor(hex: 0x6BD9A0) : NSColor(hex: 0x04773B) }
    var warn: NSColor { dark ? NSColor(hex: 0xF2B26B) : NSColor(hex: 0x8A4300) }
}

/// Sample content in the language of the screenshot.
struct MktCopy {
    let lang: String
    let site: String, tab: String, otherTab: String
    let nav: [String]
    let crumb: String, heading: String, updated: String, intro: String
    let kpis: [(String, String, String)]
    let chartTitle: String, chartNote: String
    let feedbackTitle: String
    let feedback: [(String, String, Int)]   // title, state, 0 fixed / 1 in progress / 2 planned
    let ownerHeader: String
    let notesTitle: String, notesHeading: String, notes: [String]
    let menuApp: String, menus: [String], clock: String
    let annotationText: String, annotationNote: String
    let poster: (eyebrow: String, title: String, date: String, place: String, talks: [String], register: String)
    let guideTitle: String, guideSteps: [String], guideNote: String
    let admin: (title: String, members: String, newAccount: String, columns: [String], people: [(String, String, String)], nav: [String])
    let history: [String]
    let recordingTitle: String, secondRecording: String
    let articleTitle: String, article: [String]

    static func of(_ lang: String) -> MktCopy {
        switch lang {
        case "zh-Hans": return .zhHans
        case "zh-Hant": return .zhHant
        case "ja": return .ja
        default: return .en
        }
    }

    static let en = MktCopy(
        lang: "en", site: "dashboard.example.com/q3-review", tab: "Q3 Product Review", otherTab: "Release Notes",
        nav: ["Overview", "Users", "Revenue", "Feedback", "Releases", "Settings"],
        crumb: "Reports / Quarterly", heading: "Q3 Product Review", updated: "Updated Oct 21 · Product team",
        intro: "Usage grew steadily after the September release. Feedback below is grouped by status.",
        kpis: [("Weekly active users", "48,210", "+12.4%"), ("Avg. session", "6m 42s", "+3.1%"), ("Crash-free sessions", "99.82%", "+0.2%")],
        chartTitle: "Weekly active users", chartNote: "Last 13 weeks",
        feedbackTitle: "Top feedback",
        feedback: [("PDF export keeps page margins", "Fixed", 0), ("Chart contrast in dark mode", "Fixed", 0),
                   ("Search by date range", "In progress", 1), ("Shortcut conflicts", "Planned", 2)],
        ownerHeader: "Owner",
        notesTitle: "Notes", notesHeading: "Launch checklist",
        notes: ["Final copy review", "Record the demo video", "Press kit screenshots", "Release notes for 1.0", "Reply to beta feedback"],
        menuApp: "Safari", menus: ["File", "Edit", "View", "History", "Bookmarks", "Window", "Help"], clock: "Thu Oct 23  9:41 AM",
        annotationText: "Peak after launch", annotationNote: "Ship this week",
        poster: ("COMMUNITY MEETUP", "Design Systems\nNight", "Thursday, Nov 6 · 7:00 PM", "Hall B, 3rd floor · 120 Market St",
                 ["Tokens at scale", "Motion in native apps", "Accessible color, in practice"], "Register at example.com/meetup"),
        guideTitle: "Invite a new teammate",
        guideSteps: ["Open the admin console", "Click “Members” in the sidebar", "Click “New account”", "Enter the email address",
                     "Choose the “Editor” role", "Click “Send invitation”"],
        guideNote: "The invitation email is sent right away and expires after 7 days.",
        admin: ("Admin console", "Members", "New account", ["Name", "Email", "Role"],
                [("Avery Chen", "avery@example.com", "Owner"), ("Jordan Park", "jordan@example.com", "Editor"),
                 ("Sam Rivera", "sam@example.com", "Editor"), ("Taylor Kim", "taylor@example.com", "Viewer"), ("Riley Ito", "riley@example.com", "Viewer")],
                ["Overview", "Members", "Billing", "Security", "Integrations"]),
        history: ["Q3 Product Review · Browser", "Launch checklist · Notes", "PaymentView.swift · Xcode", "Build log · Terminal",
                  "Design Systems Night · Poster", "Release notes · Scrolling capture", "Invite a teammate · Admin console", "Pricing page · Draft",
                  "Onboarding flow · Figma export"],
        recordingTitle: "Dashboard walkthrough", secondRecording: "Bug repro · export dialog",
        articleTitle: "Release notes 2.4",
        article: ["What's new", "Stacked previews after every capture", "Search screenshots by the text inside them", "Scrolling capture keeps fixed headers once",
                  "Improvements", "Faster history with thousands of captures", "Sharper thumbnails on Retina displays", "Fixes", "Export keeps the chosen file name"])

    static let zhHans = MktCopy(
        lang: "zh-Hans", site: "dashboard.example.com/q3-review", tab: "第三季度产品回顾", otherTab: "版本说明",
        nav: ["概览", "用户", "收入", "反馈", "版本发布", "设置"],
        crumb: "报告 / 季度", heading: "第三季度产品回顾", updated: "10 月 21 日更新 · 产品团队",
        intro: "九月版本发布后使用量稳步增长。以下反馈按处理状态分组。",
        kpis: [("周活跃用户", "48,210", "+12.4%"), ("平均使用时长", "6 分 42 秒", "+3.1%"), ("无崩溃会话", "99.82%", "+0.2%")],
        chartTitle: "周活跃用户", chartNote: "近 13 周",
        feedbackTitle: "热门反馈",
        feedback: [("导出 PDF 保留页边距", "已修复", 0), ("深色模式图表对比度", "已修复", 0), ("按日期范围搜索", "进行中", 1), ("快捷键冲突", "计划中", 2)],
        ownerHeader: "负责人",
        notesTitle: "备忘录", notesHeading: "上线清单",
        notes: ["文案终审", "录制演示视频", "准备媒体素材截图", "撰写 1.0 版本说明", "回复内测反馈"],
        menuApp: "Safari", menus: ["文件", "编辑", "显示", "历史记录", "书签", "窗口", "帮助"], clock: "10月23日 周四 上午9:41",
        annotationText: "上线后达到峰值", annotationNote: "本周上线",
        poster: ("社区分享会", "设计系统\n之夜", "11 月 6 日 周四 19:00", "3 楼 B 厅 · 市场街 120 号",
                 ["规模化的设计令牌", "原生应用中的动效", "无障碍配色实践"], "报名：example.com/meetup"),
        guideTitle: "邀请新同事加入团队",
        guideSteps: ["打开管理后台", "点击侧栏中的“成员”", "点击“新建账号”", "填写邮箱地址", "选择“编辑者”角色", "点击“发送邀请”"],
        guideNote: "邀请邮件会立即发送，7 天后失效。",
        admin: ("管理后台", "成员", "新建账号", ["姓名", "邮箱", "角色"],
                [("陈思远", "siyuan@example.com", "所有者"), ("林可欣", "kexin@example.com", "编辑者"), ("王浩然", "haoran@example.com", "编辑者"),
                 ("赵雨桐", "yutong@example.com", "查看者"), ("周子墨", "zimo@example.com", "查看者")],
                ["概览", "成员", "账单", "安全", "集成"]),
        history: ["第三季度产品回顾 · 浏览器", "上线清单 · 备忘录", "PaymentView.swift · Xcode", "构建日志 · 终端", "设计系统之夜 · 海报",
                  "版本说明 · 长截图", "邀请同事 · 管理后台", "价格页 · 草稿", "新手引导流程 · 设计稿"],
        recordingTitle: "仪表盘功能演示", secondRecording: "问题复现 · 导出对话框",
        articleTitle: "2.4 版本说明",
        article: ["新功能", "每次截图后显示堆叠预览", "按图片中的文字搜索截图", "长截图只保留一次固定顶栏", "改进", "数千张截图时历史依然流畅",
                  "Retina 屏幕上缩略图更清晰", "修复", "导出时保留所选文件名"])

    static let ja = MktCopy(
        lang: "ja", site: "dashboard.example.com/q3-review", tab: "第3四半期プロダクトレビュー", otherTab: "リリースノート",
        nav: ["概要", "ユーザー", "売上", "フィードバック", "リリース", "設定"],
        crumb: "レポート / 四半期", heading: "第3四半期プロダクトレビュー", updated: "10月21日更新 · プロダクトチーム",
        intro: "9月のリリース以降、利用は着実に伸びています。フィードバックは対応状況ごとにまとめています。",
        kpis: [("週間アクティブユーザー", "48,210", "+12.4%"), ("平均利用時間", "6分42秒", "+3.1%"), ("クラッシュなし", "99.82%", "+0.2%")],
        chartTitle: "週間アクティブユーザー", chartNote: "直近13週",
        feedbackTitle: "主なフィードバック",
        feedback: [("PDF 書き出しで余白を保持", "修正済み", 0), ("ダークモードのグラフの見やすさ", "修正済み", 0), ("期間で検索", "対応中", 1), ("ショートカットの競合", "予定", 2)],
        ownerHeader: "担当",
        notesTitle: "メモ", notesHeading: "リリース前チェック",
        notes: ["文言の最終確認", "デモ動画を収録", "プレスキット用スクリーンショット", "1.0 のリリースノート", "ベータのフィードバックに返信"],
        menuApp: "Safari", menus: ["ファイル", "編集", "表示", "履歴", "ブックマーク", "ウインドウ", "ヘルプ"], clock: "10月23日(木) 9:41",
        annotationText: "リリース後にピーク", annotationNote: "今週リリース",
        poster: ("コミュニティミートアップ", "デザインシステム\nナイト", "11月6日(木) 19:00", "3階 B ホール · マーケット通り 120",
                 ["大規模なデザイントークン", "ネイティブアプリのモーション", "アクセシブルな配色の実践"], "申し込み：example.com/meetup"),
        guideTitle: "新しいメンバーを招待する",
        guideSteps: ["管理コンソールを開く", "サイドバーの「メンバー」をクリック", "「新規アカウント」をクリック", "メールアドレスを入力",
                     "「編集者」ロールを選択", "「招待を送信」をクリック"],
        guideNote: "招待メールはすぐに送信され、7日後に期限切れになります。",
        admin: ("管理コンソール", "メンバー", "新規アカウント", ["名前", "メール", "ロール"],
                [("佐藤 美咲", "misaki@example.com", "オーナー"), ("鈴木 健太", "kenta@example.com", "編集者"), ("高橋 遥", "haruka@example.com", "編集者"),
                 ("田中 翔", "sho@example.com", "閲覧者"), ("伊藤 葵", "aoi@example.com", "閲覧者")],
                ["概要", "メンバー", "請求", "セキュリティ", "連携"]),
        history: ["第3四半期レビュー · ブラウザ", "リリース前チェック · メモ", "PaymentView.swift · Xcode", "ビルドログ · ターミナル",
                  "デザインシステムナイト · ポスター", "リリースノート · スクロールキャプチャ", "メンバー招待 · 管理コンソール", "料金ページ · 下書き",
                  "オンボーディング · デザイン書き出し"],
        recordingTitle: "ダッシュボードの操作説明", secondRecording: "不具合の再現 · 書き出しダイアログ",
        articleTitle: "リリースノート 2.4",
        article: ["新機能", "撮影のたびにプレビューを重ねて表示", "画像内の文字でスクリーンショットを検索", "スクロールキャプチャで固定ヘッダーを一度だけ保持",
                  "改善", "数千件の履歴でも快適", "Retina ディスプレイでサムネイルを鮮明に", "修正", "書き出し時に指定したファイル名を保持"])
}

// MARK: - Dashboard page

/// Where the dashboard's parts are, so annotations can point at them. Top-left coordinates inside the page.
struct MktDashboardLayout {
    let page: NSRect
    var sidebar: NSRect { NSRect(x: page.minX, y: page.minY, width: 200, height: page.height) }
    var content: NSRect { NSRect(x: page.minX + 232, y: page.minY + 28, width: page.width - 264, height: page.height - 56) }
    var heading: NSPoint { NSPoint(x: content.minX, y: content.minY + 24) }
    func kpi(_ index: Int) -> NSRect {
        let width = (content.width - 32) / 3
        return NSRect(x: content.minX + CGFloat(index) * (width + 16), y: content.minY + 132, width: width, height: 96)
    }
    var chart: NSRect { NSRect(x: content.minX, y: content.minY + 248, width: content.width * 0.58, height: max(220, content.maxY - content.minY - 248)) }
    var feedback: NSRect { NSRect(x: chart.maxX + 16, y: chart.minY, width: content.maxX - chart.maxX - 16, height: chart.height) }
    static let values: [CGFloat] = [0.34, 0.38, 0.36, 0.42, 0.47, 0.45, 0.52, 0.58, 0.55, 0.66, 0.84, 0.78, 0.8]
    var bars: [NSRect] {
        let plot = NSRect(x: chart.minX + 20, y: chart.minY + 64, width: chart.width - 40, height: chart.height - 100)
        let step = plot.width / CGFloat(Self.values.count)
        return Self.values.enumerated().map { index, value in
            NSRect(x: plot.minX + CGFloat(index) * step + step * 0.18, y: plot.maxY - plot.height * value, width: step * 0.64, height: plot.height * value)
        }
    }
    static let owners = ["mia.chen@example.com", "leo.park@example.com", "ana.ruiz@example.com", "kai.ito@example.com"]
    /// The owner's email on a feedback row, for blurring.
    func ownerRect(_ index: Int) -> NSRect {
        let row = feedbackRow(index), width = mktTextWidth(Self.owners[index], .systemFont(ofSize: 11))
        return NSRect(x: row.maxX - 8 - width, y: row.minY + 16, width: width + 8, height: 18)
    }
    func feedbackRow(_ index: Int) -> NSRect { NSRect(x: feedback.minX + 12, y: feedback.minY + 52 + CGFloat(index) * 48, width: feedback.width - 24, height: 40) }
}

func mktDrawDashboard(_ layout: MktDashboardLayout, _ copy: MktCopy, _ pal: MktPalette, selectedNav: Int = 0) {
    let lang = copy.lang
    mktFill(layout.page, pal.page)
    mktFill(layout.sidebar, pal.sidebar)
    mktFill(NSRect(x: layout.sidebar.maxX - 1, y: layout.page.minY, width: 1, height: layout.page.height), pal.line)
    // Sidebar: product mark and navigation.
    mktFill(NSRect(x: layout.sidebar.minX + 20, y: layout.page.minY + 24, width: 22, height: 22), pal.blue, radius: 6)
    mktText("Northwind", NSPoint(x: layout.sidebar.minX + 50, y: layout.page.minY + 25), .systemFont(ofSize: 14, weight: .bold), pal.text)
    let icons = ["square.grid.2x2", "person.2", "chart.line.uptrend.xyaxis", "bubble.left.and.bubble.right", "shippingbox", "gearshape"]
    for (index, item) in copy.nav.enumerated() {
        let row = NSRect(x: layout.sidebar.minX + 12, y: layout.page.minY + 70 + CGFloat(index) * 36, width: layout.sidebar.width - 24, height: 30)
        if index == selectedNav { mktFill(row, pal.blue.withAlphaComponent(pal.dark ? 0.28 : 0.12), radius: 7) }
        let color = index == selectedNav ? (pal.dark ? NSColor(hex: 0x8DB4F5) : pal.blue) : pal.secondary
        mktSymbol(icons[index % icons.count], NSRect(x: row.minX + 10, y: row.minY + 8, width: 15, height: 14), color)
        mktText(item, NSPoint(x: row.minX + 34, y: row.minY + 6), mktFont(13, index == selectedNav ? .semibold : .regular, lang: lang), index == selectedNav ? pal.text : pal.secondary)
    }
    // Header.
    let c = layout.content
    mktText(copy.crumb, NSPoint(x: c.minX, y: c.minY), mktFont(12, lang: lang), pal.secondary)
    mktText(copy.heading, NSPoint(x: c.minX, y: c.minY + 20), mktFont(28, .bold, lang: lang), pal.text)
    mktText(copy.updated, NSPoint(x: c.minX, y: c.minY + 62), mktFont(12, lang: lang), pal.secondary)
    mktText(copy.intro, NSPoint(x: c.minX, y: c.minY + 88), mktFont(14, lang: lang), pal.text, width: c.width)
    let share = NSRect(x: c.maxX - 96, y: c.minY + 24, width: 96, height: 30)
    mktFill(share, pal.blue, radius: 8)
    mktText(lang == "en" ? "Share" : (lang == "ja" ? "共有" : "分享"), NSPoint(x: share.minX, y: share.minY + 6), mktFont(13, .semibold, lang: lang), .white, width: share.width, align: .center)
    // KPIs.
    for (index, kpi) in copy.kpis.enumerated() {
        let card = layout.kpi(index)
        mktFill(card, pal.card, radius: 10); mktStroke(card, pal.line, radius: 10)
        mktText(kpi.0, NSPoint(x: card.minX + 16, y: card.minY + 14), mktFont(12, lang: lang), pal.secondary)
        mktText(kpi.1, NSPoint(x: card.minX + 16, y: card.minY + 36), mktFont(26, .bold, lang: lang), pal.text)
        let delta = NSRect(x: card.minX + 16, y: card.minY + 70, width: mktTextWidth(kpi.2, .systemFont(ofSize: 11, weight: .semibold)) + 14, height: 18)
        mktFill(delta, pal.good.withAlphaComponent(pal.dark ? 0.22 : 0.12), radius: 9)
        mktText(kpi.2, NSPoint(x: delta.minX + 7, y: delta.minY + 2), .systemFont(ofSize: 11, weight: .semibold), pal.good)
    }
    // Chart.
    let chart = layout.chart
    mktFill(chart, pal.card, radius: 10); mktStroke(chart, pal.line, radius: 10)
    mktText(copy.chartTitle, NSPoint(x: chart.minX + 16, y: chart.minY + 14), mktFont(14, .semibold, lang: lang), pal.text)
    mktText(copy.chartNote, NSPoint(x: chart.minX + 16, y: chart.minY + 34), mktFont(12, lang: lang), pal.secondary)
    let bars = layout.bars
    if let first = bars.first, let last = bars.last {
        for step in 0...3 {
            let y = first.maxY - (first.maxY - chart.minY - 64) * CGFloat(step) / 3
            mktFill(NSRect(x: first.minX, y: y, width: last.maxX - first.minX, height: 1), pal.line.withAlphaComponent(0.7))
        }
    }
    for (index, bar) in bars.enumerated() {
        mktFill(bar, index == 10 ? pal.accent : pal.accentSoft, radius: 3)
        if index % 3 == 0 {
            mktText("W\(27 + index)", NSPoint(x: bar.minX - 4, y: bar.maxY + 8), .systemFont(ofSize: 10), pal.secondary)
        }
    }
    // Feedback.
    let list = layout.feedback
    mktFill(list, pal.card, radius: 10); mktStroke(list, pal.line, radius: 10)
    mktText(copy.feedbackTitle, NSPoint(x: list.minX + 16, y: list.minY + 14), mktFont(14, .semibold, lang: lang), pal.text)
    let owners = MktDashboardLayout.owners
    for (index, item) in copy.feedback.enumerated() {
        let row = layout.feedbackRow(index)
        if index > 0 { mktFill(NSRect(x: row.minX, y: row.minY - 3, width: row.width, height: 1), pal.line) }
        mktText(item.0, NSPoint(x: row.minX + 4, y: row.minY + 1), mktFont(13, lang: lang), pal.text)
        let color = [pal.good, pal.warn, pal.secondary][item.2]
        mktFill(NSRect(x: row.minX + 6, y: row.minY + 23, width: 6, height: 6), color, radius: 3)
        mktText(item.1, NSPoint(x: row.minX + 16, y: row.minY + 18), mktFont(11, .medium, lang: lang), color)
        let font = NSFont.systemFont(ofSize: 11)
        mktText(owners[index], NSPoint(x: row.maxX - 4 - mktTextWidth(owners[index], font), y: row.minY + 18), font, pal.secondary)
    }
}

// MARK: - Windows on the desktop

/// A browser window with the dashboard; returns the page rect.
@discardableResult
func mktDrawBrowser(_ frame: NSRect, _ copy: MktCopy, _ pal: MktPalette) -> MktDashboardLayout {
    mktShadow(40, y: 18, alpha: 0.32) { mktFill(frame, pal.page, radius: 12) }
    let layout = MktDashboardLayout(page: NSRect(x: frame.minX, y: frame.minY + 52, width: frame.width, height: frame.height - 52))
    mktClip(frame, radius: 12) {
        mktFill(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 52), pal.chrome)
        mktFill(NSRect(x: frame.minX, y: frame.minY + 51, width: frame.width, height: 1), pal.line)
        mktTrafficLights(at: NSPoint(x: frame.minX + 16, y: frame.minY + 20))
        for (index, name) in ["sidebar.left", "chevron.left", "chevron.right"].enumerated() {
            mktSymbol(name, NSRect(x: frame.minX + 88 + CGFloat(index) * 30, y: frame.minY + 18, width: 16, height: 15), pal.secondary)
        }
        let address = NSRect(x: frame.minX + frame.width * 0.3, y: frame.minY + 11, width: frame.width * 0.4, height: 30)
        mktFill(address, pal.field, radius: 8)
        mktSymbol("lock.fill", NSRect(x: address.minX + 12, y: address.minY + 9, width: 10, height: 12), pal.secondary)
        mktText(copy.site, NSPoint(x: address.minX + 28, y: address.minY + 7), .systemFont(ofSize: 13), pal.text)
        for (index, name) in ["square.and.arrow.up", "plus", "square.on.square"].enumerated() {
            mktSymbol(name, NSRect(x: frame.maxX - 100 + CGFloat(index) * 30, y: frame.minY + 17, width: 16, height: 16), pal.secondary)
        }
        mktDrawDashboard(layout, copy, pal)
    }
    mktStroke(frame, NSColor(white: pal.dark ? 1 : 0, alpha: pal.dark ? 0.14 : 0.1), radius: 12, width: 1)
    return layout
}

func mktDrawNotes(_ frame: NSRect, _ copy: MktCopy, _ pal: MktPalette) {
    let lang = copy.lang
    mktShadow(30, y: 14, alpha: 0.28) { mktFill(frame, pal.page, radius: 12) }
    mktClip(frame, radius: 12) {
        mktFill(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 44), pal.chrome)
        mktTrafficLights(at: NSPoint(x: frame.minX + 16, y: frame.minY + 16))
        mktText(copy.notesTitle, NSPoint(x: frame.minX + 84, y: frame.minY + 13), mktFont(13, .semibold, lang: lang), pal.secondary)
        mktText(copy.notesHeading, NSPoint(x: frame.minX + 22, y: frame.minY + 64), mktFont(20, .bold, lang: lang), pal.text)
        mktText(lang == "en" ? "Oct 23, 2026" : "2026/10/23", NSPoint(x: frame.minX + 22, y: frame.minY + 94), .systemFont(ofSize: 11), pal.secondary)
        for (index, item) in copy.notes.enumerated() {
            let y = frame.minY + 126 + CGFloat(index) * 34
            let done = index < 2
            let box = NSRect(x: frame.minX + 22, y: y + 2, width: 16, height: 16)
            if done { mktFill(box, NSColor(hex: 0xF5A623), radius: 8); mktSymbol("checkmark", box.insetBy(dx: 4, dy: 4), .white, weight: .bold) }
            else { mktStroke(box, pal.secondary, radius: 8, width: 1.2) }
            mktText(item, NSPoint(x: frame.minX + 48, y: y), mktFont(14, lang: lang), done ? pal.secondary : pal.text)
        }
    }
    mktStroke(frame, NSColor(white: pal.dark ? 1 : 0, alpha: pal.dark ? 0.14 : 0.1), radius: 12, width: 1)
}

func mktWallpaper(_ rect: NSRect, dark: Bool) {
    let colors = dark ? [NSColor(hex: 0x0A0E22), NSColor(hex: 0x1E2160), NSColor(hex: 0x4F3C88)]
                      : [NSColor(hex: 0x34408F), NSColor(hex: 0x8C76CF), NSColor(hex: 0xF0C3B4)]
    NSGradient(colors: colors)!.draw(in: rect, angle: -35)
    // Soft light shapes, like a system wallpaper.
    for (center, radius, alpha) in [(NSPoint(x: 0.82, y: 0.18), 0.55, 0.30), (NSPoint(x: 0.15, y: 0.9), 0.5, 0.22), (NSPoint(x: 0.55, y: 0.55), 0.35, 0.12)] {
        let c = NSPoint(x: rect.minX + rect.width * center.x, y: rect.minY + rect.height * center.y)
        let r = rect.width * radius
        let glow = NSGradient(colors: [NSColor(white: 1, alpha: dark ? alpha * 0.45 : alpha), NSColor(white: 1, alpha: 0)])!
        glow.draw(fromCenter: c, radius: 0, toCenter: c, radius: r, options: [])
    }
}

func mktMenuBar(_ width: CGFloat, _ copy: MktCopy, dark: Bool, recording: String? = nil) {
    let bar = NSRect(x: 0, y: 0, width: width, height: 26)
    mktFill(bar, dark ? NSColor(white: 0, alpha: 0.35) : NSColor(white: 1, alpha: 0.5))
    let ink = dark ? NSColor.white : NSColor(hex: 0x111111)
    let lang = copy.lang
    mktSymbol("apple.logo", NSRect(x: 16, y: 5, width: 16, height: 16), ink)
    var x: CGFloat = 50
    mktText(copy.menuApp, NSPoint(x: x, y: 4), mktFont(13, .bold, lang: lang), ink)
    x += mktTextWidth(copy.menuApp, mktFont(13, .bold, lang: lang)) + 20
    for menu in copy.menus {
        mktText(menu, NSPoint(x: x, y: 4), mktFont(13, lang: lang), ink)
        x += mktTextWidth(menu, mktFont(13, lang: lang)) + 20
    }
    let clockFont = mktFont(13, lang: lang)
    var right = width - 16 - mktTextWidth(copy.clock, clockFont)
    mktText(copy.clock, NSPoint(x: right, y: 4), clockFont, ink)
    for name in ["switch.2", "magnifyingglass", "wifi", "battery.75percent"] {
        let w: CGFloat = name.hasPrefix("battery") ? 26 : 16
        right -= w + 16
        mktSymbol(name, NSRect(x: right, y: 5, width: w, height: 15), ink)
    }
    if let recording {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let w = mktTextWidth(recording, font) + 30
        right -= w + 14
        let pill = NSRect(x: right, y: 3, width: w, height: 20)
        mktFill(pill, Theme.recording, radius: 6)
        mktFill(NSRect(x: pill.minX + 8, y: pill.minY + 6, width: 8, height: 8), .white, radius: 4)
        mktText(recording, NSPoint(x: pill.minX + 21, y: pill.minY + 2), font, .white)
    } else {
        right -= 16 + 16
        mktSymbol("viewfinder", NSRect(x: right, y: 5, width: 16, height: 16), ink, weight: .medium)
    }
}

/// Window frames on the 1440 × 900 marketing desktop, top-left coordinates.
enum MktDesk {
    static let size = NSSize(width: 1440, height: 900)
    static let browser = NSRect(x: 88, y: 76, width: 1010, height: 720)
    static let notes = NSRect(x: 1124, y: 150, width: 280, height: 420)
    /// To the bottom-left coordinates AppKit views use.
    static func flip(_ rect: NSRect, height: CGFloat = size.height) -> NSRect { NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height) }
    static func flip(_ point: NSPoint, height: CGFloat = size.height) -> NSPoint { NSPoint(x: point.x, y: height - point.y) }
}

func mktDesktop(_ copy: MktCopy, dark: Bool, size: NSSize = MktDesk.size, recording: String? = nil, extra: ((NSRect) -> Void)? = nil) -> CGImage {
    let pal = MktPalette(dark: dark)
    return mktDraw(size) { rect in
        mktWallpaper(rect, dark: dark)
        let sx = size.width / MktDesk.size.width, sy = size.height / MktDesk.size.height
        func scaled(_ r: NSRect) -> NSRect { NSRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy) }
        mktDrawNotes(scaled(MktDesk.notes), copy, pal)
        mktDrawBrowser(scaled(MktDesk.browser), copy, pal)
        extra?(rect)
        mktMenuBar(size.width, copy, dark: dark, recording: recording)
    }
}

/// The dashboard page alone, like a window capture without chrome.
func mktDashboardImage(_ copy: MktCopy, dark: Bool, size: NSSize = NSSize(width: 1010, height: 668)) -> CGImage {
    mktDraw(size) { rect in mktDrawDashboard(MktDashboardLayout(page: rect), copy, MktPalette(dark: dark)) }
}

// MARK: - Other captures

func mktPoster(_ copy: MktCopy, size: NSSize = NSSize(width: 840, height: 1120)) -> CGImage {
    let lang = copy.lang, p = copy.poster
    return mktDraw(size) { rect in
        NSGradient(colors: [NSColor(hex: 0x1A1446), NSColor(hex: 0x33206E)])!.draw(in: rect, angle: -70)
        for index in 0..<6 {
            NSColor(hex: 0xA78BFA, alpha: 0.10 + CGFloat(index) * 0.03).setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: rect.width * 0.55 - CGFloat(index) * 40, y: -120 - CGFloat(index) * 40,
                                                   width: 420 + CGFloat(index) * 80, height: 420 + CGFloat(index) * 80))
            ring.lineWidth = 2; ring.stroke()
        }
        mktText(p.eyebrow, NSPoint(x: 72, y: 92), mktFont(24, .semibold, lang: lang), NSColor(hex: 0xC4B5FD), kern: lang == "en" ? 3 : 1)
        mktText(p.title, NSPoint(x: 72, y: 140), mktFont(lang == "en" ? 84 : 76, .bold, lang: lang), .white, width: rect.width - 144, lineHeight: lang == "en" ? 92 : 100)
        mktText(p.date, NSPoint(x: 72, y: 380), mktFont(34, .semibold, lang: lang), .white)
        mktText(p.place, NSPoint(x: 72, y: 432), mktFont(26, lang: lang), NSColor(white: 1, alpha: 0.78))
        mktFill(NSRect(x: 72, y: 500, width: rect.width - 144, height: 2), NSColor(white: 1, alpha: 0.2))
        for (index, talk) in p.talks.enumerated() {
            let y = 536 + CGFloat(index) * 64
            mktText(String(format: "%02d", index + 1), NSPoint(x: 72, y: y), .monospacedDigitSystemFont(ofSize: 26, weight: .semibold), NSColor(hex: 0xC4B5FD))
            mktText(talk, NSPoint(x: 128, y: y - 2), mktFont(30, .medium, lang: lang), .white)
        }
        let qr = NSRect(x: rect.width - 72 - 220, y: rect.height - 72 - 220, width: 220, height: 220)
        mktFill(qr.insetBy(dx: -14, dy: -14), .white, radius: 14)
        NSGraphicsContext.current?.imageInterpolation = .none
        mktImage(mktQRCode("https://example.com/meetup"), qr)
        NSGraphicsContext.current?.imageInterpolation = .high
        mktText(p.register, NSPoint(x: 72, y: rect.height - 140), mktFont(26, .medium, lang: lang), .white, width: rect.width - 144 - 260)
    }
}

func mktCode(dark: Bool = true, size: NSSize = NSSize(width: 900, height: 560)) -> CGImage {
    mktDraw(size) { rect in
        mktFill(rect, NSColor(hex: 0x1F2120))
        mktFill(NSRect(x: 0, y: 0, width: rect.width, height: 34), NSColor(hex: 0x2A2D2B))
        mktText("PaymentView.swift", NSPoint(x: 20, y: 9), .systemFont(ofSize: 12, weight: .medium), NSColor(hex: 0xD9DDDB))
        let lines: [[(String, UInt32)]] = [
            [("import", 0xE879B9), (" SwiftUI", 0xDDDDDD)], [],
            [("struct", 0xE879B9), (" PaymentView", 0x7CE0A8), (": ", 0xDDDDDD), ("View", 0x7CB8F2), (" {", 0xDDDDDD)],
            [("    @State ", 0xE879B9), ("private var", 0xE879B9), (" amount = ", 0xDDDDDD), ("\"\"", 0xF5B66B)],
            [("    @State ", 0xE879B9), ("private var", 0xE879B9), (" isPaying = ", 0xDDDDDD), ("false", 0xE879B9)], [],
            [("    var", 0xE879B9), (" body: ", 0xDDDDDD), ("some", 0xE879B9), (" View", 0x7CB8F2), (" {", 0xDDDDDD)],
            [("        VStack", 0x7CB8F2), ("(spacing: ", 0xDDDDDD), ("16", 0xC7A6FF), (") {", 0xDDDDDD)],
            [("            TextField", 0x7CB8F2), ("(", 0xDDDDDD), ("\"Amount\"", 0xF5B66B), (", text: $amount)", 0xDDDDDD)],
            [("            Button", 0x7CB8F2), ("(", 0xDDDDDD), ("\"Pay now\"", 0xF5B66B), (") { ", 0xDDDDDD), ("Task", 0x7CB8F2), (" { ", 0xDDDDDD), ("await", 0xE879B9), (" pay() } }", 0xDDDDDD)],
            [("                .disabled", 0x7CB8F2), ("(amount.isEmpty || isPaying)", 0xDDDDDD)],
            [("        }", 0xDDDDDD)], [("    }", 0xDDDDDD)], [],
            [("    func", 0xE879B9), (" pay", 0x7CE0A8), ("() ", 0xDDDDDD), ("async", 0xE879B9), (" {", 0xDDDDDD)],
            [("        // ", 0x7F8A85), ("Retry once on a network timeout", 0x7F8A85)],
            [("    }", 0xDDDDDD)], [("}", 0xDDDDDD)]
        ]
        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        for (index, line) in lines.enumerated() {
            let y = 52 + CGFloat(index) * 26
            mktText("\(index + 1)", NSPoint(x: 18, y: y), font, NSColor(hex: 0x5C6461))
            var x: CGFloat = 60
            for (token, color) in line { mktText(token, NSPoint(x: x, y: y), font, NSColor(hex: color)); x += mktTextWidth(token, font) }
        }
    }
}

func mktTerminal(size: NSSize = NSSize(width: 860, height: 520)) -> CGImage {
    mktDraw(size) { rect in
        mktFill(rect, NSColor(hex: 0x141615))
        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        let lines: [(String, UInt32)] = [("~/northwind % swift build -c release", 0xE8ECEA), ("Building for production...", 0xA9B0AC),
            ("[1/42] Compiling Charts DataSeries.swift", 0xA9B0AC), ("[18/42] Compiling App PaymentView.swift", 0xA9B0AC),
            ("PaymentView.swift:31:17: warning: result of call is unused", 0xF2B26B), ("[42/42] Linking Northwind", 0xA9B0AC),
            ("Build complete! (38.42s)", 0x6BD9A0), ("", 0), ("~/northwind % swift test", 0xE8ECEA), ("Test Suite 'All tests' passed.", 0x6BD9A0),
            ("     Executed 214 tests, with 0 failures in 12.9 s", 0xA9B0AC), ("~/northwind % ", 0xE8ECEA)]
        for (index, line) in lines.enumerated() { mktText(line.0, NSPoint(x: 22, y: 22 + CGFloat(index) * 26), font, NSColor(hex: line.1)) }
    }
}

/// A long article page for scrolling captures.
func mktArticle(_ copy: MktCopy, size: NSSize, dark: Bool = false) -> CGImage {
    let pal = MktPalette(dark: dark), lang = copy.lang
    return mktDraw(size) { rect in
        mktFill(rect, pal.page)
        mktFill(NSRect(x: 0, y: 0, width: rect.width, height: 56), pal.blue)
        mktText("Northwind", NSPoint(x: 28, y: 17), .systemFont(ofSize: 17, weight: .bold), .white)
        mktText(copy.articleTitle, NSPoint(x: 28, y: 92), mktFont(30, .bold, lang: lang), pal.text)
        var y: CGFloat = 150
        var section = 0
        while y < rect.height - 60 {
            for (index, item) in copy.article.enumerated() {
                guard y < rect.height - 60 else { break }
                let isHeader = [0, 4, 7].contains(index)
                if isHeader {
                    y += 18
                    mktText(item, NSPoint(x: 28, y: y), mktFont(20, .bold, lang: lang), pal.text)
                    y += 40
                } else {
                    mktFill(NSRect(x: 30, y: y + 8, width: 6, height: 6), pal.accent, radius: 3)
                    mktText(item, NSPoint(x: 48, y: y), mktFont(15, .medium, lang: lang), pal.text)
                    y += 26
                    for line in 0..<2 {
                        mktFill(NSRect(x: 48, y: y + 6, width: (rect.width - 96) * (line == 0 ? 0.92 : 0.6 + CGFloat((index + section) % 3) * 0.1), height: 8), pal.line, radius: 4)
                        y += 20
                    }
                    y += 14
                }
                if index == 3 && section % 2 == 0 {
                    let figure = NSRect(x: 28, y: y, width: rect.width - 56, height: 150)
                    mktFill(figure, pal.sidebar, radius: 10)
                    for bar in 0..<8 {
                        let h = 30 + CGFloat((bar * 37 + section * 13) % 90)
                        mktFill(NSRect(x: figure.minX + 24 + CGFloat(bar) * ((figure.width - 48) / 8), y: figure.maxY - 20 - h, width: (figure.width - 48) / 8 - 12, height: h),
                                bar == 5 ? pal.accent : pal.accentSoft, radius: 3)
                    }
                    y += 170
                }
            }
            section += 1
        }
    }
}

/// The admin console behind the tutorial: `step` decides what is highlighted and open.
func mktAdmin(_ copy: MktCopy, step: Int, size: NSSize = NSSize(width: 1280, height: 800)) -> CGImage {
    let pal = MktPalette(dark: false), lang = copy.lang, a = copy.admin
    return mktDraw(size) { rect in
        mktFill(rect, pal.page)
        mktFill(NSRect(x: 0, y: 0, width: 240, height: rect.height), pal.sidebar)
        mktFill(NSRect(x: 239, y: 0, width: 1, height: rect.height), pal.line)
        mktFill(NSRect(x: 24, y: 28, width: 26, height: 26), pal.blue, radius: 7)
        mktText(a.title, NSPoint(x: 60, y: 30), mktFont(16, .bold, lang: lang), pal.text)
        for (index, item) in a.nav.enumerated() {
            let row = NSRect(x: 14, y: 84 + CGFloat(index) * 42, width: 212, height: 34)
            let selected = step >= 2 ? index == 1 : index == 0
            if selected { mktFill(row, pal.blue.withAlphaComponent(0.12), radius: 8) }
            mktText(item, NSPoint(x: row.minX + 14, y: row.minY + 8), mktFont(15, selected ? .semibold : .regular, lang: lang), selected ? pal.blue : pal.secondary)
        }
        mktText(step >= 2 ? a.members : a.nav[0], NSPoint(x: 280, y: 36), mktFont(28, .bold, lang: lang), pal.text)
        let button = NSRect(x: rect.width - 220, y: 34, width: 180, height: 40)
        mktFill(button, pal.blue, radius: 9)
        mktText("+  " + a.newAccount, NSPoint(x: button.minX, y: button.minY + 10), mktFont(15, .semibold, lang: lang), .white, width: button.width, align: .center)
        let table = NSRect(x: 280, y: 110, width: rect.width - 320, height: 54 + 5 * 64)
        mktStroke(table, pal.line, radius: 10)
        mktFill(NSRect(x: table.minX + 1, y: table.minY + 1, width: table.width - 2, height: 52), pal.sidebar)
        for (index, column) in a.columns.enumerated() {
            mktText(column, NSPoint(x: table.minX + 24 + CGFloat(index) * table.width * 0.36, y: table.minY + 17), mktFont(13, .semibold, lang: lang), pal.secondary)
        }
        for (row, person) in a.people.enumerated() {
            let y = table.minY + 54 + CGFloat(row) * 64
            mktFill(NSRect(x: table.minX, y: y, width: table.width, height: 1), pal.line)
            let avatarColors: [UInt32] = [0x2F6FDB, 0x12A594, 0xF5A623, 0xE8578A, 0x8E6CF1]
            mktFill(NSRect(x: table.minX + 24, y: y + 16, width: 32, height: 32), NSColor(hex: avatarColors[row]), radius: 16)
            mktText(String(person.0.prefix(1)), NSPoint(x: table.minX + 24, y: y + 22), mktFont(14, .bold, lang: lang), .white, width: 32, align: .center)
            mktText(person.0, NSPoint(x: table.minX + 68, y: y + 22), mktFont(15, .medium, lang: lang), pal.text)
            mktText(person.1, NSPoint(x: table.minX + 24 + table.width * 0.36, y: y + 22), .systemFont(ofSize: 15), pal.secondary)
            mktText(person.2, NSPoint(x: table.minX + 24 + table.width * 0.72, y: y + 22), mktFont(15, lang: lang), pal.text)
        }
        if step >= 3 {
            // The New Account sheet.
            mktFill(rect, NSColor(white: 0, alpha: 0.25))
            let sheet = NSRect(x: rect.midX - 260 + 120, y: 150, width: 520, height: 360)
            mktShadow(30, y: 12, alpha: 0.3) { mktFill(sheet, pal.page, radius: 14) }
            mktText(a.newAccount, NSPoint(x: sheet.minX + 32, y: sheet.minY + 28), mktFont(22, .bold, lang: lang), pal.text)
            mktText(a.columns[1], NSPoint(x: sheet.minX + 32, y: sheet.minY + 86), mktFont(13, .semibold, lang: lang), pal.secondary)
            let email = NSRect(x: sheet.minX + 32, y: sheet.minY + 108, width: sheet.width - 64, height: 40)
            mktFill(email, pal.page, radius: 8); mktStroke(email, step == 3 ? pal.blue : pal.line, radius: 8, width: step == 3 ? 2 : 1)
            if step >= 4 { mktText("morgan@example.com", NSPoint(x: email.minX + 12, y: email.minY + 10), .systemFont(ofSize: 15), pal.text) }
            mktText(a.columns[2], NSPoint(x: sheet.minX + 32, y: sheet.minY + 168), mktFont(13, .semibold, lang: lang), pal.secondary)
            let roles = [a.people[0].2, a.people[1].2, a.people[3].2]
            for (index, role) in roles.enumerated() {
                let chip = NSRect(x: sheet.minX + 32 + CGFloat(index) * 150, y: sheet.minY + 192, width: 138, height: 38)
                let on = step >= 5 && index == 1
                mktFill(chip, on ? pal.blue.withAlphaComponent(0.12) : pal.sidebar, radius: 8)
                if on { mktStroke(chip, pal.blue, radius: 8, width: 2) }
                mktText(role, NSPoint(x: chip.minX, y: chip.minY + 10), mktFont(14, on ? .semibold : .regular, lang: lang), on ? pal.blue : pal.text, width: chip.width, align: .center)
            }
            let send = NSRect(x: sheet.maxX - 32 - 190, y: sheet.maxY - 32 - 42, width: 190, height: 42)
            mktFill(send, pal.blue, radius: 9)
            mktText(copy.guideSteps[5].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "Click ", with: "")
                        .replacingOccurrences(of: "点击", with: "").replacingOccurrences(of: "點擊", with: "").replacingOccurrences(of: "をクリック", with: "")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "“”「」\"")),
                    NSPoint(x: send.minX, y: send.minY + 11), mktFont(15, .semibold, lang: lang), .white, width: send.width, align: .center)
        }
    }
}

/// Where each tutorial step clicks in `mktAdmin`, top-left coordinates on a 1280 × 800 picture.
func mktAdminClick(_ step: Int) -> NSPoint {
    let sheetX: CGFloat = 640 - 260 + 120
    switch step {
    case 0: return NSPoint(x: 120, y: 101)
    case 1: return NSPoint(x: 100, y: 143)
    case 2: return NSPoint(x: 1150, y: 54)
    case 3: return NSPoint(x: sheetX + 200, y: 278)
    case 4: return NSPoint(x: sheetX + 32 + 150 + 69, y: 361)
    default: return NSPoint(x: sheetX + 520 - 32 - 95, y: 150 + 360 - 32 - 21)
    }
}

extension MktCopy {
    /// Traditional Chinese sample content, converted from the Simplified copy.
    static let zhHant: MktCopy = {
        let s = MktCopy.zhHans
        func t(_ string: String) -> String { string.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? string }
        return MktCopy(
            lang: "zh-Hant", site: s.site, tab: t(s.tab), otherTab: t(s.otherTab), nav: s.nav.map(t), crumb: t(s.crumb), heading: t(s.heading),
            updated: t(s.updated), intro: t(s.intro), kpis: s.kpis.map { (t($0.0), t($0.1), $0.2) }, chartTitle: t(s.chartTitle), chartNote: t(s.chartNote),
            feedbackTitle: t(s.feedbackTitle), feedback: s.feedback.map { (t($0.0), t($0.1), $0.2) }, ownerHeader: t(s.ownerHeader),
            notesTitle: t(s.notesTitle), notesHeading: t(s.notesHeading), notes: s.notes.map(t), menuApp: s.menuApp,
            menus: ["檔案", "編輯", "顯示方式", "瀏覽記錄", "書籤", "視窗", "說明"], clock: "10月23日 週四 上午9:41",
            annotationText: t(s.annotationText), annotationNote: t(s.annotationNote),
            poster: (t(s.poster.eyebrow), t(s.poster.title), t(s.poster.date), t(s.poster.place), s.poster.talks.map(t), t(s.poster.register)),
            guideTitle: t(s.guideTitle), guideSteps: s.guideSteps.map(t), guideNote: t(s.guideNote),
            admin: (t(s.admin.title), t(s.admin.members), t(s.admin.newAccount), s.admin.columns.map(t), s.admin.people.map { (t($0.0), $0.1, t($0.2)) }, s.admin.nav.map(t)),
            history: s.history.map(t), recordingTitle: t(s.recordingTitle), secondRecording: t(s.secondRecording),
            articleTitle: t(s.articleTitle), article: s.article.map(t))
    }()
}
