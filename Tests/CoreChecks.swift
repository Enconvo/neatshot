import Cocoa
import CoreImage

/// Documents, history, recognition, settings and other shared foundations.
func runCoreChecks() throws {
    let temporary = TestEnv.temporary
    let rectangle = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    var document = try CaptureDocument(image: testImage(), logicalSize: NSSize(width: 300, height: 200), annotations: [rectangle], title: "重开测试")
    let file = temporary.appendingPathComponent("portable.enshot")
    try document.write(to: file)
    let reopened = try CaptureDocument.read(from: file)
    check(reopened.annotations.first?.id == rectangle.id && reopened.annotations.first?.tool == .rectangle, "portable projects preserve editable annotation identities")
    check(try reopened.renderedPNG() == document.renderedPNG(), "save/reopen preserves the full Retina rendering")
    let render = try document.renderedImage().representations.first as! NSBitmapImageRep
    check(render.pixelsWide == 600 && render.pixelsHigh == 400, "project exports preserve source pixel dimensions")
    check(PixelSampler.hex(render.cgImage!, x: 100, y: 320) == "#FF0000", "annotations render at the correct Retina coordinate")
    document.version = 2
    do { try document.write(to: file); check(false, "unsupported version rejected") } catch { check(true, "unsupported project versions are rejected") }
    document.version = 1

    let store = CaptureStore(directory: temporary.appendingPathComponent("history"), indexesText: false)
    try store.save(document)
    document.title = "更新后的项目"
    document.annotations.append(AnnotationItem(tool: .text, color: .white, size: .small, startPoint: NSPoint(x: 50, y: 140), text: "Hello"))
    try store.save(document)
    let newStore = CaptureStore(directory: store.directory)
    check(try newStore.entries().count == 1 && newStore.load(document.id).annotations.count == 2, "history survives a new store instance and atomic project updates")
    try store.updateRecognizedText("invoice 1234 发票", for: document.id)
    check(try store.entries(matching: "发票").count == 1 && store.entries(matching: "missing").isEmpty, "history searches recognized text as well as titles")
    check(FileManager.default.fileExists(atPath: store.imageURL(document.id).path), "history exposes a real PNG file for drag delivery")
    try store.delete(document.id)
    check(try store.entries().isEmpty && !FileManager.default.fileExists(atPath: store.folder(document.id).path), "deleting history removes project, PNG, and thumbnail together")

    let qrFilter = CIFilter(name: "CIQRCodeGenerator")!
    qrFilter.setValue(Data("https://example.com/enshot-test".utf8), forKey: "inputMessage")
    let qrImage = qrFilter.outputImage!.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    let qr = CIContext().createCGImage(qrImage, from: qrImage.extent)!
    let recognized = try CaptureRecognition.recognize(qr)
    check(recognized.qrCodes == ["https://example.com/enshot-test"], "Vision recognizes and returns QR payloads locally")

    let textImage = NSImage(size: NSSize(width: 700, height: 160))
    textImage.lockFocus()
    NSColor.white.setFill(); NSRect(origin: .zero, size: textImage.size).fill()
    ("ENSHOT ACCEPTANCE 2026" as NSString).draw(at: NSPoint(x: 24, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 38, weight: .bold), .foregroundColor: NSColor.black])
    textImage.unlockFocus()
    var textRect = NSRect(origin: .zero, size: textImage.size)
    let textCG = textImage.cgImage(forProposedRect: &textRect, context: nil, hints: nil)!
    let result = try CaptureRecognition.recognize(textCG)
    check(result.text.contains("ENSHOT") && result.text.contains("2026"), "OCR recognizes real rendered text locally")
    let searchStore = CaptureStore(directory: temporary.appendingPathComponent("search-history"))
    let textDocument = try CaptureDocument(image: textCG, logicalSize: textImage.size)
    try searchStore.save(textDocument)
    let deadline = Date(timeIntervalSinceNow: 25)
    while Date() < deadline, try searchStore.entries(matching: "ACCEPTANCE").isEmpty { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    check(try searchStore.entries(matching: "ACCEPTANCE").count == 1, "automatic OCR indexes saved history for text search")

    try runFoundationChecks()
}

/// Rendering, beautify, settings, shortcuts, URL automation and localization.
func runFoundationChecks() throws {
    let longName = FileNaming.name(template: "{title}", title: String(repeating: "截图标题", count: 100))
    check(longName.utf8.count <= 200 && !longName.isEmpty, "file names from long CJK titles stay within the file-system byte limit")

    // Projects written before 2.0 have no crop, beautify, fill or text background.
    let legacy = try TestEnv.document(title: "Legacy")
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
    json.removeValue(forKey: "kind")
    var annotation = (json["annotations"] as! [[String: Any]])[0]
    annotation.removeValue(forKey: "filled"); annotation.removeValue(forKey: "textBackground")
    json["annotations"] = [annotation]
    let legacyURL = TestEnv.temporary.appendingPathComponent("legacy.enshot")
    try JSONSerialization.data(withJSONObject: json).write(to: legacyURL)
    let decoded = try CaptureDocument.read(from: legacyURL)
    check(decoded.beautify == nil && decoded.crop == nil && decoded.annotations[0].filled == false && decoded.annotations[0].textBackground == .none,
          "projects without 2.0 fields open with defaults")

    // Non-destructive crop and beautify change the export, never the base image.
    var styled = try TestEnv.document(title: "Styled", annotations: [])
    styled.crop = CGRect(x: 50, y: 40, width: 200, height: 100)
    check(try styled.renderedCGImage().width == 400 && styled.renderedCGImage().height == 200, "crop exports only the cropped Retina pixels")
    styled.beautify = BeautifyStyle(background: "#D7EBDF", ratio: .wide, padding: 40, cornerRadius: 12, shadow: 0.4)
    let beautified = try styled.renderedCGImage()
    check(abs(CGFloat(beautified.width) / CGFloat(beautified.height) - 16.0 / 9.0) < 0.01, "beautify 16:9 produces a 16:9 image")
    check(styled.exportPixelSize == NSSize(width: beautified.width, height: beautified.height), "export size matches the rendered pixels")
    check(PixelSampler.hex(beautified, x: 2, y: 2) == "#D7EBDF", "beautify paints the chosen background")
    check(styled.baseCGImage!.width == 600, "beautify and crop keep the original pixels")
    var invalid = styled
    invalid.beautify?.padding = 9_999
    do { try invalid.validate(); check(false, "invalid beautify rejected") } catch { check(true, "projects with out-of-range beautify values are rejected") }

    // New annotation tools render where they are drawn.
    let plain = try TestEnv.document(title: "Tools", annotations: [])
    let base = try plain.renderedCGImage()
    func rendered(_ items: [AnnotationItem]) throws -> CGImage {
        var document = plain; document.annotations = items; return try document.renderedCGImage()
    }
    let blur = try rendered([AnnotationItem(tool: .blur, color: .red, size: .medium, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 120))])
    check(PixelSampler.hex(blur, x: 140, y: 260) != PixelSampler.hex(base, x: 140, y: 260) && PixelSampler.hex(blur, x: 500, y: 50) == PixelSampler.hex(base, x: 500, y: 50),
          "blur changes only the covered region")
    let spotlight = try rendered([AnnotationItem(tool: .spotlight, color: .red, size: .medium, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 120))])
    check(PixelSampler.hex(spotlight, x: 140, y: 260) == PixelSampler.hex(base, x: 140, y: 260) && PixelSampler.hex(spotlight, x: 500, y: 50) != PixelSampler.hex(base, x: 500, y: 50),
          "spotlight dims everything outside the focus area")
    let highlight = try rendered([AnnotationItem(tool: .highlighter, color: Theme.annotationYellow, size: .large, points: [NSPoint(x: 20, y: 100), NSPoint(x: 280, y: 100)])])
    check(PixelSampler.hex(highlight, x: 300, y: 200) != PixelSampler.hex(base, x: 300, y: 200), "highlighter marks the stroke")
    let filled = try rendered([AnnotationItem(tool: .rectangle, color: .red, size: .small, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 120), filled: true)])
    check(PixelSampler.hex(filled, x: 140, y: 260) != PixelSampler.hex(base, x: 140, y: 260), "filled rectangles tint their interior")
    let label = try rendered([AnnotationItem(tool: .text, color: .red, size: .large, startPoint: NSPoint(x: 20, y: 20), text: "Hi\nthere", textBackground: .white)])
    check(PixelSampler.hex(label, x: 44, y: 356) == "#FFFFFF", "text with a white background draws a white label")
    check(AnnotationTool.toolbarOrder.compactMap(\.shortcut).joined() == "realphmbtsf", "tool shortcuts follow R E A L P H M B T S F")

    // File naming and encoding.
    let date = ISO8601DateFormatter().date(from: "2026-10-22T09:41:05Z")!
    let name = FileNaming.name(template: "NeatShot {date} {time} {app}", date: date, app: "Safari/Web")
    check(name.hasPrefix("NeatShot 2026-10-2") && name.hasSuffix("Safari-Web") && !name.contains("/"), "file names expand tokens and strip path separators")
    check(FileNaming.name(template: "{app}", app: "") == "NeatShot", "an empty file name falls back to NeatShot")
    let folder = TestEnv.temporary.appendingPathComponent("naming", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("Shot.png"))
    check(FileNaming.uniqueURL(in: folder, base: "Shot", extension: "png").lastPathComponent == "Shot 2.png", "saving never overwrites an existing file")
    let jpeg = try ImageEncoder.data(from: base, format: .jpeg)
    check(jpeg.starts(with: [0xFF, 0xD8]), "JPEG export writes JPEG data")
    check(try ImageEncoder.exportImage(plain, fullResolution: false).width == 300, "exports can be scaled to point size")

    // Settings defaults and persistence.
    let settings = TestEnv.settings
    check(settings.copyAfterCapture && settings.showQuickOverlay && !settings.saveAfterCapture && settings.overlayAutoHide == 6, "after-capture defaults match the design")
    settings.overlayCorner = .bottomLeft
    settings.rememberColor("#F2382C"); settings.rememberColor("#14A57A"); settings.rememberColor("#F2382C")
    check(settings.overlayCorner == .bottomLeft && settings.recentColors == ["#F2382C", "#14A57A"], "settings persist and recent colors stay unique")
    check(!settings.allowURLAutomation, "URL automation is off by default")

    // Shortcuts.
    let hotKeys = HotKeyManager(settings: settings)
    check(hotKeys.shortcut(for: .captureArea)?.displayString == "⌥Z", "the area shortcut defaults to Option-Z")
    let defaulted = AppAction.allCases.filter { $0.defaultShortcut != nil }
    check(Set(defaulted.compactMap { hotKeys.shortcut(for: $0) }).count == defaulted.count, "default shortcuts don't collide")
    hotKeys.setShortcut(KeyCombo(6, [.option]), for: .pickColor)
    check(hotKeys.shortcut(for: .pickColor)?.displayString == "⌥Z" && hotKeys.shortcut(for: .captureArea) == nil, "assigning a used shortcut moves it")
    hotKeys.resetToDefaults()
    hotKeys.unregisterAll()
    check(hotKeys.shortcut(for: .captureArea)?.displayString == "⌥Z" && hotKeys.shortcut(for: .pickColor)?.displayString == "⌃⌥C", "shortcuts reset to defaults")
    let legacyDefaults = UserDefaults(suiteName: "ENShotTests-legacy-" + UUID().uuidString)!
    legacyDefaults.set("ctrl_cmd_a", forKey: "ENShot.ShortcutPreset")
    // The migration runs inside HotKeyManager.shared's initializer: a settings notification there made the status
    // item read HotKeyManager.shared again and trap at launch for users of a 1.x preset.
    var migrationNotices = 0
    let migrationObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: nil) { _ in migrationNotices += 1 }
    let migrated = HotKeyManager(settings: AppSettings(defaults: legacyDefaults))
    NotificationCenter.default.removeObserver(migrationObserver)
    check(migrated.shortcut(for: .captureArea)?.displayString == "⌃⌘A" && legacyDefaults.string(forKey: "ENShot.ShortcutPreset") == nil, "1.x shortcut presets migrate to the area shortcut")
    check(migrationNotices == 0, "migrating a 1.x preset posts no settings notification while the hot key manager is being created")
    let typed = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!
    check(KeyCombo(event: typed) == nil, "a plain letter can't become a global shortcut")

    // URL automation is refused unless enabled.
    check(!AppActions.handle(URL(string: "enshot://capture?mode=area")!, settings: settings), "URL automation does nothing while disabled")

    // Recognition groups lines into blocks.
    let blocks = CaptureRecognition.group([("Hello", CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.05)), ("world", CGRect(x: 0.1, y: 0.74, width: 0.3, height: 0.05)),
                                           ("Footer", CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.05))])
    check(blocks.count == 2 && blocks[0].text == "Hello world" && blocks[0].lines == ["Hello", "world"], "recognized lines group into paragraphs")

    // Delivery uses the given store and settings.
    let deliveryStore = TestEnv.store("delivery")
    settings.showQuickOverlay = false
    settings.copyAfterCapture = true
    let delivered = CaptureActions.deliver(try TestEnv.document(title: "Delivered"), store: deliveryStore, settings: settings)
    check(try delivered != nil && deliveryStore.entries().count == 1 && NSPasteboard.general.data(forType: .png) != nil, "delivery saves history and copies the image")
    #if DEBUG
    check(Toast.lastMessageForTesting == L("Copied"), "delivery confirms the copy when the quick overlay is off")
    #endif

    // Retention removes only old captures.
    var old = try TestEnv.document(title: "Old")
    old.createdAt = Date(timeIntervalSinceNow: -40 * 86_400)
    try deliveryStore.save(old)
    check(try deliveryStore.applyRetention(days: 30) == 1 && deliveryStore.entries().count == 1, "retention deletes captures older than the limit")

    try runStoreDurabilityChecks()
    try runFeedbackChecks()
    try runFileNameSafetyChecks()
    try runSettingsRobustnessChecks()
    try runURLAutomationSafetyChecks()
}

/// History that survives damage, partial failures and crashes, and delivery that never loses a capture.
private func runStoreDurabilityChecks() throws {
    let fm = FileManager.default
    let store = TestEnv.store("durability")
    let damaged = try TestEnv.document(title: "Damaged metadata")
    try store.save(damaged)
    try Data("{not json".utf8).write(to: store.folder(damaged.id).appendingPathComponent("metadata.json"))
    let recovered = try store.entries()
    check(recovered.count == 1 && recovered[0].title == "Damaged metadata" && store.entry(damaged.id) != nil,
          "a capture with damaged metadata stays in history and its metadata is rebuilt")

    let second = try TestEnv.document(title: "Second")
    try store.save(second)
    do {
        try store.delete([UUID(), damaged.id, second.id])
        check(false, "deleting a missing capture reports an error")
    } catch {
        check(try store.entries().isEmpty, "one failed delete in a batch doesn't keep the other captures")
    }

    let oldStage = store.directory.appendingPathComponent(".pending-old", isDirectory: true)
    let newStage = store.directory.appendingPathComponent(".pending-new", isDirectory: true)
    let trash = store.directory.appendingPathComponent(".deleting-old", isDirectory: true)
    for url in [oldStage, newStage, trash] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7_200)], ofItemAtPath: oldStage.path)
    store.applyRetention(days: 0)
    check(!fm.fileExists(atPath: oldStage.path) && !fm.fileExists(atPath: trash.path) && fm.fileExists(atPath: newStage.path),
          "leftovers of interrupted saves and deletes are cleaned up, a save in progress is not")

    let kept = try TestEnv.document(title: "Keeps text")
    try store.save(kept)
    try store.updateRecognizedText("invoice 42", for: kept.id)
    try store.rename(kept.id, to: "Renamed")
    check(store.entry(kept.id)?.recognizedText == "invoice 42" && store.entry(kept.id)?.title == "Renamed", "renaming keeps the recognized text")
    var edited = try store.load(kept.id)
    edited.annotations = []
    try store.save(edited)
    check(store.entry(kept.id)?.recognizedText == "", "changing the pixels drops recognized text that no longer matches")
    check(fm.fileExists(atPath: store.thumbnailURL(kept.id).path) && store.entry(kept.id)?.pixelWidth == 600, "saving writes the thumbnail and pixel size")

    // History can't be written: the capture still reaches the clipboard and the error is reported.
    let blocker = TestEnv.temporary.appendingPathComponent("not-a-folder")
    try Data("x".utf8).write(to: blocker)
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-delivery-" + UUID().uuidString)!)
    settings.showQuickOverlay = false
    settings.copyAfterCapture = true
    NoticeCenter.shared.dismissAll()
    NSPasteboard.general.clearContents()
    let rescued = CaptureActions.deliver(try TestEnv.document(title: "No history"), store: CaptureStore(directory: blocker.appendingPathComponent("history"), indexesText: false),
                                         settings: settings)
    check(rescued != nil && NSPasteboard.general.data(forType: .png) != nil && NoticeCenter.shared.lastNoticeForTesting?.style == .error,
          "a capture that can't be added to history is still copied, and the failure is shown")

    // An unwritable save folder doesn't cancel the other after-capture steps.
    settings.saveAfterCapture = true
    settings.saveFolder = blocker.appendingPathComponent("exports", isDirectory: true)
    let saving = TestEnv.store("delivery-save-fails")
    NoticeCenter.shared.dismissAll()
    NSPasteboard.general.clearContents()
    let partly = CaptureActions.deliver(try TestEnv.document(title: "Folder gone"), store: saving, settings: settings)
    check(try partly != nil && saving.entries().count == 1 && NSPasteboard.general.data(forType: .png) != nil
          && NoticeCenter.shared.lastNoticeForTesting?.style == .error, "a failing save folder is reported without cancelling history and copy")
    NoticeCenter.shared.dismissAll()
}

/// Toasts, notice stacking and closure targets.
private func runFeedbackChecks() throws {
    Toast.show("First", duration: 0.05)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
    Toast.show("Second", duration: 5)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
    check(Toast.isVisibleForTesting, "a toast shown while the previous one fades out stays on screen")

    NoticeCenter.shared.dismissAll()
    NoticeCenter.shared.show(Notice(style: .permission, title: "Permission", message: "Needs a choice",
                                    actions: [NoticeAction(title: "OK", handler: {})]))
    for index in 1...6 { NoticeCenter.shared.show(Notice(style: .error, title: "Error \(index)", message: "Message")) }
    check(NoticeCenter.shared.visibleCountForTesting == NoticeCenter.maxVisible, "a burst of errors keeps the notice stack on screen")
    NoticeCenter.shared.dismissAll()

    // A full disk says so, once, however many steps of a capture failed for it.
    let diskFull = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
    let wrappedDiskFull = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                  userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
    check(CaptureUI.isOutOfSpace(diskFull) && CaptureUI.isOutOfSpace(wrappedDiskFull) && !CaptureUI.isOutOfSpace(CaptureError.imageUnavailable),
          "a full disk is recognized, also inside another error")
    CaptureUI.show(diskFull)
    CaptureUI.show(wrappedDiskFull)
    check(NoticeCenter.shared.visibleCountForTesting == 1 && NoticeCenter.shared.lastNoticeForTesting?.title == L("Not enough disk space"),
          "a full disk shows one notice that says so, instead of Something went wrong for each step")
    NoticeCenter.shared.dismissAll()

    // Captures check for room before anything is written, with the disk made to look full.
    let previousSpace = DiskSpace.available
    defer { DiskSpace.available = previousSpace }
    var asked: [Int64] = []
    DiskSpace.available = { _, needed in asked.append(needed); return 10_000_000 }
    let fullStore = TestEnv.store("disk-full")
    let fullSuite = "ENShotTests-disk-full-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: fullSuite) }
    let fullSettings = AppSettings(defaults: UserDefaults(suiteName: fullSuite)!)
    fullSettings.saveFolder = TestEnv.temporary.appendingPathComponent("disk-full-folder", isDirectory: true)
    let capture = try TestEnv.document(title: "Disk full")
    var historyError: Error?
    do { try fullStore.save(capture) } catch { historyError = error }
    var folderError: Error?
    do { _ = try CaptureActions.saveToFolder(capture, settings: fullSettings) } catch { folderError = error }
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: fullSettings.saveFolder.path)) ?? []
    check(historyError.map(CaptureUI.isOutOfSpace) == true && ((try? fullStore.entries()) ?? []).isEmpty
          && folderError.map(CaptureUI.isOutOfSpace) == true && leftovers.isEmpty && asked.allSatisfy { $0 > DiskSpace.margin },
          "a disk without room for a capture says so before writing it to history or the save folder (\(asked))")
    DiskSpace.available = { _, _ in 1_000_000_000_000 }
    try fullStore.save(capture)
    let saved = try fullStore.entries().count
    check(saved == 1, "with room, the same capture saves")
    DiskSpace.available = { _, _ in nil }
    var unreadable: Error?
    do { try DiskSpace.ensureRoom(for: 1_000_000_000_000, at: TestEnv.temporary) } catch { unreadable = error }
    check(unreadable == nil, "a disk whose free space can't be read doesn't stop a save")

    // A project export checks too, sized from the project History keeps.
    let exported = TestEnv.temporary.appendingPathComponent("disk-full-export.enshot")
    try? FileManager.default.removeItem(at: exported)
    let keptSize = Int64((try fullStore.projectURL(capture.id).resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
    asked = []
    DiskSpace.available = { _, needed in asked.append(needed); return 10_000_000 }
    var projectError: Error?
    do { try CaptureActions.writeProject(capture, to: exported, store: fullStore) } catch { projectError = error }
    check(projectError.map(CaptureUI.isOutOfSpace) == true && !FileManager.default.fileExists(atPath: exported.path)
          && keptSize > 0 && asked == [keptSize + DiskSpace.margin],
          "a project export without room says so before writing, sized from the project History keeps (\(asked), \(keptSize))")
    DiskSpace.available = { _, _ in 1_000_000_000_000 }
    try CaptureActions.writeProject(capture, to: exported, store: fullStore)
    check(FileManager.default.fileExists(atPath: exported.path), "with room, the project is written")

    var fired = false
    autoreleasepool {
        for _ in 0..<20 { ClosureTarget.shared.register(NSButton()) {} }
    }
    let button = NSButton()
    ClosureTarget.shared.register(button) { fired = true }
    button.performClick(nil)
    check(fired && ClosureTarget.shared.storedCountForTesting == ClosureTarget.shared.registeredCountForTesting,
          "closures of released controls are dropped")
}

/// Seconds `body` takes.
private func seconds(_ body: () throws -> Void) rethrows -> TimeInterval {
    let start = Date()
    try body()
    return Date().timeIntervalSince(start)
}

/// File names built from window titles, app names and imported titles stay one plain file name in the save folder.
private func runFileNameSafetyChecks() throws {
    func named(_ title: String) -> String { FileNaming.name(template: "{title}", title: title) }
    check(named("../../x") == "x" && named("/etc/passwd") == "etc-passwd" && named("..") == "NeatShot",
          "file names can't climb out of the save folder")
    check(named(".hidden") == "hidden" && named("-rf") == "rf", "file names never start with a dot or a dash")
    check(named("a\u{0}b") == "a-b" && named("a\u{7}b\u{85}c") == "a-b-c", "NUL and control characters in a title can't cut the file name short")
    check(named("invoice\u{202E}gnp.app") == "invoicegnp.app" && named("a\u{200B}b\u{FEFF}c") == "abc",
          "direction-changing and invisible characters can't disguise a file name")
    check(named("👨\u{200D}👩\u{200D}👧 family") == "👨\u{200D}👩\u{200D}👧 family", "emoji joiners are kept")
    let decomposed = String(repeating: "e\u{301}", count: 300)
    let accented = named(decomposed)
    check(accented == accented.precomposedStringWithCanonicalMapping && accented.decomposedStringWithCanonicalMapping.utf8.count <= 200 && !accented.isEmpty,
          "file names are composed and fit 255 bytes even where the file system stores them decomposed")
    var stacked = ""
    let stackedTime = seconds { stacked = named("a" + String(repeating: "\u{301}", count: 50_000) + "b") }
    check(!stacked.isEmpty && !stacked.hasPrefix(".") && stackedTime < 2, "a title of thousands of stacked accents gives a short name quickly")
    let hugeTime = seconds { _ = named(String(repeating: "标题 ", count: 200_000)) }
    check(hugeTime < 2, "a megabyte-long title is named quickly")
    check(FileNaming.name(template: "{size}", size: NSSize(width: CGFloat.nan, height: 5)) == "NeatShot"
          && FileNaming.name(template: "{size}", size: NSSize(width: CGFloat.infinity, height: 5)) == "NeatShot",
          "a size that isn't a number doesn't crash file naming")
    check(!FileNaming.name(template: "{date} {time}", date: .distantFuture).isEmpty, "far-off dates still give a file name")

    // Default folders: NeatShot for new installs, the ENShot folder an earlier version saved to when it exists.
    let fresh = TestEnv.temporary.appendingPathComponent("default-fresh-" + UUID().uuidString, isDirectory: true)
    let upgraded = TestEnv.temporary.appendingPathComponent("default-upgraded-" + UUID().uuidString, isDirectory: true)
    let fileOnly = TestEnv.temporary.appendingPathComponent("default-file-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: upgraded.appendingPathComponent("ENShot"), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: upgraded.appendingPathComponent("ENShot/old.png"))
    try FileManager.default.createDirectory(at: fileOnly, withIntermediateDirectories: true)
    try Data().write(to: fileOnly.appendingPathComponent("ENShot"))
    check(AppSettings.defaultFolder(in: fresh) == fresh.appendingPathComponent("NeatShot", isDirectory: true),
          "a new install saves into a NeatShot folder")
    check(AppSettings.defaultFolder(in: upgraded) == upgraded.appendingPathComponent("ENShot", isDirectory: true)
          && (try? Data(contentsOf: upgraded.appendingPathComponent("ENShot/old.png"))) == Data("old".utf8)
          && !FileManager.default.fileExists(atPath: upgraded.appendingPathComponent("NeatShot").path),
          "an existing ENShot folder stays the default and its files aren't moved")
    check(AppSettings.defaultFolder(in: fileOnly) == fileOnly.appendingPathComponent("NeatShot", isDirectory: true),
          "a file named ENShot isn't taken for the old folder")
    let unpicked = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-default-folders-" + UUID().uuidString)!)
    let home = FileManager.default
    check(unpicked.saveFolder == AppSettings.defaultFolder(in: home.urls(for: .picturesDirectory, in: .userDomainMask)[0])
          && unpicked.recordingFolder == AppSettings.defaultFolder(in: home.urls(for: .moviesDirectory, in: .userDomainMask)[0]),
          "screenshots and recordings use the default folders until the user picks one")
    unpicked.saveFolder = fresh
    unpicked.recordingFolder = fresh
    check(unpicked.saveFolder == fresh && unpicked.recordingFolder == fresh, "a folder the user picked wins over the default folders")

    // Saving into a folder that was removed, that became a file, or that is a link to another folder.
    let document = try TestEnv.document(title: "../Folder test")
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-folders-" + UUID().uuidString)!)
    let root = TestEnv.temporary.appendingPathComponent("folder-safety", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    settings.saveFolder = root.appendingPathComponent("removed", isDirectory: true)
    settings.filenameTemplate = "{title}"
    let recreated = try CaptureActions.saveToFolder(document, settings: settings)
    check(recreated.deletingLastPathComponent().lastPathComponent == "removed" && recreated.lastPathComponent == "Folder test.png",
          "a save folder that was removed is created again, and the title can't leave it")
    let file = root.appendingPathComponent("now-a-file")
    try Data("x".utf8).write(to: file)
    let toFile = root.appendingPathComponent("link-to-file")
    try FileManager.default.createSymbolicLink(at: toFile, withDestinationURL: file)
    settings.saveFolder = toFile
    var refused = false
    do { try CaptureActions.saveToFolder(document, settings: settings) } catch CaptureError.folderUnavailable { refused = true }
    check(refused && (try? Data(contentsOf: file)) == Data("x".utf8), "a save folder that became a link to a file is reported, and the file is untouched")
    let target = root.appendingPathComponent("target", isDirectory: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let linked = root.appendingPathComponent("linked", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)
    try Data().write(to: target.appendingPathComponent("Taken.png"))
    settings.saveFolder = linked
    settings.filenameTemplate = "Taken"
    let throughLink = try CaptureActions.saveToFolder(document, settings: settings)
    check(throughLink.lastPathComponent == "Taken 2.png" && (try? Data(contentsOf: target.appendingPathComponent("Taken.png"))) == Data(),
          "a save folder that is a link saves into its target without replacing a file there")

    // History is readable by the user only, also when an older version created it for everyone.
    let history = TestEnv.temporary.appendingPathComponent("private-history", isDirectory: true)
    try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try CaptureStore(directory: history, indexesText: false).save(try TestEnv.document(title: "Private"))
    let mode = (try FileManager.default.attributesOfItem(atPath: history.path))[.posixPermissions] as? Int ?? 0o777
    check(mode & 0o077 == 0, "the history folder can't be read by other users")
}

/// Settings written by an older version, by hand or by another tool, with any type or value.
private func runSettingsRobustnessChecks() throws {
    let names = ["CopyAfterCapture", "ShowQuickOverlay", "SaveAfterCapture", "OpenEditorAfterCapture", "OverlayCorner", "OverlayAutoHide",
                 "ShowCursor", "ImageFormat", "SaveFolder", "FilenameTemplate", "SaveFullResolution", "AnnotationColor", "AnnotationSize",
                 "Beautify", "BeautifyPresets", "AutoApplyBeautify", "RetentionDays", "AllowURLAutomation", "ConfirmUnattendedURLActions", "OnboardingCompleted",
                 "PermissionBannerDismissed", "RecentColors", "ColorFormat", "OCRKeepLineBreaks", "OCRLanguage", "ShortcutPreset",
                 "Library.ViewMode", "Library.Filter", "Library.Sort"] + AppAction.allCases.map { "Shortcut." + $0.rawValue }
    let garbage: [Any] = ["garbage", "", "relative/folder", 12_345, -7, Int.max, Double.nan, -Double.infinity, 1e300, true,
                          [1, 2], ["#FF0000", "nope", 3] as [Any], ["key": 1], Data([0xFF, 0x00, 0x7B]), Date(),
                          Data(#"{"combo":{"keyCode":6,"modifiers":0}}"#.utf8), Data(#"{"combo":{"keyCode":4294967295,"modifiers":4294967295}}"#.utf8),
                          Data(##"{"padding":9999,"background":"#ZZZZZZ"}"##.utf8)]
    for value in garbage {
        let suite = "ENShotTests-garbage-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        for name in names { defaults.set(value, forKey: "ENShot." + name) }
        let settings = AppSettings(defaults: defaults)
        let hotKeys = HotKeyManager(settings: settings)
        _ = (settings.copyAfterCapture, settings.showQuickOverlay, settings.saveAfterCapture, settings.openEditorAfterCapture, settings.overlayCorner,
             settings.showCursor, settings.imageFormat, settings.saveAtFullResolution, settings.annotationColor, settings.annotationSize,
             settings.autoApplyBeautify, settings.allowURLAutomation, settings.onboardingCompleted, settings.permissionBannerDismissed,
             settings.ocrKeepsLineBreaks, settings.ocrLanguageChoice)
        let label = String(describing: value).prefix(24)
        check(settings.overlayAutoHide.isFinite && (0...3_600).contains(settings.overlayAutoHide) && (0...36_500).contains(settings.retentionDays)
              && (0...2).contains(settings.colorFormat) && Theme.palette.indices.contains(settings.annotationColorIndex),
              "settings holding \(label) read as values in range")
        check(settings.saveFolder.path.hasPrefix("/") && !settings.filenameTemplate.isEmpty && settings.defaultBeautify.isValid
              && settings.beautifyPresets.allSatisfy(\.style.isValid) && settings.recentColors.allSatisfy { NSColor(hexString: $0) != nil },
              "settings holding \(label) give a full save path, a template, a valid style and valid colors")
        check(AppAction.allCases.allSatisfy { hotKeys.shortcut(for: $0).map { $0.isValid && !$0.displayString.isEmpty } ?? true }
              && defaults.object(forKey: "ENShot.ShortcutPreset") == nil,
              "shortcuts holding \(label) are valid or the default, and the old preset key is dropped")
    }
    // A stored shortcut that is only a letter, or an unknown key, would steal typing in every app.
    let suite = "ENShotTests-shortcuts-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set(Data(#"{"combo":{"keyCode":6,"modifiers":0}}"#.utf8), forKey: "ENShot.Shortcut.captureArea")
    defaults.set(Data(#"{}"#.utf8), forKey: "ENShot.Shortcut.captureWindow")
    defaults.set(Data(#"{"combo":{"keyCode":122,"modifiers":0}}"#.utf8), forKey: "ENShot.Shortcut.pickColor")
    let settings = AppSettings(defaults: defaults)
    check(settings.shortcut(for: .captureArea) == AppAction.captureArea.defaultShortcut && settings.shortcut(for: .captureWindow) == nil
          && settings.shortcut(for: .pickColor)?.displayString == "F1",
          "a stored plain-letter shortcut falls back to the default, a removed one stays removed, a lone function key is kept")
    let odd = KeyCombo(keyCode: .max, modifiers: .max)
    check(!odd.isValid && odd.displayString.hasSuffix("?") && odd.menuKeyEquivalent.isEmpty, "an unknown key code shows as ? instead of crashing")
    for code: UInt16 in [0x3F, 0x7F, 0xFF, 0xFFFF] {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code)!
        check(KeyCombo(event: event) == nil, "key code \(code) isn't accepted as a shortcut")
    }
}

/// enshot:// links: strict parameters, and a question before anything is captured, recorded or shown without a selection.
private func runURLAutomationSafetyChecks() throws {
    let suite = "ENShotTests-automation-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    settings.allowURLAutomation = true
    check(settings.confirmUnattendedURLActions, "links that capture without a selection ask first by default")
    func request(_ link: String) -> AppActions.AutomationRequest? { AppActions.AutomationRequest(URL(string: link)!) }
    let parsed = request("enshot://capture?mode=window&then=save&delay=99")
    check(parsed?.action == .capture(.window) && parsed?.then == .save && parsed?.delay == 10, "a capture link is read with its delay capped")
    check(request("ENSHOT:capture?MODE=Region")?.action == .capture(.area) && request("enshot://ocr?delay=2")?.delay == 2,
          "scheme, route and parameter names are case-insensitive")
    for link in ["enshot://capture?mode=area&mod=window", "enshot://capture?then=copy&then=save", "enshot://capture?mode=area&mode=fullscreen",
                 "enshot://pick-color?delay=3", "enshot://history?path=/etc", "enshot://record?then=copy", "enshot://capture?delay=-inf",
                 "enshot://capture?delay=1e999", "enshot://capture?then=", "enshot://", "enshot://capture/../history?x=1"] {
        check(request(link) == nil && !AppActions.handle(URL(string: link)!, settings: settings), "the link \(link) does nothing")
    }
    check(request("enshot://capture?mode=area")?.confirmation == nil && request("enshot://ocr")?.confirmation == nil
          && request("enshot://pick-color")?.confirmation == nil, "captures where the user selects something don't ask first")
    check(request("neatshot://restore")?.action == .restoreRecentlyClosed && request("neatshot://restore-recently-closed")?.action == .restoreRecentlyClosed
          && request("neatshot://restore?id=1") == nil, "neatshot://restore, and CleanShot's restore-recently-closed, bring back closed captures")
    for link in ["enshot://capture?mode=fullscreen", "enshot://record", "enshot://pin-clipboard", "enshot://history", "enshot://restore"] {
        NoticeCenter.shared.dismissAll()
        check(request(link)?.confirmation != nil && AppActions.handle(URL(string: link)!, settings: settings)
              && NoticeCenter.shared.lastNoticeForTesting?.key == "automation.confirm" && NoticeCenter.shared.visibleCountForTesting == 1
              && !StepRecorder.shared.isRecording, "\(link) asks before it runs")
    }
    _ = AppActions.handle(URL(string: "enshot://history")!, settings: settings)
    check(NoticeCenter.shared.visibleCountForTesting == 1, "repeated requests replace the question instead of stacking")
    NoticeCenter.shared.dismissAll()

    // neatshot:// is the scheme shown everywhere; enshot:// links from before the rename are read the same way.
    let links = ["capture?mode=window&then=save&delay=3", "capture?mode=region", "ocr?delay=2", "record", "pick-color", "pin-clipboard", "history",
                 "restore", "capture?mode=everything", "capture?then=copy&then=save", "history?path=/etc", ""]
    func describe(_ request: AppActions.AutomationRequest?) -> String {
        request.map { "\($0.action) \($0.delay) \(String(describing: $0.then)) \($0.confirmation?.title ?? "-")" } ?? "nil"
    }
    check(links.allSatisfy { describe(request("neatshot://" + $0)) == describe(request("enshot://" + $0)) }
          && request("NeatShot:capture?MODE=Region")?.action == .capture(.area) && request("neatshot://capture?mode=window&then=save")?.then == .save,
          "neatshot:// and enshot:// links route identically")
    check(request("neatshots://capture") == nil && request("https://neatshot.app/capture") == nil && !AppActions.isAutomationScheme(URL(string: "neat-shot://capture")!),
          "only the two NeatShot schemes are automation links")
    check(AppActions.urlExamples.allSatisfy { $0.url.hasPrefix("neatshot://") && request($0.url) != nil }, "Settings shows working neatshot:// examples")
    let plist = NSDictionary(contentsOf: TestEnv.projectDirectory.appendingPathComponent("Resources/Info.plist")) as? [String: Any]
    let schemes = ((plist?["CFBundleURLTypes"] as? [[String: Any]]) ?? []).flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
    check(Set(schemes) == AppActions.automationSchemes, "Info.plist registers both neatshot:// and enshot://")
    NoticeCenter.shared.dismissAll()
    try runURLRouteChecks(settings: settings)
}

/// The routes launchers use (G31), and CleanShot's names for them: screen recording, opening a file, desktop icons in
/// screenshots, the last capture, and the capture links' other names.
private func runURLRouteChecks(settings: AppSettings) throws {
    func request(_ link: String) -> AppActions.AutomationRequest? { AppActions.AutomationRequest(URL(string: link)!) }
    func encoded(_ path: String) -> String { path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "/.-_~")))! }
    let annotated = request("neatshot://capture-area?action=annotate")
    check(annotated?.action == .capture(.area) && annotated?.then == .edit && request("neatshot://capture-window?then=save&delay=2")?.delay == 2
          && request("neatshot://capture-window")?.action == .capture(.window) && request("neatshot://scrolling-capture")?.action == .capture(.scrolling)
          && request("neatshot://capture-text")?.action == .capture(.text) && request("neatshot://open-history")?.action == .history
          && request("neatshot://self-timer?action=copy")?.action == .selfTimer && request("neatshot://self-timer?action=copy")?.then == .copy
          && request("neatshot://capture?mode=area&action=pin")?.then == .pin && request("enshot://capture-fullscreen")?.action == .capture(.fullscreen),
          "CleanShot's names for the captures, History and the self-timer work, with action= for then= (annotate is edit)")
    for link in ["neatshot://capture-area?action=upload", "neatshot://capture-area?then=copy&action=save", "neatshot://capture-area?mode=window",
                 "neatshot://self-timer?delay=3", "neatshot://record-screen?x=1", "neatshot://toggle-desktop-icons?on=1",
                 "neatshot://open?path=relative/file.png", "neatshot://open?path=https://example.com/a.png", "neatshot://open?path=",
                 "neatshot://open?path=/a.png&filepath=/b.png", "neatshot://open?path=/a.png&path=/b.png", "neatshot://open?file=/a.png",
                 "neatshot://edit-last-capture?id=1", "neatshot://capture-text?filepath=/a.png"] {
        check(request(link) == nil && !AppActions.handle(URL(string: link)!, settings: settings), "the link \(link) does nothing")
    }
    check(request("neatshot://capture-fullscreen")?.confirmation != nil && request("neatshot://self-timer")?.confirmation == nil
          && request("neatshot://record-screen")?.action == .recordScreen && request("neatshot://record-screen")?.confirmation == nil
          && request("neatshot://record")?.action == .recordSteps && request("neatshot://record")?.confirmation != nil,
          "a full-screen capture asks first; the self-timer and Record Screen, where the user selects, don't; record is still step recording")

    // A file by its absolute path, ~ for the home folder, as open or CleanShot's open-annotate; no path asks for one.
    let folder = TestEnv.temporary.appendingPathComponent("url-open-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let picture = folder.appendingPathComponent("Linked Picture.png")
    try pngData(testImage(width: 40, height: 30)).write(to: picture)
    let notes = folder.appendingPathComponent("notes.txt")
    try Data("not a picture".utf8).write(to: notes)
    let linked = request("neatshot://open?path=" + encoded(picture.path))
    check(linked?.action == .open(picture.standardizedFileURL) && request("neatshot://open-annotate?filepath=" + encoded(picture.path))?.action == .open(picture.standardizedFileURL)
          && request("neatshot://open?path=~/Pictures/A.png")?.action == .open(URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/A.png").standardizedFileURL)
          && request("neatshot://open")?.action == .open(nil) && request("neatshot://open")?.confirmation == nil,
          "open and open-annotate take a file's path, its case kept; without one the Open panel asks, and that doesn't need a question")
    check(linked?.confirmation?.title == L("Open “%@” in NeatShot?", "Linked Picture.png"), "a link that opens a file asks first, naming the file")
    check(request("neatshot://open?path=" + encoded(notes.path))?.confirmation == nil && request("neatshot://open?path=" + encoded(folder.path))?.confirmation == nil
          && request("neatshot://open?path=/no/such/file.png")?.confirmation == nil && OpenImage.opensLinkedFile(picture) && !OpenImage.opensLinkedFile(folder),
          "a link to something that won't open, a folder or a missing file doesn't ask first")
    NoticeCenter.shared.dismissAll()
    check(AppActions.handle(URL(string: "neatshot://open?path=" + encoded(picture.path))!, settings: settings)
          && NoticeCenter.shared.lastNoticeForTesting?.key == "automation.confirm", "and waits for the answer")
    NoticeCenter.shared.dismissAll()
    let store = TestEnv.store("url-open-\(UUID().uuidString)")
    func opened(_ url: URL) -> [CaptureDocument]? {
        var documents: [CaptureDocument]?
        OpenImage.openLinkedFile(url, store: store, opensEditor: false) { documents = $0 }
        let deadline = Date() + 10
        while documents == nil, Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return documents
    }
    let documents = opened(picture)
    check(documents?.count == 1 && documents?.first?.title == "Linked Picture" && documents?.first.map { store.entry($0.id) != nil } == true,
          "the linked picture becomes a capture in History, named after its file")
    NoticeCenter.shared.dismissAll()
    check(opened(folder.appendingPathComponent("gone.png"))?.isEmpty == true
          && NoticeCenter.shared.lastNoticeForTesting?.message == L("“%@” wasn't found. Check the file's path in the link.", "gone.png"),
          "a file that isn't there is explained")
    check(opened(notes)?.isEmpty == true && NoticeCenter.shared.lastNoticeForTesting?.message == OpenImageError.unreadable("notes.txt").localizedDescription,
          "and so is one that isn't a picture")
    NoticeCenter.shared.dismissAll()

    // The clipboard's picture in the editor (CleanShot's open-from-clipboard): it asks first, as pin-clipboard does.
    let clipboard = request("neatshot://open-from-clipboard")
    check(clipboard?.action == .openClipboard && clipboard?.confirmation?.title == L("Open the clipboard image?")
          && request("enshot://open-from-clipboard")?.action == .openClipboard && request("neatshot://open-from-clipboard?filepath=/a.png") == nil,
          "open-from-clipboard opens the clipboard's picture after asking, and takes no parameters")
    check(AppActions.handle(URL(string: "neatshot://open-from-clipboard")!, settings: settings)
          && NoticeCenter.shared.lastNoticeForTesting?.key == "automation.confirm", "and waits for the answer")
    NoticeCenter.shared.dismissAll()

    // Desktop icons in screenshots (CleanShot's toggle-, hide- and show-desktop-icons): at once, with a notice.
    check(!settings.hidesDesktopIconsInScreenshots, "desktop icons show in screenshots by default")
    check(AppActions.handle(URL(string: "neatshot://toggle-desktop-icons")!, settings: settings) && settings.hidesDesktopIconsInScreenshots
          && Toast.lastMessageForTesting == L("Desktop icons hidden in screenshots"), "toggle-desktop-icons hides them, and says so")
    check(AppActions.handle(URL(string: "neatshot://toggle-desktop-icons")!, settings: settings) && !settings.hidesDesktopIconsInScreenshots
          && Toast.lastMessageForTesting == L("Desktop icons shown in screenshots"), "sent again, it shows them")
    _ = AppActions.handle(URL(string: "neatshot://hide-desktop-icons")!, settings: settings)
    _ = AppActions.handle(URL(string: "neatshot://hide-desktop-icons")!, settings: settings)
    check(settings.hidesDesktopIconsInScreenshots, "hide-desktop-icons hides them however often it's sent")
    // The last notice can be an earlier check's question (dismissAll doesn't forget it): count what's on screen.
    NoticeCenter.shared.dismissAll()
    _ = AppActions.handle(URL(string: "neatshot://show-desktop-icons")!, settings: settings)
    check(!settings.hidesDesktopIconsInScreenshots && NoticeCenter.shared.visibleCountForTesting == 0,
          "show-desktop-icons shows them, without a question")

    // The last capture in the editor: it shows a capture without a selection, so it asks first.
    check(request("neatshot://edit-last-capture")?.action == .editLastCapture && request("neatshot://edit-last-capture")?.confirmation?.title == L("Open your last capture?"),
          "edit-last-capture opens the newest capture, after asking")
    check(AppActions.handle(URL(string: "neatshot://edit-last-capture")!, settings: settings) && NoticeCenter.shared.lastNoticeForTesting?.key == "automation.confirm",
          "and waits for the answer")
    NoticeCenter.shared.dismissAll()
}
