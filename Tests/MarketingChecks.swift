import AVFoundation
import Cocoa
import Vision

/// Launch marketing renders: the real app UI with believable sample content, at 2x, in English, Simplified Chinese
/// and Japanese, light and dark, written to build/tests/marketing/screens/<lang>/<look>/<name>.png; then the
/// social cards, Product Hunt and App Store pictures composed from them (MarketingCompose.swift).
/// Runs only with ENSHOT_TEST_ONLY=Marketing; ENSHOT_MARKETING_LANGS=en limits the languages for a quick look.
/// ENSHOT_MARKETING_STEP splits a render into retryable processes (marketing/scripts/render-mini.sh):
/// "shots" renders only the screenshots of the given languages, "compose" only the cards from the screenshots on disk;
/// unset does both from scratch.
func runMarketingChecks() throws {
    let root = TestEnv.output.appendingPathComponent("marketing", isDirectory: true)
    let step = ProcessInfo.processInfo.environment["ENSHOT_MARKETING_STEP"] ?? "all"
    let languages = ProcessInfo.processInfo.environment["ENSHOT_MARKETING_LANGS"].map { $0.split(separator: ",").map(String.init) }
        ?? ["en", "zh-Hans", "zh-Hant", "ja"]
    if step == "all" { try? FileManager.default.removeItem(at: root) }
    if step == "shots" {
        for lang in languages { try? FileManager.default.removeItem(at: root.appendingPathComponent("screens/\(mktSlug(lang))")) }
    }
    if step == "compose" {
        for folder in ["og", "social", "producthunt", "appstore", "press", "hero"] { try? FileManager.default.removeItem(at: root.appendingPathComponent(folder)) }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    // The test binary has no bundle icon, so the sidebar would show a generic folder: use the app's own icon as
    // macOS draws it for the built NeatShot.app on this Mac, or the icon's source art when no build is here.
    let originalIcon = NSApp.applicationIconImage
    let builtApp = ["build/Release/NeatShot.app", "build/Debug/NeatShot.app"].map { TestEnv.projectDirectory.appendingPathComponent($0).path }
        .first { FileManager.default.fileExists(atPath: $0) }
    NSApp.applicationIconImage = builtApp.map { NSWorkspace.shared.icon(forFile: $0) }
        ?? NSImage(contentsOf: TestEnv.projectDirectory.appendingPathComponent("Resources/AppIcon.png"))
    defer { NSApp.applicationIconImage = originalIcon }
    let originalLibrary = RecordingServices.library
    let originalDevices = RecordingDevices.overrideForTesting
    let originalOpensDevices = RecordingAccess.opensDevices
    let originalInputMonitoring = RecordingAccess.inputMonitoring
    defer {
        RecordingAccess.inputMonitoring = originalInputMonitoring
        RecordingServices.library = originalLibrary
        RecordingDevices.overrideForTesting = originalDevices
        RecordingAccess.opensDevices = originalOpensDevices
        PinManager.shared.closeAll()
    }
    RecordingAccess.opensDevices = false
    RecordingAccess.inputMonitoring = { true }
    RecordingDevices.overrideForTesting = (microphones: [RecordingDevices.Device(id: "mic.builtin", name: "MacBook Pro Microphone")], cameras: [])
    for lang in languages where step != "compose" {
        try withLanguage(lang) {
            let shots = MktShots(lang: lang, root: root)
            try shots.renderAll()
        }
    }
    guard step != "shots" else { return check(true, "marketing screenshots written for \(languages.joined(separator: ", "))") }
    try MktCompose(root: root, languages: languages).renderAll()
    mktReportOldNames(root)
    check(true, "marketing renders written to \(root.path)")
}

/// Reads the text of every screenshot, hero and OG card and prints each line that still shows the old product name
/// ("marketing: old name …"), so a rename can be checked without opening 150 images.
func mktReportOldNames(_ root: URL) {
    let folders = ["screens", "hero", "og"]
    var found = 0
    for folder in folders {
        guard let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { continue }
        for case let url as URL in files where url.pathExtension == "png" {
            guard let image = mktLoad(url) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            for line in (request.results ?? []).compactMap({ $0.topCandidates(1).first?.string }) where line.range(of: #"(?i)\benshot"#, options: .regularExpression) != nil {
                found += 1
                print("marketing: old name \(url.path.replacingOccurrences(of: root.path + "/", with: "")): \(line)")
            }
        }
    }
    print("marketing: old name check found \(found) line(s)")
    mktReportOldGreen(root)
}

/// Counts pixels near the old brand green #07C160 in every picture and prints the ones that still have some
/// ("marketing: old green …"). Success greens (#189449, #04773B, #6BD9A0) are far enough away not to count.
func mktReportOldGreen(_ root: URL) {
    var flagged = 0
    for folder in ["screens", "hero", "og", "social", "producthunt", "appstore", "press"] {
        guard let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { continue }
        for case let url as URL in files where url.pathExtension == "png" {
            guard let image = mktLoad(url) else { continue }
            let width = image.width, height = image.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { continue }
            var count = 0
            for index in stride(from: 0, to: pixels.count, by: 8) where pixels[index + 3] > 200 {
                let r = Int(pixels[index]) - 0x07, g = Int(pixels[index + 1]) - 0xC1, b = Int(pixels[index + 2]) - 0x60
                if r * r + g * g + b * b < 36 * 36 { count += 1 }
            }
            if count > 40 {
                flagged += 1
                print("marketing: old green \(url.path.replacingOccurrences(of: root.path + "/", with: "")): \(count) px")
            }
        }
    }
    print("marketing: old green check flagged \(flagged) picture(s)")
}

// MARK: - Rendering

/// `view` at 2x on any display (the mini's is 1x).
func mktRender(_ view: NSView, scale: CGFloat = 2) -> CGImage {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let bounds = view.bounds.integral
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = bounds.size
    view.cacheDisplay(in: bounds, to: rep)
    if let image = rep.cgImage, let raster = TestRaster(image), raster.hasVisiblePixels { return image }
    // The layer-tree fallback the regression snapshots use, at 1x.
    let fallback = renderedTestBitmap(of: view)!
    print("NOTE: marketing: \(type(of: view)) rendered through the 1x layer fallback")
    return fallback.cgImage!
}

/// Lets windows lay out, load thumbnails and settle before a render.
func mktSettle(_ window: NSWindow, _ seconds: TimeInterval = 0.4, until ready: () -> Bool = { true }) {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    let deadline = Date(timeIntervalSinceNow: 8)
    repeat { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) } while !ready() && Date() < deadline
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    window.contentView?.layoutSubtreeIfNeeded()
}

/// A window as it looks on screen: its content, the title bar it draws or AppKit draws, traffic lights and rounded corners.
func mktFramedWindow(_ window: NSWindow) -> CGImage {
    let content = window.contentView!
    let rendered = mktRender(content)
    let frame = window.frame.size
    let contentHeight = content.bounds.height
    let titlebar = max(0, frame.height - contentHeight)
    let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let buttons: [NSRect] = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
        guard let button = window.standardWindowButton(type), !button.isHidden else { return nil }
        let rect = button.convert(button.bounds, to: nil)
        return NSRect(x: rect.minX, y: frame.height - rect.maxY, width: rect.width, height: rect.height)
    }
    return mktDraw(frame) { rect in
        mktClip(rect, radius: 10) {
            if titlebar > 0 {
                mktFill(NSRect(x: 0, y: 0, width: rect.width, height: titlebar), dark ? NSColor(hex: 0x2B2B2B) : NSColor(hex: 0xE9E9E9))
                let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
                mktText(window.title, NSPoint(x: 0, y: (titlebar - 17) / 2), font, dark ? NSColor(white: 1, alpha: 0.85) : NSColor(white: 0, alpha: 0.85),
                        width: rect.width, align: .center)
            }
            mktImage(rendered, NSRect(x: 0, y: titlebar, width: rect.width, height: contentHeight))
        }
        for (index, button) in buttons.enumerated() {
            let circle = NSRect(x: button.midX - 6, y: button.midY - 6, width: 12, height: 12)
            NSColor(hex: [0xFF5F57, 0xFEBC2E, 0x28C840][index]).setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
        mktStroke(rect, NSColor(white: dark ? 1 : 0, alpha: dark ? 0.16 : 0.12), radius: 10, width: 1)
    }
}

func mktWritePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let rep = NSBitmapImageRep(cgImage: image)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

func mktLoad(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

/// Folder names the website uses.
func mktSlug(_ lang: String) -> String { lang.lowercased() }

// MARK: - Shots

struct MktShots {
    let lang: String
    let root: URL
    var copy: MktCopy { MktCopy.of(lang) }

    enum Look: String, CaseIterable { case light, dark
        var appearance: NSAppearance { NSAppearance(named: self == .dark ? .darkAqua : .aqua)! }
    }

    func url(_ name: String, _ look: Look) -> URL {
        root.appendingPathComponent("screens/\(mktSlug(lang))/\(look.rawValue)/\(name).png")
    }

    func save(_ image: CGImage, _ name: String, _ look: Look) throws {
        try mktWritePNG(image, to: url(name, look))
        print("marketing: screens/\(mktSlug(lang))/\(look.rawValue)/\(name).png \(image.width)×\(image.height)")
    }

    func renderAll() throws {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-marketing-" + UUID().uuidString)!)
        settings.annotationColorIndex = 0
        settings.overlayAutoHide = 0
        settings.recordingOptions = recordingOptions()
        // A new user's folders: the mini may still have an "ENShot" folder from earlier versions, which the app would keep using.
        let home = FileManager.default.homeDirectoryForCurrentUser
        settings.saveFolder = home.appendingPathComponent("Pictures/NeatShot", isDirectory: true)
        settings.recordingFolder = home.appendingPathComponent("Movies/NeatShot", isDirectory: true)
        let video = try makeVideo()
        let store = TestEnv.store("marketing-\(lang)", indexesText: false)
        let ids = try fillStore(store, video: video)
        RecordingServices.library = store
        for look in Look.allCases {
            try autoreleasepool { try overlay(look, settings: settings) }
            try autoreleasepool { try editor(look) }
            try autoreleasepool { try quick(look, store: store, ids: ids, settings: settings) }
            try autoreleasepool { try ocr(look, settings: settings) }
            try autoreleasepool { try scroll(look) }
            try autoreleasepool { try recordSetup(look) }
            try autoreleasepool { try recordHUD(look) }
            try autoreleasepool { try videoEditor(look, store: store, id: ids.recording, settings: settings) }
            try autoreleasepool { try mainWindow(look, store: store, ids: ids, settings: settings) }
            try autoreleasepool { try tutorial(look) }
            try autoreleasepool { try inspector(look) }
        }
    }

    // MARK: Capture overlay

    func overlay(_ look: Look, settings: AppSettings) throws {
        let size = MktDesk.size
        let desktop = mktDesktop(copy, dark: look == .dark)
        let windows = [DetectedWindow(windowID: 4242, ownerName: "Safari", title: copy.tab, frame: MktDesk.flip(MktDesk.browser)),
                       DetectedWindow(windowID: 4343, ownerName: copy.notesTitle, title: copy.notesHeading, frame: MktDesk.flip(MktDesk.notes)),
                       DetectedWindow(windowID: 0, ownerName: "Screen", title: L("Full Screen"), frame: NSRect(origin: .zero, size: size))]
        func makeCanvas() -> (ScreenshotCanvasView, NSWindow, CanvasDelegate) {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                              screenCGImage: desktop, detectedWindows: windows, mode: .area, settings: settings)
            let delegate = CanvasDelegate()
            canvas.delegate = delegate
            window.contentView = canvas
            window.makeFirstResponder(canvas)
            return (canvas, window, delegate)
        }
        func send(_ type: NSEvent.EventType, _ point: NSPoint, to canvas: ScreenshotCanvasView) {
            let event = mouseEvent(type, point.x, point.y, window: canvas.window!)
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            case .leftMouseUp: canvas.mouseUp(with: event)
            default: canvas.mouseMoved(with: event)
            }
        }
        // Points are given top-left; the canvas takes bottom-left.
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { MktDesk.flip(NSPoint(x: x, y: y)) }
        func drag(_ tool: AnnotationTool, _ from: NSPoint, _ to: NSPoint, _ canvas: ScreenshotCanvasView, via: [NSPoint] = []) {
            canvas.toolbar.selectTool(tool)
            send(.leftMouseDown, from, to: canvas)
            for point in via + [NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), to] { send(.leftMouseDragged, point, to: canvas) }
            send(.leftMouseUp, to, to: canvas)
        }

        // Selecting: the browser window is detected under the pointer, with the loupe.
        do {
            let (canvas, window, _) = makeCanvas()
            window.appearance = look.appearance
            let hover = MktDashboardLayout(page: NSRect(x: MktDesk.browser.minX, y: MktDesk.browser.minY + 52, width: MktDesk.browser.width,
                                                       height: MktDesk.browser.height - 52)).bars[10]
            send(.mouseMoved, p(hover.minX + 1, hover.minY + 2), to: canvas)
            mktSettle(window, 0.1)
            try save(mktRender(canvas), "overlay-select", look)
            window.close()
        }
        // Annotating the dashboard in place.
        do {
            let (canvas, window, _) = makeCanvas()
            window.appearance = look.appearance
            let layout = MktDashboardLayout(page: NSRect(x: MktDesk.browser.minX, y: MktDesk.browser.minY + 52, width: MktDesk.browser.width, height: MktDesk.browser.height - 52))
            let selection = NSRect(x: layout.content.minX - 16, y: layout.kpi(0).minY - 16, width: layout.content.width + 32,
                                   height: layout.chart.maxY - layout.kpi(0).minY + 32)
            send(.mouseMoved, p(selection.minX, selection.minY), to: canvas)
            send(.leftMouseDown, p(selection.minX, selection.minY), to: canvas)
            send(.leftMouseDragged, p(selection.midX, selection.midY), to: canvas)
            send(.leftMouseDragged, p(selection.maxX, selection.maxY), to: canvas)
            send(.leftMouseUp, p(selection.maxX, selection.maxY), to: canvas)
            let peak = layout.bars[10].insetBy(dx: -6, dy: -8)
            drag(.rectangle, p(peak.minX, peak.minY), p(peak.maxX, peak.maxY), canvas)
            canvas.toolbar.selectTool(.step)
            send(.leftMouseDown, p(peak.minX - 2, peak.minY - 2), to: canvas); send(.leftMouseUp, p(peak.minX - 2, peak.minY - 2), to: canvas)
            let row = layout.feedbackRow(2)
            drag(.highlighter, p(row.minX + 2, row.minY + 10), p(row.minX + 18 + mktTextWidth(copy.feedback[2].0, mktFont(13, lang: lang)), row.minY + 10), canvas)
            canvas.toolbar.selectTool(.step)
            send(.leftMouseDown, p(row.minX - 20, row.minY + 2), to: canvas); send(.leftMouseUp, p(row.minX - 20, row.minY + 2), to: canvas)
            for index in 0..<4 {
                let owner = layout.ownerRect(index)
                drag(.blur, p(owner.minX, owner.minY), p(owner.maxX, owner.maxY), canvas)
            }
            drag(.arrow, p(peak.minX - 150, peak.minY + 30), p(peak.minX - 10, peak.minY + 56), canvas)
            canvas.toolbar.selectTool(.text)
            let label = p(peak.minX - 300, peak.minY + 8)
            send(.leftMouseDown, label, to: canvas); send(.leftMouseUp, label, to: canvas)
            canvas.textEditor?.insertText(copy.annotationText, replacementRange: NSRange(location: NSNotFound, length: 0))
            canvas.commitTextEditor()
            canvas.toolbar.selectTool(.arrow)
            mktSettle(window, 0.1)
            try save(mktRender(canvas), "overlay-annotate", look)
            window.close()
        }
    }

    // MARK: Editor

    func dashboardDocument(dark: Bool) throws -> CaptureDocument {
        let size = NSSize(width: 1010, height: 668)
        let layout = MktDashboardLayout(page: NSRect(origin: .zero, size: size))
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: size.height - y) }
        let red = Theme.palette[0].color
        let peak = layout.bars[10].insetBy(dx: -6, dy: -8)
        let row = layout.feedbackRow(2)
        let blurs = (0..<4).map { index -> AnnotationItem in
            let owner = layout.ownerRect(index)
            return AnnotationItem(tool: .blur, color: .gray, size: .large, startPoint: p(owner.minX, owner.maxY), endPoint: p(owner.maxX, owner.minY))
        }
        let annotations = blurs + [
            AnnotationItem(tool: .rectangle, color: red, size: .medium, startPoint: p(peak.minX, peak.maxY), endPoint: p(peak.maxX, peak.minY)),
            AnnotationItem(tool: .step, color: red, size: .medium, startPoint: p(peak.minX - 2, peak.minY - 2), stepNumber: 1),
            AnnotationItem(tool: .arrow, color: red, size: .medium, startPoint: p(peak.minX - 150, peak.minY + 34), endPoint: p(peak.minX - 10, peak.minY + 58)),
            AnnotationItem(tool: .text, color: red, size: .medium, startPoint: p(peak.minX - 320, peak.minY + 16), text: copy.annotationText),
            AnnotationItem(tool: .highlighter, color: Theme.palette[1].color, size: .medium,
                           points: [p(row.minX + 2, row.minY + 10), p(row.minX + 18 + mktTextWidth(copy.feedback[2].0, mktFont(13, lang: lang)), row.minY + 10)]),
            AnnotationItem(tool: .step, color: red, size: .medium, startPoint: p(row.minX - 20, row.minY + 2), stepNumber: 2)
        ]
        var document = try CaptureDocument(image: mktDashboardImage(copy, dark: dark, size: size), logicalSize: size, annotations: annotations,
                                           title: copy.history[0], kind: .window, sourceApp: "Safari")
        document.title = copy.history[0]
        return document
    }

    func editor(_ look: Look) throws {
        var document = try dashboardDocument(dark: look == .dark)
        document.beautify = BeautifyStyle(background: "#E8EEFF", gradientEnd: "#9BBAFF", ratio: .wide, padding: 72, cornerRadius: 14, shadow: 0.45)
        let controller = ProjectEditorController(document: document)
        let window = controller.window!
        window.appearance = look.appearance
        window.setContentSize(NSSize(width: 1320, height: 820))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.zoomToFit()
        controller.selectInspector(.beautify)
        mktSettle(window)
        controller.zoomToFit()
        mktSettle(window, 0.2)
        try save(mktFramedWindow(window), "editor-beautify", look)
        document.beautify = nil
        controller.selectInspector(.annotate)
        controller.window?.close()

        let plain = ProjectEditorController(document: try dashboardDocument(dark: look == .dark))
        plain.window?.appearance = look.appearance
        plain.window?.setContentSize(NSSize(width: 1320, height: 820))
        plain.window?.contentView?.layoutSubtreeIfNeeded()
        plain.zoomToFit()
        plain.canvas.select(plain.canvas.document.annotations.first { $0.tool == .text }?.id)
        plain.selectInspector(.annotate)
        mktSettle(plain.window!)
        plain.zoomToFit()
        mktSettle(plain.window!, 0.2)
        try save(mktFramedWindow(plain.window!), "editor-annotate", look)
        plain.window?.close()
    }

    // MARK: Quick overlay

    func quick(_ look: Look, store: CaptureStore, ids: MktIDs, settings: AppSettings) throws {
        // Its own store, so these captures don't show twice in History.
        let quickStore = TestEnv.store("marketing-quick-\(lang)-\(look.rawValue)")
        let panel = QuickCapturePanel(store: quickStore, settings: settings)
        panel.now = { 1_000 }
        panel.window?.appearance = look.appearance
        for document in try [articleDocument(), MktShots.codeDocument(copy), dashboardDocument(dark: look == .dark)] {
            try quickStore.save(document)
            panel.present(document, copied: document.title == copy.history[0])
        }
        panel.setHoveredForTesting(true)
        mktSettle(panel.window!, 0.6)
        try save(mktRender(panel.window!.contentView!), "quick-overlay", look)
        panel.closeAll()
        let video = QuickCapturePanel(store: store, settings: settings)
        video.window?.appearance = look.appearance
        if let entry = store.entry(ids.recording) { video.presentRecording(entry) }
        mktSettle(video.window!, 0.6)
        try save(mktRender(video.window!.contentView!), "quick-overlay-video", look)
        video.hide()
    }

    func articleDocument() throws -> CaptureDocument {
        let size = NSSize(width: 640, height: 2600)
        var document = try CaptureDocument(image: mktArticle(copy, size: size), logicalSize: size, title: copy.history[5], kind: .scrolling, sourceApp: "Safari")
        document.frameCount = 9
        return document
    }

    static func codeDocument(_ copy: MktCopy) throws -> CaptureDocument {
        try CaptureDocument(image: mktCode(), logicalSize: NSSize(width: 900, height: 560), title: copy.history[2], kind: .window, sourceApp: "Xcode")
    }

    // MARK: Text recognition

    func ocr(_ look: Look, settings: AppSettings) throws {
        let poster = mktPoster(copy)
        let languages = lang == "en" ? ["en-US"] : (lang == "ja" ? ["ja-JP", "en-US"] : [lang, "en-US"])
        let result = try CaptureRecognition.recognize(poster, languages: languages)
        let controller = OCRWindowController(settings: settings)
        let window = controller.window!
        window.appearance = look.appearance
        window.setContentSize(NSSize(width: 1180, height: 780))
        controller.showForTesting(image: NSImage(cgImage: poster, size: NSSize(width: 840, height: 1120)), result: result, title: copy.history[4])
        controller.setKeepLineBreaksForTesting(true)
        let date = result.blocks.firstIndex { $0.text.contains("19") || $0.text.contains("7:00") } ?? 0
        controller.selectBlock(date, copy: false)
        mktSettle(window)
        print("marketing: OCR \(lang): \(result.blocks.count) blocks, \(result.codes.count) codes")
        try save(mktFramedWindow(window), "ocr", look)
        controller.close()
    }

    // MARK: Scrolling capture

    func scroll(_ look: Look) throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { print("NOTE: no screen; marketing scroll shot skipped"); return }
        let dark = look == .dark
        let width: CGFloat = 600, viewport: CGFloat = 640
        let pageSize = NSSize(width: width, height: 2400)
        let page1x = mktArticle(copy, size: pageSize, dark: dark).resized(scale: 0.5)
        let offsets: [CGFloat] = [0, 260, 530, 790]
        let frames = offsets.map { page1x.cropping(to: CGRect(x: 0, y: $0, width: width, height: viewport))! }
        let controller = ScrollCaptureController.shared
        let hud = controller.window!
        hud.appearance = look.appearance
        let region = NSRect(x: 120, y: 40, width: width, height: viewport)
        controller.start(screen: screen, region: region, first: frames[0])
        for frame in frames.dropFirst() { controller.appendForDiagnostics(frame) }
        controller.showAutomaticForDiagnostics()
        controller.beginFrameForDiagnostics()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        let shown = controller.maskForDiagnostics
        let hudImage = mktRender(hud.contentView!)
        let hudSize = hud.contentView!.bounds.size

        // The page in a browser on the desktop, the mask over its viewport, the HUD beside it.
        let size = MktDesk.size
        let browser = NSRect(x: 150, y: 70, width: width + 60, height: viewport + 52 + 60)
        let viewportRect = NSRect(x: browser.minX + 30, y: browser.minY + 52 + 30, width: width, height: viewport)
        let maskHost = NSView(frame: NSRect(origin: .zero, size: size))
        let mask = ScrollMaskView(frame: maskHost.bounds)
        mask.region = MktDesk.flip(viewportRect)
        mask.framePixels = shown.framePixels; mask.hint = shown.hint; mask.problem = shown.problem
        mask.headerHeight = shown.headerHeight; mask.footerHeight = shown.footerHeight
        maskHost.addSubview(mask)
        let maskWindow = NSWindow(contentRect: maskHost.frame, styleMask: .borderless, backing: .buffered, defer: false)
        maskWindow.isReleasedWhenClosed = false
        maskWindow.backgroundColor = .clear
        maskWindow.isOpaque = false
        maskWindow.contentView = maskHost
        mktSettle(maskWindow, 0.1)
        let maskImage = mktRender(maskHost)
        maskWindow.close()
        let pal = MktPalette(dark: dark)
        let page2x = mktArticle(copy, size: pageSize, dark: dark)
        let image = mktDraw(size) { rect in
            mktWallpaper(rect, dark: dark)
            mktShadow(40, y: 18, alpha: 0.32) { mktFill(browser, pal.page, radius: 12) }
            mktClip(browser, radius: 12) {
                mktFill(NSRect(x: browser.minX, y: browser.minY, width: browser.width, height: 52), pal.chrome)
                mktTrafficLights(at: NSPoint(x: browser.minX + 16, y: browser.minY + 20))
                let address = NSRect(x: browser.minX + 120, y: browser.minY + 11, width: browser.width - 240, height: 30)
                mktFill(address, pal.field, radius: 8)
                mktText("northwind.example.com/releases/2.4", NSPoint(x: address.minX + 14, y: address.minY + 7), .systemFont(ofSize: 13), pal.text)
                let crop = page2x.cropping(to: CGRect(x: 0, y: offsets.last! * 2, width: width * 2, height: viewport * 2 + 120))!
                mktImage(crop, NSRect(x: viewportRect.minX, y: viewportRect.minY, width: width, height: viewport + 60))
            }
            mktImage(maskImage, rect)
            let hudRect = NSRect(x: viewportRect.maxX + 70, y: 70, width: hudSize.width, height: hudSize.height)
            mktShadow(30, y: 12, alpha: 0.35) { mktFill(hudRect.insetBy(dx: 2, dy: 2), NSColor(white: 0.1, alpha: 1), radius: 14) }
            mktClip(hudRect, radius: 14) { mktImage(hudImage, hudRect) }
            mktMenuBar(rect.width, copy, dark: dark)
        }
        controller.cancelForDiagnostics()
        hud.orderOut(nil)
        try save(image, "scroll", look)
    }

    // MARK: Screen recording

    func recordingOptions() -> RecordingOptions {
        var options = RecordingOptions()
        options.microphoneID = "mic.builtin"
        options.countdown = 3
        options.showsClicks = true
        options.showsKeystrokes = true
        return options
    }

    func recordSetup(_ look: Look) throws {
        let size = MktDesk.size
        let desktop = mktDesktop(copy, dark: look == .dark)
        let frame = MktDesk.flip(MktDesk.browser)
        let detected = DetectedWindow(windowID: 4242, ownerName: "Safari", title: copy.tab, frame: frame)
        let view = RecordingSelectionView(frame: NSRect(origin: .zero, size: size), screenFrame: NSRect(origin: .zero, size: size), displayID: 0,
                                          backingScale: 2, windows: [detected], options: recordingOptions(), keystrokesAllowed: true)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.appearance = look.appearance
        window.contentView = view
        view.select(frame.insetBy(dx: 0, dy: 0), window: detected)
        view.layoutChrome()
        mktSettle(window, 0.1)
        let overlay = mktRender(view)
        window.close()
        view.setupBar.tearDown()
        try save(mktDraw(size) { rect in mktImage(desktop, rect); mktImage(overlay, rect) }, "record-setup", look)
    }

    func recordHUD(_ look: Look) throws {
        let size = MktDesk.size
        let area = MktDesk.browser.insetBy(dx: -2, dy: -2)
        let pill = RecordingControlPill(options: recordingOptions(), stopShortcut: "⌃⌥M")
        pill.update(phase: .recording, elapsed: 84, level: 0.62)
        let pillWindow = NSWindow(contentRect: NSRect(origin: .zero, size: pill.frame.size), styleMask: .borderless, backing: .buffered, defer: false)
        pillWindow.isReleasedWhenClosed = false
        pillWindow.backgroundColor = .clear
        pillWindow.isOpaque = false
        pillWindow.contentView = pill
        mktSettle(pillWindow, 0.1)
        let pillImage = mktRender(pill)
        let pillSize = pill.bounds.size
        // The pill's window holds a margin for its shadow; the controls are placed, not the margin.
        let pillControls = pill.controlsFrame
        pillWindow.close()

        let frameView = RecordingFrameView(frame: NSRect(origin: .zero, size: area.size))
        let frameWindow = NSWindow(contentRect: frameView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        frameWindow.isReleasedWhenClosed = false
        frameWindow.backgroundColor = .clear
        frameWindow.isOpaque = false
        frameWindow.contentView = frameView
        mktSettle(frameWindow, 0.05)
        let frameImage = mktRender(frameView)
        frameWindow.close()

        let keys = RecordingKeystrokeHUD(area: MktDesk.flip(area))
        keys.show("⌘ ⇧ E", isPlainCharacter: false)
        keys.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        mktSettle(keys.window, 0.1)
        let keysImage = mktRender(keys.window.contentView!)
        let keysSize = keys.window.contentView!.bounds.size
        let keysCard = keys.cardFrameForTesting
        keys.close()

        let layout = MktDashboardLayout(page: NSRect(x: MktDesk.browser.minX, y: MktDesk.browser.minY + 52, width: MktDesk.browser.width, height: MktDesk.browser.height - 52))
        let click = NSPoint(x: layout.kpi(1).midX + 30, y: layout.kpi(1).midY + 6)
        let desktop = mktDesktop(copy, dark: look == .dark, recording: "01:24") { _ in
            // A click ring where the pointer clicked (the app draws these in the recording).
            let ring = NSRect(x: click.x - 26, y: click.y - 26, width: 52, height: 52)
            NSColor(hex: 0xFFC300, alpha: 0.22).setFill(); NSBezierPath(ovalIn: ring).fill()
            NSColor(hex: 0xFFC300, alpha: 0.95).setStroke()
            let path = NSBezierPath(ovalIn: ring.insetBy(dx: 2, dy: 2)); path.lineWidth = 3; path.stroke()
            let cursor = NSCursor.arrow
            cursor.image.draw(in: NSRect(x: click.x - cursor.hotSpot.x * 1.4, y: click.y - cursor.hotSpot.y * 1.4,
                                         width: cursor.image.size.width * 1.4, height: cursor.image.size.height * 1.4),
                              from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let image = mktDraw(size) { rect in
            mktImage(desktop, rect)
            mktImage(frameImage, area)
            // Flipped: the controls' top 14 pt under the area, centered on it.
            let pillRect = NSRect(x: area.midX - pillControls.midX, y: area.maxY + 14 - (pillSize.height - pillControls.maxY),
                                  width: pillSize.width, height: pillSize.height)
            mktShadow(20, y: 8, alpha: 0.3) { mktImage(pillImage, pillRect) }
            // The card's bottom 40 pt above the area's, centered on it.
            let keysRect = NSRect(x: area.midX - keysCard.midX, y: area.maxY - 40 - (keysSize.height - keysCard.minY), width: keysSize.width, height: keysSize.height)
            mktImage(keysImage, keysRect)
        }
        try save(image, "record-hud", look)
    }

    func makeVideo() throws -> URL {
        let size = CGSize(width: 1280, height: 800)
        let folder = TestEnv.temporary.appendingPathComponent("marketing-video", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("demo-\(lang).mp4")
        try? FileManager.default.removeItem(at: url)
        let base = mktDesktop(copy, dark: false, size: NSSize(width: 1280, height: 800)).resized(scale: 0.5)
        return try mktWriteDemoVideo(to: url, base: base, size: size, seconds: 8, fps: 30)
    }

    // MARK: Video editor

    func videoEditor(_ look: Look, store: CaptureStore, id: UUID, settings: AppSettings) throws {
        guard let url = store.videoURL(for: id) else { check(false, "marketing: the demo recording is in history"); return }
        let editor = VideoEditorWindowController(entryID: id, videoURL: url, edit: VideoEdit(start: 0.8, end: 7.2), settings: settings)
        let window = editor.window!
        window.appearance = look.appearance
        window.setContentSize(NSSize(width: 1280, height: 820))
        mktSettle(window, 0.3) { editor.info != nil && editor.hasTimelineMediaForTesting && editor.hasPosterForTesting }
        editor.seek(to: 3.4)
        mktSettle(window, 0.6) { editor.hasPosterForTesting }
        try save(mktFramedWindow(window), "video-editor", look)
        editor.close()
    }

    // MARK: Main window

    struct MktIDs { var captures: [UUID]; var recording: UUID }

    func fillStore(_ store: CaptureStore, video: URL) throws -> MktIDs {
        // A fixed late-morning clock, so history doesn't read "12:07 AM" when the render runs at night.
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(10 * 3600 + 42 * 60)
        let notes = mktDraw(NSSize(width: 300, height: 440)) { rect in mktDrawNotes(rect.insetBy(dx: 10, dy: 10), copy, MktPalette(dark: false)) }
        let pricing = mktDraw(NSSize(width: 1000, height: 640)) { rect in
            let pal = MktPalette(dark: false)
            mktFill(rect, NSColor(hex: 0xF6F7F6))
            mktText(copy.lang == "en" ? "Simple pricing" : (copy.lang == "ja" ? "シンプルな料金" : (copy.lang == "zh-Hant" ? "簡單透明的價格" : "简单透明的价格")), NSPoint(x: 0, y: 60), mktFont(36, .bold, lang: lang), pal.text, width: rect.width, align: .center)
            for index in 0..<3 {
                let card = NSRect(x: 80 + CGFloat(index) * 290, y: 150, width: 260, height: 420)
                mktFill(card, .white, radius: 14); mktStroke(card, index == 1 ? pal.blue : pal.line, radius: 14, width: index == 1 ? 2 : 1)
                mktText(["$0", "$12", "$29"][index], NSPoint(x: card.minX + 24, y: card.minY + 40), .systemFont(ofSize: 40, weight: .bold), pal.text)
                for line in 0..<5 { mktFill(NSRect(x: card.minX + 24, y: card.minY + 130 + CGFloat(line) * 34, width: 180 - CGFloat(line % 3) * 30, height: 10), pal.line, radius: 5) }
                mktFill(NSRect(x: card.minX + 24, y: card.maxY - 70, width: card.width - 48, height: 44), index == 1 ? pal.blue : pal.sidebar, radius: 10)
            }
        }
        let specs: [(CGImage, NSSize, CaptureKind, String?, TimeInterval, Bool, String, Int?, Int?)] = [
            (mktDashboardImage(copy, dark: false), NSSize(width: 1010, height: 668), .window, "Safari", -120, true,
             ([copy.heading, copy.intro] + copy.kpis.map(\.0) + copy.feedback.map(\.0)).joined(separator: "\n"), nil, nil),
            (notes, NSSize(width: 300, height: 440), .window, copy.notesTitle, -900, false, ([copy.notesHeading] + copy.notes).joined(separator: "\n"), nil, nil),
            (mktCode(), NSSize(width: 900, height: 560), .area, "Xcode", -2400, true, "struct PaymentView: View", nil, nil),
            (mktTerminal(), NSSize(width: 860, height: 520), .area, "Terminal", -5400, false, "Build complete! (38.42s)", nil, nil),
            (mktPoster(copy), NSSize(width: 840, height: 1120), .area, "Preview", -86_400 - 1200, false,
             [copy.poster.title, copy.poster.date, copy.poster.place, copy.poster.register].joined(separator: "\n"), 1, nil),
            (mktArticle(copy, size: NSSize(width: 640, height: 2600)), NSSize(width: 640, height: 2600), .scrolling, "Safari", -86_400 - 5000, false,
             ([copy.articleTitle] + copy.article).joined(separator: "\n"), nil, 9),
            (mktAdmin(copy, step: 1, size: NSSize(width: 1280, height: 800)), NSSize(width: 1280, height: 800), .window, "Safari", -86_400 * 2, true,
             ([copy.admin.members] + copy.admin.people.map(\.0)).joined(separator: "\n"), nil, nil),
            (pricing, NSSize(width: 1000, height: 640), .fullscreen, "Safari", -86_400 * 3, false, "", nil, nil),
            (mktAdmin(copy, step: 4, size: NSSize(width: 1280, height: 800)), NSSize(width: 1280, height: 800), .area, "Safari", -86_400 * 4, true, "", nil, nil)
        ]
        var ids: [UUID] = []
        for (index, spec) in specs.enumerated() {
            let rectangle = AnnotationItem(tool: .rectangle, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 60, y: 60), endPoint: NSPoint(x: 260, y: 180))
            var document = try CaptureDocument(image: spec.0, logicalSize: spec.1, annotations: spec.5 ? [rectangle] : [], title: copy.history[index],
                                               kind: spec.2, sourceApp: spec.3)
            document.createdAt = now.addingTimeInterval(spec.4)
            document.frameCount = spec.8
            try store.save(document)
            if !spec.6.isEmpty || spec.7 != nil { _ = try store.updateRecognizedText(spec.6, qrCount: spec.7, for: document.id) }
            ids.append(document.id)
        }
        var recording: UUID?
        var recordingDates: [(UUID, Date)] = []
        for (title, offset) in [(copy.secondRecording, -86_400.0 - 3000), (copy.recordingTitle, -30.0)] {
            let copyURL = video.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
            try FileManager.default.copyItem(at: video, to: copyURL)
            let entry = try store.addRecording(RecordingResult(fileURL: copyURL, duration: 8, pixelSize: CGSize(width: 1280, height: 800), hasMicrophone: true,
                                                               hasSystemAudio: true, stopReason: .user), title: title, sourceApp: "Safari")
            recordingDates.append((entry.id, now.addingTimeInterval(offset)))
            recording = entry.id
        }
        let deadline = Date(timeIntervalSinceNow: 20)
        while Date() < deadline, !FileManager.default.fileExists(atPath: store.thumbnailURL(recording!).path) {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        // addRecording stamps the wall clock; move each recording onto the same sample clock (the store rereads metadata.json).
        for (id, date) in recordingDates {
            let url = store.folder(id).appendingPathComponent("metadata.json")
            guard var json = (try? Data(contentsOf: url)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { continue }
            json["createdAt"] = date.timeIntervalSinceReferenceDate
            json["updatedAt"] = date.timeIntervalSinceReferenceDate
            try JSONSerialization.data(withJSONObject: json).write(to: url, options: .atomic)
        }
        return MktIDs(captures: ids, recording: recording!)
    }

    func mainWindow(_ look: Look, store: CaptureStore, ids: MktIDs, settings: AppSettings) throws {
        let hotKeys = HotKeyManager(settings: settings)
        defer { hotKeys.unregisterAll() }
        let guides = TestEnv.temporary.appendingPathComponent("marketing-guides-\(lang)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: guides.path) { try guide().save(in: guides) }
        let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
        waitForHistory(main.index)
        let window = main.window!
        window.appearance = look.appearance
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1280, height: 800)), display: false)
        main.select(.home)
        mktSettle(window, 0.8)
        mktGrantedLook(window); try save(mktFramedWindow(window), "home", look)
        main.select(.library)
        let library = main.library
        library.setQuery("")
        library.setViewMode(.grid)
        library.setSelection([ids.captures[0]])
        mktSettle(window, 1.0)
        mktGrantedLook(window); try save(mktFramedWindow(window), "history", look)
        library.setQuery(lang == "en" ? "release" : (lang == "ja" ? "リリース" : "版本"))
        mktSettle(window, 1.0)
        mktGrantedLook(window); try save(mktFramedWindow(window), "history-search", look)
        library.setQuery("")
        main.select(.tutorials)
        mktSettle(window, 0.6)
        mktGrantedLook(window); try save(mktFramedWindow(window), "tutorials", look)
        // Pins: the dashboard pinned locked and translucent over other work, and a code snippet.
        let chart = PinManager.shared.pin(image: NSImage(cgImage: mktDashboardImage(copy, dark: false), size: NSSize(width: 404, height: 267)),
                                          screenRect: NSRect(x: 40, y: 40, width: 404, height: 267), documentID: ids.captures[0])
        chart.isLocked = true
        chart.opacity = 0.6
        PinManager.shared.pin(image: NSImage(cgImage: mktCode(), size: NSSize(width: 360, height: 224)), screenRect: NSRect(x: 480, y: 40, width: 360, height: 224))
        for pin in PinManager.shared.controllers { pin.window?.orderOut(nil) }
        main.select(.pins)
        mktSettle(window, 0.8)
        mktGrantedLook(window); try save(mktFramedWindow(window), "pins", look)
        PinManager.shared.closeAll()

        let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
        let settingsWindow = settingsUI.window!
        settingsWindow.appearance = look.appearance
        settingsWindow.setFrame(NSRect(origin: settingsWindow.frame.origin, size: NSSize(width: 1180, height: 780)), display: false)
        for (section, name) in [(SettingsSection.shortcuts, "settings-shortcuts"), (.recording, "settings-recording")] {
            settingsUI.select(section)
            mktSettle(settingsWindow, 0.5)
            mktGrantedLook(settingsWindow); try save(mktFramedWindow(settingsWindow), name, look)
        }
        settingsWindow.close()
        window.close()
    }

    // MARK: Pixel inspector

    /// The measure & pick-colors window over a sign-in design with a brand-blue button: rulers, guides,
    /// three named measurements and the pointer on the button.
    func inspector(_ look: Look) throws {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-marketing-inspector-" + UUID().uuidString)!)
        settings.colorFormat = 0
        for hex in ["#FA5151", "#FFC300", "#F1F3F2", "#646A67", "#171A19", "#E8EEFF", "#1446D1", "#1F5BFF"] { settings.rememberColor(hex) }
        let text: (title: String, welcome: String, code: String, names: [String]) = {
            switch lang {
            case "zh-Hans": return ("登录页设计", "欢迎回来", "验证码", ["按钮宽度", "按钮高度", "输入框与按钮间距"])
            case "zh-Hant": return ("登入頁設計", "歡迎回來", "驗證碼", ["按鈕寬度", "按鈕高度", "輸入框與按鈕間距"])
            case "ja": return ("ログイン画面のデザイン", "おかえりなさい", "確認コード", ["ボタンの幅", "ボタンの高さ", "入力欄とボタンの間隔"])
            default: return ("Sign-in design", "Welcome back", "Code", ["Button width", "Button height", "Field to button"])
            }
        }()
        let size = NSSize(width: 420, height: 320)
        // Bottom-left coordinates, matching the canvas: the button spans y 30–76, the field y 92–180.
        let design = mktDraw(size, scale: 1) { rect in
            mktFill(rect, .white)
            mktText(text.welcome, NSPoint(x: 80, y: 78), mktFont(34, .bold, lang: lang), NSColor(hex: 0x171A19))
            mktFill(NSRect(x: 80, y: 140, width: 320, height: 88), NSColor(hex: 0xF1F3F2), radius: 10)
            mktText(text.code, NSPoint(x: 108, y: 170), mktFont(22, lang: lang), NSColor(hex: 0x646A67))
            mktFill(NSRect(x: 80, y: 244, width: 320, height: 46), NSColor(hex: 0x1F5BFF), radius: 10)
        }
        let window = PixelInspectorWindow(image: design, title: text.title, settings: settings, store: TestEnv.store("marketing-inspector-\(lang)"))
        let canvas = window.canvas
        canvas.addGuide(InspectorGuide(axis: .vertical, position: 80))
        canvas.addGuide(InspectorGuide(axis: .horizontal, position: 92))
        canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 80, y: 20), end: NSPoint(x: 400, y: 20), scale: 1), name: text.names[0])
        canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 410, y: 30), end: NSPoint(x: 410, y: 76), scale: 1), name: text.names[1])
        canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 300, y: 76), end: NSPoint(x: 300, y: 92), scale: 1), name: text.names[2])
        window.showWindow(nil)
        guard let inspectorWindow = window.window else { return }
        inspectorWindow.appearance = look.appearance
        inspectorWindow.setFrame(NSRect(origin: inspectorWindow.frame.origin, size: NSSize(width: 1280, height: 800)), display: false)
        window.setMagnificationForTesting(2)
        inspectorWindow.contentView?.layoutSubtreeIfNeeded()
        let hover = canvas.convert(NSPoint(x: 124.5, y: 52.5), to: nil)
        canvas.mouseMoved(with: mouseEvent(.mouseMoved, hover.x, hover.y, window: inspectorWindow))
        mktSettle(inspectorWindow, 0.5)
        try save(mktFramedWindow(inspectorWindow), "inspector", look)
        window.close()
    }

    // MARK: Tutorials

    func guide() -> TutorialDocument {
        var guide = TutorialDocument()
        guide.title = copy.guideTitle
        let size = NSSize(width: 1280, height: 800)
        let start = Date(timeIntervalSince1970: 1_792_000_000)
        guide.steps = copy.guideSteps.enumerated().map { index, title in
            let click = mktAdminClick(index)
            let png = NSBitmapImageRep(cgImage: mktAdmin(copy, step: index, size: size)).representation(using: .png, properties: [:])!
            return TutorialStep(sequence: index, createdAt: start.addingTimeInterval(Double(index) * 6.5), title: title,
                                note: index == 5 ? copy.guideNote : "", imagePNG: png, logicalSize: size,
                                clickPoint: NSPoint(x: click.x, y: size.height - click.y), isRightClick: false,
                                redactions: index == 5 ? [CGRect(x: 532, y: size.height - 150 - 108 - 40, width: 456, height: 40)] : [],
                                appName: "Safari", windowTitle: "admin.example.com", screenPoint: click)
        }
        return guide
    }

    func tutorial(_ look: Look) throws {
        let editor = TutorialEditorWindow(guide: guide())
        editor.saveDirectory = TestEnv.temporary.appendingPathComponent("marketing-guides-save", isDirectory: true)
        let window = editor.window!
        window.appearance = look.appearance
        window.setContentSize(NSSize(width: 1280, height: 800))
        editor.select(5)
        mktSettle(window, 0.8)
        try save(mktFramedWindow(window), "tutorial-editor", look)
        window.close()
    }
}

extension CGImage {
    func resized(scale: CGFloat) -> CGImage {
        let width = Int(CGFloat(self.width) * scale), height = Int(CGFloat(self.height) * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}

// MARK: - Demo recording

/// An MP4 of the pointer moving over the dashboard and clicking, with a speech-like microphone track and quiet system sound.
func mktWriteDemoVideo(to url: URL, base: CGImage, size: CGSize, seconds: Double, fps: Int) throws -> URL {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
    writer.add(video)
    var audio: [(AVAssetWriterInput, RecordingAudioRole)] = []
    for role in [RecordingAudioRole.microphone, .systemAudio] {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
        input.metadata = role.trackMetadata
        writer.add(input)
        audio.append((input, role))
    }
    check(writer.startWriting(), "the marketing demo video writer starts")
    writer.startSession(atSourceTime: .zero)
    let frames = Int(seconds * Double(fps)), perFrame = 48_000 / fps
    // Pointer path through the KPI cards, the chart peak and the feedback list (in 1280 × 800 pixels, top-left).
    let path: [(Double, CGPoint)] = [(0, CGPoint(x: 900, y: 600)), (1.5, CGPoint(x: 420, y: 260)), (3, CGPoint(x: 640, y: 470)), (4.6, CGPoint(x: 905, y: 520)),
                                     (6.2, CGPoint(x: 1000, y: 610)), (8, CGPoint(x: 760, y: 360))]
    let clicks: [Double] = [1.6, 4.7, 6.3]
    func pointer(at time: Double) -> CGPoint {
        for (a, b) in zip(path, path.dropFirst()) where time <= b.0 {
            let t = (time - a.0) / (b.0 - a.0), e = t * t * (3 - 2 * t)
            return CGPoint(x: a.1.x + (b.1.x - a.1.x) * e, y: a.1.y + (b.1.y - a.1.y) * e)
        }
        return path.last!.1
    }
    let arrow = NSCursor.arrow.image.cgImageValue
    func wait(_ input: AVAssetWriterInput) { let deadline = Date(timeIntervalSinceNow: 5); while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) } }
    var seed: UInt64 = 0x2545F4914F6CDD1D
    func noise() -> Double { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Double(seed % 2000) / 1000 - 1 }
    for frame in 0..<frames {
        let time = Double(frame) / Double(fps)
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(base, in: CGRect(origin: .zero, size: size))
        let point = pointer(at: time)
        let flipped = CGPoint(x: point.x, y: size.height - point.y)
        for click in clicks where time >= click && time < click + 0.5 {
            let progress = (time - click) / 0.5, radius = 14 + 26 * progress
            context.setStrokeColor(CGColor(srgbRed: 1, green: 0.76, blue: 0, alpha: 1 - progress))
            context.setLineWidth(4)
            context.strokeEllipse(in: CGRect(x: flipped.x - radius, y: flipped.y - radius, width: radius * 2, height: radius * 2))
        }
        if let arrow { context.draw(arrow, in: CGRect(x: flipped.x - 4, y: flipped.y - 26, width: 20, height: 26)) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        wait(video)
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        for (input, role) in audio {
            var values = [Int16](repeating: 0, count: perFrame)
            for i in 0..<perFrame {
                let t = Double(frame * perFrame + i) / 48_000
                let sample: Double
                if role == .microphone {
                    // Syllables in phrases, with pauses between them.
                    let phrase = max(0, sin(.pi * t / 1.9)) > 0.08 ? 1.0 : 0.0
                    let syllable = pow(max(0, sin(2 * .pi * 3.1 * t + sin(t * 1.7))), 2)
                    sample = noise() * 0.5 * syllable * phrase + sin(2 * .pi * 180 * t) * 0.25 * syllable * phrase
                } else {
                    let beat = exp(-8 * (t.truncatingRemainder(dividingBy: 0.5)))
                    sample = (sin(2 * .pi * 220 * t) + sin(2 * .pi * 277 * t) + sin(2 * .pi * 330 * t)) * 0.08 + noise() * 0.12 * beat
                }
                values[i] = Int16(max(-1, min(1, sample)) * 20_000)
            }
            wait(input)
            input.append(mktPCM(values, start: frame * perFrame))
        }
    }
    video.markAsFinished()
    audio.forEach { $0.0.markAsFinished() }
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the marketing demo video is written")
    return url
}

private func mktPCM(_ values: [Int16], start: Int) -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                  mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                  mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    var block: CMBlockBuffer?
    let length = values.count * 2
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block)
    values.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: length) }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: values.count,
                                                         presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample)
    return sample!
}

/// The marketing pictures show the app set up: the mini's test binary has no Screen Recording or Accessibility
/// permission, so the permission banner and the sidebar summary are shown as they look once both are granted.
func mktGrantedLook(_ window: NSWindow) {
    guard let content = window.contentView else { return }
    for banner in content.allSubviews where banner is MainUI.Banner { banner.isHidden = true }
    for summary in content.allSubviews.compactMap({ $0 as? MainUI.PermissionSummary }) { summary.update(screenRecording: true, eventControl: true) }
    content.layoutSubtreeIfNeeded()
}
