import Cocoa

/// Finder Services use a private pasteboard of selected files; they never read an unrelated clipboard image.
final class ImageServices: NSObject {
    static let shared = ImageServices()
    var annotate: ([URL]) -> Void = { OpenImage.open($0) }
    var pin: (CaptureDocument) -> Void = { document in
        CaptureActions.pin(document) { if let error = $0 { CaptureUI.show(error) } }
    }
    var recognize: (CGImage) throws -> String = { try CaptureRecognition.recognize($0).text }
    var writeText: (String) -> Void = {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0, forType: .string)
    }
    var showError: (Error) -> Void = { CaptureUI.show($0) }
    var copied: (String) -> Void = { Toast.show(L("Text Copied"), detail: InstantText.copiedDetail($0)) }

    static func files(in pasteboard: NSPasteboard) throws -> [URL] {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !files.isEmpty, files.count <= OpenImage.maxImages, files.allSatisfy(OpenImage.isImage) else {
            throw NSError(domain: "NeatShot.Services", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("Choose up to %d image files and try again.", OpenImage.maxImages)])
        }
        return files
    }

    @objc func processImages(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do {
            let files = try Self.files(in: pasteboard)
            guard let action = userData, ["annotate", "pin", "copyText"].contains(action) else { throw CaptureError.imageUnavailable }
            if action == "annotate" { annotate(files); return }
            let clipboard = ClipboardRequest()
            let recognize = self.recognize
            CaptureWork.run(pixels: 0, title: L("Opening picture…"), background: true, {
                Result { try files.map { url -> (CaptureDocument, String?) in
                    let document = try OpenImage.document(contentsOf: url, title: url.deletingPathExtension().lastPathComponent)
                    let text = action == "copyText" ? try document.baseCGImage.map(recognize) : nil
                    return (document, text)
                } }
            }) { [weak self] result in
                guard let self else { return }
                do {
                    let values = try result.get()
                    if action == "pin" { values.forEach { self.pin($0.0) }; return }
                    let text = values.compactMap(\.1).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
                    guard !text.isEmpty else { Toast.show(L("No text recognized"), symbol: "text.magnifyingglass"); return }
                    do { try clipboard.perform { self.writeText(text) } } catch { return }
                    self.copied(text)
                } catch { self.showError(error) }
            }
        } catch let problem { error.pointee = problem.localizedDescription as NSString }
    }
}
