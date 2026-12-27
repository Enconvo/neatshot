import Cocoa

/// The annotation palette: its colors, their contrast and colorblind separation, and what happens to stored colors.
func runPaletteChecks() throws {
    runPaletteColorChecks()
    try runPaletteMigrationChecks()
    try writePaletteSheet()
}

/// The first palette, which the current one replaced.
private let formerPalette = [0xFA5151, 0xFFC300, 0x07C160, 0x10AEFF, 0x6467F0, 0xFFFFFF, 0x191919].map { NSColor(hex: $0) }

private func components(_ color: NSColor) -> [Double] {
    let c = color.usingColorSpace(.sRGB)!
    return [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
}

private func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
private func gamma(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }

/// WCAG contrast ratio.
private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
    func luminance(_ color: NSColor) -> Double {
        let c = components(color).map(linear)
        return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    }
    let la = luminance(a), lb = luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

/// Machado, Oliveira and Fernandes (2009) at full severity, on linear sRGB.
private let protanopia: [[Double]] = [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]]
private let deuteranopia: [[Double]] = [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]]
private let tritanopia: [[Double]] = [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]]

private func simulated(_ linearRGB: [Double], _ matrix: [[Double]]) -> [Double] {
    matrix.map { row in min(1, max(0, zip(row, linearRGB).map(*).reduce(0, +))) }
}

/// CIELAB (D65) of linear sRGB.
private func lab(_ c: [Double]) -> [Double] {
    let x = (0.4124 * c[0] + 0.3576 * c[1] + 0.1805 * c[2]) / 0.95047
    let y = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    let z = (0.0193 * c[0] + 0.1192 * c[1] + 0.9505 * c[2]) / 1.08883
    func f(_ t: Double) -> Double { t > 216 / 24389 ? cbrt(t) : (24389 / 27 * t + 16) / 116 }
    return [116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))]
}

/// The smallest CIELAB distance between two colors as seen with protanopia, deuteranopia or tritanopia.
private func colorblindDistance(_ a: NSColor, _ b: NSColor) -> Double {
    [protanopia, deuteranopia, tritanopia].map { matrix in
        let la = lab(simulated(components(a).map(linear), matrix)), lb = lab(simulated(components(b).map(linear), matrix))
        return sqrt(zip(la, lb).map { ($0 - $1) * ($0 - $1) }.reduce(0, +))
    }.min()!
}

private func runPaletteColorChecks() {
    let hexes = Theme.palette.map { $0.color.hexString }
    check(Theme.palette.map(\.name) == [L("Red"), L("Yellow"), L("Green"), L("Blue"), L("Purple"), L("White"), L("Black")]
          && hexes == ["#F2382C", "#FFCB30", "#14A57A", "#3A8DFF", "#A84FCC", "#FFFFFF", "#1B1D21"],
          "the palette keeps its order with NeatShot's own colors")
    check(Set(hexes).isDisjoint(with: Theme.formerPalette.keys) && Set(Theme.formerPalette.values).isSubset(of: Set(hexes))
          && Theme.formerPalette.count == formerPalette.count - 1,
          "no color of the first palette is left, and each one maps to the color that replaced it")
    let strong = [Theme.annotationRed, Theme.annotationGreen, Theme.annotationBlue, Theme.palette[4].color]
    check(strong.allSatisfy { contrast($0, .white) >= 3 && contrast($0, Theme.ink) >= 3.5 },
          "red, green, blue and purple keep 3:1 behind white outlines and numbers, and stand out on dark shots")
    check(contrast(Theme.annotationYellow, Theme.ink) >= 10 && contrast(Theme.ink, .white) >= 15, "yellow reads on dark shots and black on light ones")
    check(colorblindDistance(Theme.annotationRed, Theme.annotationGreen) >= 20,
          "red and green stay apart with protanopia, deuteranopia and tritanopia")
    check(colorblindDistance(formerPalette[0], formerPalette[2]) < 20, "which the first palette's red and green didn't")

    func block(_ color: NSColor) -> NSColor {
        AnnotationRenderer.textColors(AnnotationItem(tool: .text, color: color, size: .medium, text: "A", textStyle: .block)).text
    }
    check(block(Theme.annotationYellow).hexString == Theme.ink.hexString && strong.allSatisfy { block($0).hexString == "#FFFFFF" },
          "label text is dark on yellow and white on the stronger colors")
}

private func runPaletteMigrationChecks() throws {
    // Annotations store their colors, so projects keep the ones they were drawn with.
    var document = try TestEnv.document(title: "Palette fixture", annotations: [
        AnnotationItem(tool: .rectangle, color: formerPalette[0], size: .medium, startPoint: NSPoint(x: 4, y: 4), endPoint: NSPoint(x: 40, y: 30))
    ])
    document.annotations.append(AnnotationItem(tool: .step, color: formerPalette[2], size: .medium, startPoint: NSPoint(x: 60, y: 20), stepNumber: 1))
    let reopened = try JSONDecoder().decode(CaptureDocument.self, from: JSONEncoder().encode(document))
    check(reopened.annotations.map { $0.color.hexString } == ["#FA5151", "#07C160"], "a project drawn with the first palette keeps its colors")

    var guide = TutorialDocument()
    check(guide.markerColor == Theme.annotationRed.hexString, "new guides mark clicks in the palette's red")
    guide.markerColor = "#FA5151"
    check(try JSONDecoder().decode(TutorialDocument.self, from: JSONEncoder().encode(guide)).markerColor == "#FA5151",
          "a guide keeps the marker color it was made with")

    // The color index setting names a palette entry, whose place is kept.
    let settings = TestEnv.settings
    let chosen = settings.annotationColorIndex
    settings.annotationColorIndex = 2
    check(settings.annotationColor.hexString == Theme.annotationGreen.hexString, "a saved color choice still picks the same entry")
    settings.annotationColorIndex = chosen

    // The click ring color setting stores a hex, so one of the first palette becomes the chip that replaced it.
    check(RecordingOptions().clickColor == Theme.annotationYellow.hexString
          && SettingsWindowController.clickColors.allSatisfy { entry in Theme.palette.contains { $0.color.hexString == entry.hex } },
          "click rings default to the palette's yellow, and their chips are palette colors")
    var options = RecordingOptions()
    let stored = try ["#FFC300", "#fa5151", "#10AEFF", "#123456"].map { saved -> String in
        options.clickColor = saved
        return try JSONDecoder().decode(RecordingOptions.self, from: JSONEncoder().encode(options)).clickColor
    }
    check(stored == ["#FFCB30", "#F2382C", "#3A8DFF", "#123456"], "a saved click color of the first palette becomes its chip, and a custom one stays")
}

/// build/tests/annotation-palette.png: the first and the current palette on light, gray and dark shots, as most people
/// and as people with deuteranopia see them.
private func writePaletteSheet() throws {
    let panels = try [formerPalette, Theme.palette.map(\.color)].map(paletteSample)
    let scale = 2, gutter = 24 * scale, header = 30 * scale
    let width = panels[0].width, height = panels[0].height
    let sheetWidth = 2 * width + 3 * gutter, sheetHeight = 2 * (height + header) + 2 * gutter
    let context = CGContext(data: nil, width: sheetWidth, height: sheetHeight, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor(hex: 0xF2F3F5).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: CGFloat(13 * scale), weight: .semibold),
                                                     .foregroundColor: NSColor(hex: 0x33363D)]
    for (row, colorblind) in [false, true].enumerated() {
        for (column, panel) in panels.enumerated() {
            let x = gutter + column * (width + gutter), y = sheetHeight - (row + 1) * (height + header + gutter)
            context.draw(colorblind ? simulatedImage(panel, deuteranopia) : panel, in: CGRect(x: x, y: y, width: width, height: height))
            let title = (column == 0 ? "First palette" : "NeatShot palette") + (colorblind ? " · deuteranopia (simulated)" : "")
            (title as NSString).draw(at: NSPoint(x: x, y: y + height + 8 * scale), withAttributes: attributes)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let sheet = context.makeImage()!
    try NSBitmapImageRep(cgImage: sheet).representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent("annotation-palette.png"))
    check(sheet.width == sheetWidth && TestRaster(sheet)?.hasVisiblePixels == true, "annotation-palette: the palette sheet is written")
}

/// A rectangle, an arrow and a step in each color on a white, a gray and a dark band, through the export path.
private func paletteSample(_ colors: [NSColor]) throws -> CGImage {
    let slot: CGFloat = 84, band: CGFloat = 92, scale: CGFloat = 2
    let size = NSSize(width: slot * CGFloat(colors.count), height: band * 3)
    let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let backgrounds = [NSColor(hex: 0x1C1C1E), NSColor(hex: 0x8E9196), NSColor.white]
    for (index, background) in backgrounds.enumerated() {
        context.setFillColor(background.cgColor)
        context.fill(CGRect(x: 0, y: CGFloat(index) * band * scale, width: size.width * scale, height: band * scale))
    }
    var items: [AnnotationItem] = []
    for index in 0..<3 {
        let y = CGFloat(index) * band
        for (column, color) in colors.enumerated() {
            let x = CGFloat(column) * slot
            items.append(AnnotationItem(tool: .rectangle, color: color, size: .medium,
                                        startPoint: NSPoint(x: x + 10, y: y + 48), endPoint: NSPoint(x: x + 74, y: y + 82)))
            items.append(AnnotationItem(tool: .arrow, color: color, size: .medium,
                                        startPoint: NSPoint(x: x + 44, y: y + 12), endPoint: NSPoint(x: x + 74, y: y + 38)))
            items.append(AnnotationItem(tool: .step, color: color, size: .medium, startPoint: NSPoint(x: x + 24, y: y + 24), stepNumber: column + 1))
        }
    }
    var document = try CaptureDocument(image: context.makeImage()!, logicalSize: size, title: "Palette sample")
    document.annotations = items
    return try document.annotatedCGImage()
}

/// `image` as seen through `matrix`.
private func simulatedImage(_ image: CGImage, _ matrix: [[Double]]) -> CGImage {
    let width = image.width, height = image.height
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = context.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
    // 256 entries are enough for each channel's way into linear light.
    let table = (0..<256).map { linear(Double($0) / 255) }
    for offset in stride(from: 0, to: width * height * 4, by: 4) {
        let seen = simulated([table[Int(pixels[offset])], table[Int(pixels[offset + 1])], table[Int(pixels[offset + 2])]], matrix)
        for channel in 0..<3 { pixels[offset + channel] = UInt8((gamma(seen[channel]) * 255).rounded()) }
    }
    return context.makeImage()!
}
