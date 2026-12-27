import Cocoa

func runImageServicesChecks() throws {
    let provider = ImageServices()
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("NeatShotTests-services-" + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }
    let first = TestEnv.temporary.appendingPathComponent("service-first.png")
    let second = TestEnv.temporary.appendingPathComponent("service-second.png")
    try pngData(testImage(width: 80, height: 50)).write(to: first)
    try pngData(testImage(width: 90, height: 60)).write(to: second)
    pasteboard.clearContents()
    pasteboard.writeObjects([first as NSURL, second as NSURL])
    var opened: [URL] = [], pinned: [CaptureDocument] = [], copied: String?, failure: Error?
    provider.annotate = { opened = $0 }
    provider.pin = { pinned.append($0) }
    provider.recognize = { "Image \($0.width)" }
    provider.writeText = { copied = $0 }
    provider.copied = { _ in }
    provider.showError = { failure = $0 }
    var message: NSString?
    provider.processImages(pasteboard, userData: "annotate", error: &message)
    check(message == nil && opened == [first, second], "the registered Services selector annotates only its selected files in order")
    provider.processImages(pasteboard, userData: "pin", error: &message)
    var deadline = Date(timeIntervalSinceNow: 10)
    while pinned.count < 2 && failure == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(message == nil && failure == nil && pinned.map(\.title) == ["service-first", "service-second"],
          "the pin Service decodes and delivers each selected image without creating History entries")
    provider.processImages(pasteboard, userData: "copyText", error: &message)
    deadline = Date(timeIntervalSinceNow: 10)
    while copied == nil && failure == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(message == nil && failure == nil && copied == "Image 80\n\nImage 90", "Copy Text combines the selected images' text in file order")
    provider.processImages(pasteboard, userData: "unknown", error: &message)
    check(message != nil, "unknown Service actions return an error to macOS")
    message = nil
    pasteboard.clearContents()
    provider.processImages(pasteboard, userData: "annotate", error: &message)
    check(message != nil, "an empty Services pasteboard never falls back to a user's unrelated clipboard image")
    let text = TestEnv.temporary.appendingPathComponent("service-text.txt")
    try Data("not an image".utf8).write(to: text)
    message = nil; pasteboard.clearContents(); pasteboard.writeObjects([first as NSURL, text as NSURL])
    provider.processImages(pasteboard, userData: "annotate", error: &message)
    check(message != nil && opened == [first, second], "a mixed non-image selection is rejected instead of silently dropping files")

    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: TestEnv.projectDirectory.appendingPathComponent("Resources/Info.plist")), format: nil) as! [String: Any]
    let services = info["NSServices"] as? [[String: Any]] ?? []
    check(services.count == 3 && services.allSatisfy { $0["NSMessage"] as? String == "processImages" && $0["NSRequiredContext"] is [String: Any]
          && $0["NSSendFileTypes"] as? [String] == ["public.image"] }, "the bundle advertises all three Finder Services with image-file eligibility")
}
