import Cocoa

/// System fonts come only from Theme, which makes them one at a time and keeps them. AppKit making monospaced system
/// fonts on two threads at once throws "attempt to insert nil object" from CoreText: every NeatShot crash from 10-24
/// to 10-27 (the loupe made its fonts on each mouse move while a background render made its own).
func runFontChecks() throws {
    try runFontSourceChecks()
    runFontIdentityChecks()
    runFontThreadChecks()
}

/// No file but Theme makes a system font itself. RuntimeE2E only measures text the app laid out.
private func runFontSourceChecks() throws {
    let directories = ["Sources", "Packages/NeatShotKit/Sources/NeatShotKit"].map(TestEnv.projectDirectory.appendingPathComponent)
    let calls = ["systemFont(ofSize", "monospacedSystemFont(ofSize", "monospacedDigitSystemFont(ofSize", "boldSystemFont(ofSize"]
    var offenders: [String] = []
    let files = try directories.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
    for url in files where url.pathExtension == "swift" {
        guard !["Theme.swift", "RuntimeE2E.swift"].contains(url.lastPathComponent) else { continue }
        let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        for (index, line) in lines.enumerated() where calls.contains(where: line.contains) {
            offenders.append("\(url.lastPathComponent):\(index + 1)")
        }
    }
    check(offenders.isEmpty, "system fonts are made only through Theme (found: \(offenders.joined(separator: ", ")))")
}

private func runFontIdentityChecks() {
    check(Theme.mono(12, .bold) === Theme.mono(12, .bold), "Theme keeps a font: the same size and weight give the same font")
    check(Theme.font(11) === Theme.font(11, .regular) && Theme.digits(13, .semibold) === Theme.digits(13, .semibold),
          "Theme keeps system and digit fonts")
    check(Theme.mono(12) !== Theme.mono(12, .bold) && Theme.mono(12) !== Theme.font(12) && Theme.mono(12) !== Theme.mono(13),
          "Theme tells fonts apart by kind, size and weight")
    check(Theme.mono(12, .bold).pointSize == 12 && Theme.digits(9.5).pointSize == 9.5, "a kept font has the size asked for")
}

/// Four threads ask for monospaced and system fonts in many sizes and lay text out with them, while the main thread
/// draws, for 3 s. Made directly, two such threads crashed every 25 s probe run on the mini (10-27); through Theme's
/// one lock, none did. A crash here ends the test run.
private func runFontThreadChecks() {
    let deadline = Date().addingTimeInterval(3)
    let group = DispatchGroup()
    let lines = NSLock()
    var laidOut = 0
    for thread in 0..<4 {
        group.enter()
        Thread.detachNewThread {
            var n = 0
            let weights: [NSFont.Weight] = [.regular, .medium, .semibold, .bold]
            while Date() < deadline {
                autoreleasepool {
                    let size = 6 + CGFloat((n * 7 + thread * 13) % 120) / 4
                    let font = n % 3 == 0 ? Theme.mono(size, weights[n % 4]) : n % 3 == 1 ? Theme.font(size, weights[n % 4]) : Theme.digits(size, weights[n % 4])
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Size \(n) 文字 ⇧", attributes: [.font: font]))
                    _ = CTLineGetTypographicBounds(line, nil, nil, nil)
                    n += 1
                }
            }
            lines.withLock { laidOut += n }
            group.leave()
        }
    }
    let image = NSImage(size: NSSize(width: 220, height: 40), flipped: false) { _ in
        var drawn = 0
        while Date() < deadline {
            autoreleasepool {
                (String(format: "#%02X%02X%02X", drawn % 256, 3, 9) as NSString)
                    .draw(at: NSPoint(x: 8, y: 12), withAttributes: [.font: Theme.mono(12, .bold), .foregroundColor: NSColor.white])
                drawn += 1
            }
        }
        return true
    }
    _ = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    group.wait()
    check(laidOut > 1000, "fonts from Theme on four threads at once, with the main thread drawing, lay out text without crashing")
}
