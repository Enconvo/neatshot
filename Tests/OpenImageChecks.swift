import Cocoa
import UniformTypeIdentifiers

/// Open Image: pictures from Finder become imported captures at their point size, upright, in their colors.
func runOpenImageChecks() throws {
    let folder = TestEnv.temporary.appendingPathComponent("open-image", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try runOpenImageReadingChecks(folder)
    try runOpenImageFlowChecks(folder)
    try runOpenImageDropChecks(folder)
    try runOpenImageClipboardChecks(folder)
}

// MARK: - Fixtures

/// A picture whose four quadrants are red, green, blue and white (top left, top right, bottom left, bottom right).
private func quadrants(width: Int, height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let halfW = width / 2, halfH = height / 2
    for (rect, color) in [(CGRect(x: 0, y: halfH, width: halfW, height: height - halfH), [1.0, 0, 0]),
                          (CGRect(x: halfW, y: halfH, width: width - halfW, height: height - halfH), [0, 1.0, 0]),
                          (CGRect(x: 0, y: 0, width: halfW, height: halfH), [0, 0, 1.0]),
                          (CGRect(x: halfW, y: 0, width: width - halfW, height: halfH), [1.0, 1, 1])] {
        context.setFillColor(CGColor(colorSpace: space, components: color.map { CGFloat($0) } + [1])!)
        context.fill(rect)
    }
    return context.makeImage()!
}

/// Writes `images` (more than one makes an animation) as `type` with `properties`.
@discardableResult
private func write(_ images: [CGImage], to url: URL, type: UTType, properties: [CFString: Any] = [:]) -> URL {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, images.count, nil)!
    for image in images { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
    if !CGImageDestinationFinalize(destination) { check(false, "the \(url.lastPathComponent) fixture is written") }
    return url
}

/// The sRGB color at a pixel, from the top left, each channel 0…255.
private func color(_ image: CGImage, x: Int, y: Int) -> [Int] {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    let data = context.data!.assumingMemoryBound(to: UInt8.self)
    return [Int(data[0]), Int(data[1]), Int(data[2])]
}

private func near(_ a: [Int], _ b: [Int], _ tolerance: Int = 6) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }
private let red = [255, 0, 0], green = [0, 255, 0], blue = [0, 0, 255], white = [255, 255, 255]

/// The quadrants of `image`, sampled at their middles: top left, top right, bottom left, bottom right.
private func corners(_ image: CGImage) -> [[Int]] {
    let w = image.width, h = image.height
    return [color(image, x: w / 4, y: h / 4), color(image, x: w * 3 / 4, y: h / 4), color(image, x: w / 4, y: h * 3 / 4), color(image, x: w * 3 / 4, y: h * 3 / 4)]
}

/// Runs the main run loop until `condition` holds (opening works in the background and saves asynchronously).
private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () -> Bool) {
    let end = Date(timeIntervalSinceNow: timeout)
    while !condition(), Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
}

/// Opens `urls` into `store` without editor windows and waits for them.
private func open(_ urls: [URL], into store: CaptureStore) -> [CaptureDocument]? {
    var opened: [CaptureDocument]?
    OpenImage.open(urls, store: store, opensEditor: false) { opened = $0 }
    waitUntil { opened != nil }
    return opened
}

// MARK: - Reading

private func runOpenImageReadingChecks(_ folder: URL) throws {
    // A Retina screenshot: 144 dpi opens at half its pixels, in points.
    let retina = write([quadrants(width: 400, height: 300)], to: folder.appendingPathComponent("Retina shot.png"), type: .png,
                       properties: [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144])
    let document = try OpenImage.document(contentsOf: retina, title: "Retina shot")
    check(document.kind == .imported && document.title == "Retina shot" && document.annotations.isEmpty,
          "an opened picture is an imported capture named after its file")
    check(document.basePixelSize == NSSize(width: 400, height: 300) && document.logicalSize == NSSize(width: 200, height: 150) && document.scale == 2,
          "a 144 dpi picture opens at @2x: \(document.logicalSize)")
    check(document.baseCGImage.map { corners($0).elementsEqual([red, green, blue, white], by: { near($0, $1) }) } == true,
          "the opened picture's pixels are the file's")

    let plain = write([quadrants(width: 320, height: 200)], to: folder.appendingPathComponent("plain.jpg"), type: .jpeg,
                      properties: [kCGImageDestinationLossyCompressionQuality: 1.0])
    let photo = try OpenImage.document(contentsOf: plain, title: "plain")
    check(photo.logicalSize == NSSize(width: 320, height: 200) && photo.scale == 1, "a picture without a resolution opens a point per pixel")

    // A photo taken with the camera turned: orientation 6 turns it a quarter clockwise to show it upright.
    let turned = write([quadrants(width: 320, height: 200)], to: folder.appendingPathComponent("turned.jpg"), type: .jpeg,
                       properties: [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1.0])
    let upright = try OpenImage.document(contentsOf: turned, title: "turned")
    check(upright.basePixelSize == NSSize(width: 200, height: 320)
          && upright.baseCGImage.map { corners($0).elementsEqual([blue, red, white, green], by: { near($0, $1, 12) }) } == true,
          "a photo's orientation is applied, so it opens upright")

    // Display P3 stays Display P3: a screenshot from a P3 display keeps its colors.
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let wide = write([quadrants(width: 200, height: 200, space: p3)], to: folder.appendingPathComponent("p3.png"), type: .png)
    let wideDocument = try OpenImage.document(contentsOf: wide, title: "p3")
    check(wideDocument.baseCGImage?.colorSpace?.name == CGColorSpace.displayP3, "a Display P3 picture keeps its color space")

    let frames = [quadrants(width: 120, height: 80), testImage(width: 120, height: 80)]
    let animation = write(frames, to: folder.appendingPathComponent("moving.gif"), type: .gif)
    let still = try OpenImage.document(contentsOf: animation, title: "moving")
    check(still.basePixelSize == NSSize(width: 120, height: 80) && still.baseCGImage.map { near(corners($0)[0], red, 40) } == true,
          "an animated GIF opens at its first frame")

    let pdfURL = folder.appendingPathComponent("page.pdf")
    var box = CGRect(x: 0, y: 0, width: 300, height: 200)
    let pdf = CGContext(pdfURL as CFURL, mediaBox: &box, nil)!
    pdf.beginPDFPage(nil); pdf.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); pdf.fill(box); pdf.endPDFPage()
    pdf.closePDF()
    let page = try OpenImage.document(contentsOf: pdfURL, title: "page")
    check(page.logicalSize == NSSize(width: 300, height: 200) && page.basePixelSize == NSSize(width: 600, height: 400),
          "a PDF opens at its first page, drawn at twice its size")

    let text = folder.appendingPathComponent("notes.png")
    try Data("not a picture".utf8).write(to: text)
    do { _ = try OpenImage.document(contentsOf: text, title: "notes"); check(false, "a file that isn't a picture must not open") }
    catch { check((error as? OpenImageError).map { if case .unreadable("notes.png") = $0 { return true }; return false } == true
                  && error.localizedDescription.contains("notes.png"), "a file that isn't a picture is explained by name") }
    check(OpenImage.isImage(retina) && OpenImage.isImage(plain) && OpenImage.isImage(animation) && OpenImage.isImage(pdfURL)
          && !OpenImage.isImage(folder.appendingPathComponent("capture.enshot")) && !OpenImage.isImage(URL(string: "neatshot://capture")!),
          "pictures and PDFs are opened as pictures; projects and links aren't")
    check(OpenImage.isProject(folder.appendingPathComponent("capture.enshot"))
          && OpenImage.isProject(folder.appendingPathComponent("capture.neatshot"))
          && !OpenImage.isProject(retina), "a project file is told apart (.enshot and .neatshot)")
}

// MARK: - Opening

private func runOpenImageFlowChecks(_ folder: URL) throws {
    let store = TestEnv.store("open-image")
    let first = write([quadrants(width: 400, height: 300)], to: folder.appendingPathComponent("First.png"), type: .png,
                      properties: [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144])
    let second = write([quadrants(width: 160, height: 90)], to: folder.appendingPathComponent("Second.heic"), type: .heic)
    let link = URL(string: "neatshot://capture?mode=area")!, project = folder.appendingPathComponent("Old.enshot")
    let rest = OpenImage.openImages(in: [link, first, project, second], store: store)
    check(rest == [link, project], "links and projects are left to the app's other handlers, in order")
    waitUntil { ((try? store.entries()) ?? []).count == 2 }
    let entries = (try? store.entries()) ?? []
    check(entries.count == 2 && Set(entries.map(\.title)) == ["First", "Second"], "each picture opened is added to History, named after its file")
    for entry in entries {
        let loaded = try store.load(entry.id)
        check(loaded.kind == .imported, "\(entry.title) is an imported capture in History")
        ProjectEditorController.showOpenEditor(entry.id)?.window?.close()
    }
    check(entries.allSatisfy { ProjectEditorController.showOpenEditor($0.id) == nil }, "the editors opened for them close")

    // Many at once: the first twelve, and a note about the rest.
    let many = (0..<14).map { write([quadrants(width: 40, height: 40)], to: folder.appendingPathComponent("Many \($0).png"), type: .png) }
    var opened = open(many, into: TestEnv.store("open-image-many"))
    check(opened?.count == OpenImage.maxImages && opened?.map(\.title) == (0..<OpenImage.maxImages).map { "Many \($0)" },
          "at most \(OpenImage.maxImages) pictures open at once, in the order given")

    // A file that can't be read is explained; the others still open.
    let broken = folder.appendingPathComponent("Broken.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: broken)
    NoticeCenter.shared.dismissAll()
    NoticeCenter.shared.forgetNoticesForTesting()
    opened = open([broken, first], into: TestEnv.store("open-image-broken"))
    // Any notice since, not the last: on a busy machine First's "Opening picture…" can come after the explanation.
    check(opened?.map(\.title) == ["First"] && NoticeCenter.shared.shownNoticesForTesting.contains { $0.message.contains("Broken.png") },
          "a broken file is explained by name, and the next picture still opens")
    NoticeCenter.shared.dismissAll()

    let item = OpenImage.menuItem(keyEquivalent: "o")
    check(item.title == "Open Image…" && item.keyEquivalent == "o" && item.target != nil && item.action != nil, "the app menu's Open Image… has ⌘O")

    // An action of its own, for a shortcut in Settings and the menu bar's Tools. Appended: hot key IDs are positions.
    let cases = AppAction.allCases
    check(cases.firstIndex(of: .openImage).map { $0 > cases.firstIndex(of: .editLastCapture)! } == true, "Open Image comes after the earlier actions")
    check(AppAction.openImage.title == "Open Image…" && AppAction.openImage.symbolName == "photo" && AppAction.openImage.defaultShortcut == nil,
          "Open Image has no shortcut until the user sets one")
    check(!AppAction.openImage.needsScreenRecording && !AppAction.openImage.showsOnHome, "Open Image needs no permission and isn't a Home capture")
}

// MARK: - The clipboard

/// `image` encoded as `type`, as an app copying it puts it on the clipboard.
private func encoded(_ image: CGImage, as type: UTType, dpi: Int? = nil) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary })
    if !CGImageDestinationFinalize(destination) { check(false, "the copied \(type.identifier) fixture is encoded") }
    return data as Data
}

private func runOpenImageClipboardChecks(_ folder: URL) throws {
    let board = NSPasteboard(name: NSPasteboard.Name("ENShot.OpenImage.clipboard.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let store = TestEnv.store("open-image-clipboard")
    func openClipboard(opensEditor: Bool = false) -> [CaptureDocument]? {
        var opened: [CaptureDocument]?
        OpenImage.openClipboard(board, store: store, opensEditor: opensEditor) { opened = $0 }
        waitUntil { opened != nil }
        return opened
    }
    func count() -> Int { ((try? store.entries()) ?? []).count }

    // A picture copied in a browser or a chat: PNG, with TIFF beside it. A 144 dpi screenshot opens at @2x, in the editor.
    let picture = quadrants(width: 400, height: 300)
    board.clearContents()
    board.setData(encoded(picture, as: .png, dpi: 144), forType: .png)
    board.setData(encoded(picture, as: .tiff), forType: .tiff)
    let copied = openClipboard(opensEditor: true)
    let document = copied?.first
    check(copied?.count == 1 && document?.kind == .imported && document?.title == L("Clipboard Image") && document.map { store.entry($0.id) != nil } == true,
          "a copied picture opens as an imported capture in History, named Clipboard Image")
    check(document?.basePixelSize == NSSize(width: 400, height: 300) && document?.logicalSize == NSSize(width: 200, height: 150)
          && document?.baseCGImage.map { corners($0).elementsEqual([red, green, blue, white], by: { near($0, $1) }) } == true,
          "at its point size, with its pixels (\(document?.logicalSize ?? .zero))")
    check(document.flatMap { ProjectEditorController.showOpenEditor($0.id) } != nil, "and in the editor")
    if let document { ProjectEditorController.showOpenEditor(document.id)?.window?.close() }

    // A PDF, as Preview copies a selection: its first page, drawn at twice its size.
    let pdfData = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 200)
    let pdf = CGContext(consumer: CGDataConsumer(data: pdfData as CFMutableData)!, mediaBox: &box, nil)!
    pdf.beginPDFPage(nil); pdf.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); pdf.fill(box); pdf.endPDFPage()
    pdf.closePDF()
    board.clearContents()
    board.setData(pdfData as Data, forType: .pdf)
    let page = openClipboard()?.first
    check(page?.logicalSize == NSSize(width: 300, height: 200) && page?.basePixelSize == NSSize(width: 600, height: 400),
          "a copied PDF opens at its first page")

    // Files copied in Finder: the pictures among them, named after their files; the icon Finder copies with them isn't.
    let file = write([quadrants(width: 160, height: 100)], to: folder.appendingPathComponent("Copied File.png"), type: .png)
    let notes = folder.appendingPathComponent("copied notes.txt")
    try Data("text".utf8).write(to: notes)
    let icon = encoded(testImage(width: 32, height: 32), as: .tiff)
    board.clearContents()
    board.writeObjects([file, notes] as [NSURL])
    board.setData(icon, forType: .tiff)
    let files = openClipboard()
    check(files?.map(\.title) == ["Copied File"] && files?.first?.basePixelSize == NSSize(width: 160, height: 100),
          "copied picture files open as Open Image… opens them, named after them, and other files are left out")

    // Nothing to open: a toast, and no capture.
    let before = count()
    Toast.lastMessageForTesting = nil
    board.clearContents()
    board.writeObjects([notes] as [NSURL])
    board.setData(icon, forType: .tiff)
    check(openClipboard()?.isEmpty == true && Toast.lastMessageForTesting == L("No image on the clipboard") && count() == before,
          "a copied file that isn't a picture opens nothing, not even its icon, and says so")
    Toast.lastMessageForTesting = nil
    board.clearContents()
    board.setString("Just words", forType: .string)
    check(openClipboard()?.isEmpty == true && Toast.lastMessageForTesting == L("No image on the clipboard") && count() == before,
          "with no picture on the clipboard, a toast says so and nothing is made")
    Toast.lastMessageForTesting = nil
    board.clearContents()
    check(openClipboard()?.isEmpty == true && Toast.lastMessageForTesting == L("No image on the clipboard") && count() == before,
          "and so with nothing on it at all")
    Toast.hide()

    // A picture that can't be read is explained.
    NoticeCenter.shared.dismissAll()
    board.clearContents()
    board.setData(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), forType: .png)
    check(openClipboard()?.isEmpty == true && count() == before
          && NoticeCenter.shared.lastNoticeForTesting?.message == OpenImageError.clipboardUnreadable.localizedDescription,
          "a copied picture that can't be read is explained, and nothing is made")
    NoticeCenter.shared.dismissAll()

    // An action of its own, for a shortcut, the menu bar's Tools and the app menu beside Open Image….
    let action = AppAction.openClipboard
    check(AppAction.allCases.last == action && action.title == L("Annotate Clipboard Image") && !action.subtitle.isEmpty && action.defaultShortcut == nil
          && !action.needsScreenRecording && !action.showsOnHome && NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil) != nil,
          "Annotate Clipboard Image comes after the other actions, with no shortcut until the user sets one, and needs no permission")
    let item = OpenImage.clipboardMenuItem()
    check(item.title == action.title && item.target != nil && item.action != nil && item.keyEquivalent.isEmpty, "the app menu has Annotate Clipboard Image")
}

// MARK: - Dropping on the menu bar icon

/// A drag whose pasteboard holds `urls`, for the drop target.
private final class FileDrag: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    init(_ urls: [URL]) {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("ENShot.OpenImage.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

private func runOpenImageDropChecks(_ folder: URL) throws {
    let picture = write([quadrants(width: 200, height: 120)], to: folder.appendingPathComponent("Dropped.png"), type: .png)
    let notes = folder.appendingPathComponent("notes.txt")
    try Data("text".utf8).write(to: notes)
    let project = folder.appendingPathComponent("Kept.enshot")
    try CaptureDocument(image: quadrants(width: 80, height: 60), logicalSize: NSSize(width: 40, height: 30), title: "Kept").write(to: project)
    check(OpenImage.droppableFiles(on: FileDrag([picture, notes, project]).draggingPasteboard) == [picture, project],
          "the menu bar icon takes pictures and projects, not other files")

    // The icon's window hands the drag to the drop target.
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    defer { NSStatusBar.system.removeStatusItem(item) }
    item.button?.image = NSImage.symbol("photo", size: 13)
    OpenImage.acceptDrops(on: item.button)
    waitUntil(2) { item.button?.window?.delegate != nil }
    let window = item.button?.window
    check(window?.delegate is StatusItemDropTarget, "the menu bar icon's window hands file drops to the drop target")
    guard let target = window?.delegate as? StatusItemDropTarget else { return }
    check(target.draggingEntered(FileDrag([notes])) == [] && item.button?.isHighlighted == false, "a text file dragged over the icon isn't taken")
    check(target.draggingEntered(FileDrag([picture])) == .copy && item.button?.isHighlighted == true, "a picture dragged over the icon highlights it")
    target.draggingExited(nil)
    check(item.button?.isHighlighted == false, "the highlight goes when the drag leaves")

    // Without NeatShot's app delegate (as here), a project dropped is imported and the picture opened.
    let store = TestEnv.store("open-image-drop")
    var done = false
    OpenImage.open([picture], store: store, opensEditor: false) { _ in done = true }
    waitUntil { done }
    OpenImage.openDropped([project], store: store)
    waitUntil { ((try? store.entries()) ?? []).count == 2 }
    let titles = Set(((try? store.entries()) ?? []).map(\.title))
    check(titles == ["Dropped", "Kept"], "a dropped picture and a dropped project both reach History (\(titles))")
    for entry in (try? store.entries()) ?? [] { ProjectEditorController.showOpenEditor(entry.id)?.window?.close() }
}
