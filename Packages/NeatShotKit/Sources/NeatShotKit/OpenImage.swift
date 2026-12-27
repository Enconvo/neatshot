import Cocoa
import UniformTypeIdentifiers

/// Pictures from outside NeatShot opened as captures to annotate: the Open Image… action and panel, a drop on the
/// menu bar icon, and Open With or a drop on the Dock icon (`AppDelegate.application(_:open:)`). Each picture becomes
/// an imported capture in History, named after its file, and opens in the editor. It is read by `PastedImage`, as a
/// pinned clipboard image is: checked before its pixels are decoded, turned upright, and sized in points by its
/// resolution (a 144 dpi screenshot opens at @2x). A picture dropped on an open editor is a layer instead (`ImageLayer`).
/// Annotate Clipboard Image opens the copied picture the same way (`openClipboard`).
enum OpenImage {
    /// Pictures, and a PDF's first page.
    static let imageTypes: [UTType] = [.image, .pdf]
    static let projectType = UTType(exportedAs: "com.lionheart.enshort.project")
    /// The most pictures opened at once: each opens an editor window of its own.
    static let maxImages = 12

    private static func contentType(of url: URL) -> UTType? {
        guard url.isFileURL else { return nil }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
    }

    /// A picture file this opens, by its type (its contents are checked when it's read).
    static func isImage(_ url: URL) -> Bool {
        guard let type = contentType(of: url) else { return false }
        return imageTypes.contains { type.conforms(to: $0) }
    }

    static func isProject(_ url: URL) -> Bool {
        contentType(of: url)?.conforms(to: projectType) == true
            || ["enshot", "neatshot"].contains(url.pathExtension.lowercased())
    }

    /// Opens the pictures among `urls` and returns the other links and files, in order, for the caller to handle.
    @discardableResult
    static func openImages(in urls: [URL], store: CaptureStore = .shared) -> [URL] {
        let images = urls.filter(isImage)
        if !images.isEmpty { open(images, store: store) }
        return urls.filter { !isImage($0) }
    }

    /// Opens each picture in `urls` as a new imported capture, one after another, up to `maxImages`. `completion` gets
    /// the captures added to History, once all are done; a picture that can't be read is explained instead.
    static func open(_ urls: [URL], store: CaptureStore = .shared, opensEditor: Bool = true, completion: (([CaptureDocument]) -> Void)? = nil) {
        let shown = Array(urls.prefix(maxImages))
        if urls.count > shown.count {
            Toast.show(L("Opened %d of %d pictures", shown.count, urls.count), detail: L("Open the others a few at a time."), symbol: "photo.on.rectangle")
        }
        var opened: [CaptureDocument] = []
        func next(_ index: Int) {
            guard index < shown.count else { completion?(opened); return }
            let url = shown[index]
            // Read here: L() isn't for the background thread the picture is read on.
            let name = url.deletingPathExtension().lastPathComponent, title = name.isEmpty ? L("Image") : name
            CaptureWork.run(pixels: 0, title: L("Opening picture…"), background: true, { Result { try document(contentsOf: url, title: title) } }) { result in
                keep(result, store: store, opensEditor: opensEditor) { document in
                    if let document { opened.append(document) }
                    next(index + 1)
                }
            }
        }
        next(0)
    }

    /// A picture read for opening, added to History and, with `opensEditor`, opened in the editor; a failure is
    /// explained. `then` gets the capture, or nil.
    private static func keep(_ result: Result<CaptureDocument, Error>, store: CaptureStore, opensEditor: Bool,
                             then: @escaping (CaptureDocument?) -> Void) {
        switch result {
        case .success(let document):
            store.save(document) { error in
                if let error {
                    CaptureUI.show(error)
                    return then(nil)
                }
                if opensEditor { ProjectEditorController.open(document) }
                then(document)
            }
        case .failure(let error):
            CaptureUI.show(error)
            then(nil)
        }
    }

    // MARK: The clipboard

    /// Annotate Clipboard Image: what is copied opens as new imported captures in History, in the editor. Picture files
    /// copied in Finder open as Open Image… opens them, named after them; their icons never do. Otherwise the copied
    /// picture (PNG, TIFF, a PDF's first page and the other types `PastedImage` reads, in the order the app that copied
    /// prefers) is one capture, Clipboard Image. With no picture, a toast says so and nothing is made. `opensEditor`
    /// and `completion` as for `open(_:store:opensEditor:completion:)`.
    static func openClipboard(_ pasteboard: NSPasteboard = .general, store: CaptureStore = .shared, opensEditor: Bool = true,
                              completion: (([CaptureDocument]) -> Void)? = nil) {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty {
            let pictures = files.filter(isImage)
            guard !pictures.isEmpty else { return nothingOnClipboard(completion) }
            return open(pictures, store: store, opensEditor: opensEditor, completion: completion)
        }
        // Read here, decoded on the background thread a file is read on.
        let offered = (pasteboard.types ?? []).filter { NSImage.imageTypes.contains($0.rawValue) }.compactMap { type in
            pasteboard.data(forType: type).map { (data: $0, isPDF: UTType(type.rawValue)?.conforms(to: .pdf) == true) }
        }
        guard !offered.isEmpty else { return nothingOnClipboard(completion) }
        let title = L("Clipboard Image")
        CaptureWork.run(pixels: 0, title: L("Opening picture…"), background: true, {
            Result {
                guard let image = offered.lazy.compactMap({ $0.isPDF ? PastedImage.image(pdf: $0.data) : PastedImage.image(data: $0.data) }).first,
                      let made = try? document(image, title: title, name: title) else { throw OpenImageError.clipboardUnreadable }
                return made
            }
        }) { result in
            keep(result, store: store, opensEditor: opensEditor) { document in completion?(document.map { [$0] } ?? []) }
        }
    }

    private static func nothingOnClipboard(_ completion: (([CaptureDocument]) -> Void)?) {
        Toast.show(L("No image on the clipboard"), detail: L("Copy a picture, or a picture file in Finder, then try again."), symbol: "doc.on.clipboard")
        completion?([])
    }

    /// The picture at `url` as an imported capture, not yet in History. Safe on a background thread.
    static func document(contentsOf url: URL, title: String) throws -> CaptureDocument {
        guard let image = PastedImage.image(at: url) else { throw OpenImageError.unreadable(url.lastPathComponent) }
        return try document(image, title: title, name: url.lastPathComponent)
    }

    /// `image` (from `PastedImage`) as an imported capture at its point size.
    private static func document(_ image: NSImage, title: String, name: String) throws -> CaptureDocument {
        guard let bitmap = image.representations.first as? NSBitmapImageRep, let pixels = bitmap.cgImage, pixels.width >= 2, pixels.height >= 2 else {
            throw OpenImageError.unreadable(name)
        }
        do { return try CaptureDocument(image: pixels, logicalSize: image.size, title: title, kind: .imported) }
        catch { throw OpenImageError.unreadable(name) }
    }

    /// Asks for pictures (and NeatShot projects), then opens them.
    static func showPanel(store: CaptureStore = .shared) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = imageTypes + [projectType]
        panel.message = L("Choose pictures to annotate, or NeatShot projects to import.")
        panel.prompt = L("Open")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in openImages(in: panel.urls, store: store) where isProject(url) { CaptureActions.importProject(url, store: store) }
    }

    // MARK: Links

    /// Whether a neatshot://open link's file is one the Open panel takes: a regular file (after symlinks), not a folder
    /// or a device, that is a picture, a PDF or a NeatShot project.
    static func opensLinkedFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let resolved = url.resolvingSymlinksInPath()
        guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
        return isImage(resolved) || isProject(resolved)
    }

    /// Opens a neatshot://open link's file as the Open panel would: a picture in the editor, a project imported into
    /// History. Anything else is explained. `opensEditor` and `completion` as for `open(_:store:opensEditor:completion:)`.
    static func openLinkedFile(_ url: URL, store: CaptureStore = .shared, opensEditor: Bool = true, completion: (([CaptureDocument]) -> Void)? = nil) {
        guard opensLinkedFile(url) else {
            let exists = FileManager.default.fileExists(atPath: url.path)
            CaptureUI.show(exists ? OpenImageError.unreadable(url.lastPathComponent) : OpenImageError.missing(url.lastPathComponent))
            completion?([])
            return
        }
        guard isImage(url.resolvingSymlinksInPath()) else {
            let imported = CaptureActions.importProject(url, store: store)
            completion?(imported.map { [$0] } ?? [])
            return
        }
        open([url], store: store, opensEditor: opensEditor, completion: completion)
    }

    /// Open Image… for a menu: the app menu gives it ⌘O.
    static func menuItem(keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: L("Open Image…"), action: #selector(MenuTarget.open(_:)), keyEquivalent: keyEquivalent)
        item.target = MenuTarget.shared
        item.image = NSImage.symbol("photo", size: 13)
        item.setAccessibilityIdentifier("menu.openImage")
        return item
    }

    /// Annotate Clipboard Image, beside Open Image… in the app menu.
    static func clipboardMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: AppAction.openClipboard.title, action: #selector(MenuTarget.openClipboard(_:)), keyEquivalent: "")
        item.target = MenuTarget.shared
        item.image = NSImage.symbol(AppAction.openClipboard.symbolName, size: 13)
        item.setAccessibilityIdentifier("menu.openClipboard")
        return item
    }

    private final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @objc func open(_ sender: Any?) { OpenImage.showPanel() }
        @objc func openClipboard(_ sender: Any?) { OpenImage.openClipboard() }
    }

    // MARK: Menu bar icon

    private static let statusDrop = StatusItemDropTarget()

    /// Lets pictures, projects and guides be dropped on the menu bar icon. The status item's button is in a window of its
    /// own; registered there, the window hands the drag to its delegate.
    static func acceptDrops(on button: NSStatusBarButton?) {
        guard let button else { return }
        guard let window = button.window else {
            DispatchQueue.main.async { if button.window != nil { acceptDrops(on: button) } }
            return
        }
        // Only a window without a delegate of its own: AppKit's status windows have none.
        guard window.delegate == nil || window.delegate === statusDrop else { return }
        statusDrop.button = button
        window.registerForDraggedTypes([.fileURL])
        window.delegate = statusDrop
    }

    /// The files on a dragging pasteboard that dropping on the menu bar icon opens.
    static func droppableFiles(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { isImage($0) || isProject($0) || $0.pathExtension.lowercased() == "enshotguide" }
    }

    /// Opens what was dropped on the menu bar icon: pictures here, projects and guides as opening them in Finder does.
    static func openDropped(_ urls: [URL], store: CaptureStore = .shared) {
        let others = openImages(in: urls, store: store)
        guard !others.isEmpty else { return }
        // Without NeatShot's delegate (the checks), projects are imported here.
        if NSApp.delegate?.application?(NSApp, open: others) == nil {
            for url in others where isProject(url) { CaptureActions.importProject(url, store: store) }
        }
    }
}

enum OpenImageError: LocalizedError {
    case unreadable(String)
    /// A link named a file that isn't there.
    case missing(String)
    /// The clipboard's picture can't be read.
    case clipboardUnreadable
    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return L("“%@” couldn't be opened. It isn't a picture NeatShot can read, or it's larger than 100 megapixels.", name)
        case .missing(let name): return L("“%@” wasn't found. Check the file's path in the link.", name)
        case .clipboardUnreadable:
            return L("The picture on the clipboard couldn't be opened. NeatShot can't read it, or it's larger than 100 megapixels.")
        }
    }
}

/// The menu bar icon's drop target: the delegate of the icon's window (see `OpenImage.acceptDrops(on:)`).
final class StatusItemDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    weak var button: NSStatusBarButton?

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !OpenImage.droppableFiles(on: sender.draggingPasteboard).isEmpty else { return [] }
        button?.highlight(true)
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        OpenImage.droppableFiles(on: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) { button?.highlight(false) }
    func draggingEnded(_ sender: NSDraggingInfo) { button?.highlight(false) }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let urls = OpenImage.droppableFiles(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        // After the drop has returned, so the app the files came from isn't kept waiting while editors open.
        DispatchQueue.main.async { OpenImage.openDropped(urls) }
        return true
    }
}
