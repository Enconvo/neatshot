import Cocoa

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// Parses "#RRGGBB" or "RRGGBB".
    convenience init?(hexString: String) {
        let digits = hexString.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(hex: value)
    }

    /// "#RRGGBB" in sRGB.
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? .black
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    /// A color that resolves for the light or dark appearance it is drawn in. With Increase Contrast on,
    /// the high-contrast colors are used when given (borders and dividers).
    static func dynamic(light: NSColor, dark: NSColor, highContrastLight: NSColor? = nil, highContrastDark: NSColor? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
            if let highContrast = isDark ? highContrastDark : highContrastLight, Theme.increasesContrast(appearance) { return highContrast }
            return isDark ? dark : light
        }
    }

    /// Relative luminance used to pick readable text on a filled color.
    var perceivedBrightness: CGFloat {
        let c = usingColorSpace(.sRGB) ?? .black
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
    }
}

/// Design tokens from the NeatShot design system. Window content uses system
/// semantic colors plus these accents so it follows light and dark mode; HUD
/// surfaces (capture overlay, floating panels) are always dark.
enum Theme {
    // MARK: Brand
    /// The NeatShot blue of the icon and neatshot.app: marks, selection, focus and primary button fills.
    /// Never body text on light backgrounds.
    static let brand = NSColor(hex: 0x1F5BFF)
    /// A primary button under the pointer: lighter, and still 4.5:1 behind white text.
    static let brandHover = NSColor(hex: 0x2A67FF)
    static let brandPressed = NSColor(hex: 0x1446D1)
    /// Text drawn on a brand fill (5.3:1 on `brand`, 4.7:1 on `brandHover`, 7.4:1 on `brandPressed`).
    static let onBrand = NSColor.white
    /// Blue text and links (4.5:1 on window backgrounds).
    static let brandText = NSColor.dynamic(light: NSColor(hex: 0x1446D1), dark: NSColor(hex: 0x9BBAFF))
    static let brandTint = NSColor.dynamic(light: NSColor(hex: 0xE8EEFF), dark: NSColor(hex: 0x18244A))
    /// Rings, outlines, underlines and bars on window surfaces: `brand`, lighter in dark mode so it keeps 3:1
    /// against dark cards (the deep blue fill, kept for white labels, has only about 2.4:1 there).
    static let brandMark = NSColor.dynamic(light: NSColor(hex: 0x1F5BFF), dark: NSColor(hex: 0x6F9BFF))

    // MARK: Window surfaces
    static let sidebar = NSColor.dynamic(light: NSColor(hex: 0xF4F4F4), dark: NSColor(hex: 0x272727))
    static let canvas = NSColor.dynamic(light: NSColor(hex: 0xEBEBEB), dark: NSColor(hex: 0x1D1D1D))
    static let card = NSColor.dynamic(light: .white, dark: NSColor(hex: 0x2C2C2C))
    static let cardHover = NSColor.dynamic(light: NSColor(hex: 0xF7F7F7), dark: NSColor(hex: 0x343434))
    // Borders: with Increase Contrast they reach 3:1 against every window surface.
    static let line = NSColor.dynamic(light: NSColor(hex: 0xE4E4E4), dark: NSColor(hex: 0x3D3D3D),
                                      highContrastLight: NSColor(hex: 0x848484), highContrastDark: NSColor(hex: 0x818181))
    static let strongLine = NSColor.dynamic(light: NSColor(hex: 0xD1D1D1), dark: NSColor(hex: 0x4E4E4E),
                                            highContrastLight: NSColor(hex: 0x737373), highContrastDark: NSColor(hex: 0x9F9F9F))
    static let fill = NSColor.dynamic(light: NSColor(hex: 0xF0F0F0), dark: NSColor(hex: 0x353535))
    /// The line between rows of a grouped card: as light as `fill`, as strong as `line` with Increase Contrast.
    static let divider = NSColor.dynamic(light: NSColor(hex: 0xF0F0F0), dark: NSColor(hex: 0x353535),
                                         highContrastLight: NSColor(hex: 0x848484), highContrastDark: NSColor(hex: 0x818181))
    static let text = NSColor.labelColor
    static let secondaryText = NSColor.dynamic(light: NSColor(hex: 0x505050), dark: NSColor(hex: 0xBDBDBD))
    static let tertiaryText = NSColor.dynamic(light: NSColor(hex: 0x696969), dark: NSColor(hex: 0x9F9F9F))

    // MARK: Main window and Settings
    // The cooler greys of the main window and Settings design (Home, History, Tutorials, Pins, Settings).
    static let windowBackground = NSColor.dynamic(light: NSColor(hex: 0xF7F8FA), dark: NSColor(hex: 0x15171C))
    static let windowSidebar = NSColor.dynamic(light: NSColor(hex: 0xEFF1F5), dark: NSColor(hex: 0x1B1E24))
    /// Cards, grouped lists and search fields on `windowBackground`.
    static let surface = NSColor.dynamic(light: .white, dark: NSColor(hex: 0x21252C))
    static let surfaceHover = NSColor.dynamic(light: NSColor(hex: 0xF5F6F9), dark: NSColor(hex: 0x272B33))
    static let surfaceLine = NSColor.dynamic(light: NSColor(hex: 0xE3E6EC), dark: NSColor(hex: 0x2E333C),
                                             highContrastLight: NSColor(hex: 0x7F8590), highContrastDark: NSColor(hex: 0x7D8491))
    /// Secondary text on these surfaces (5.3:1 or more on all of them, light and dark).
    static let mutedText = NSColor.dynamic(light: NSColor(hex: 0x5B6170), dark: NSColor(hex: 0xA6ADBA))
    /// Behind shortcut keys and segmented controls.
    static let keyFill = NSColor.dynamic(light: NSColor(hex: 0xF0F2F5), dark: NSColor(hex: 0x2C313A))
    /// Behind the icon of a list row.
    static let tileFill = NSColor.dynamic(light: NSColor(hex: 0xF1F3F6), dark: NSColor(hex: 0x2A2F38))
    /// The soft shadow under a brand-filled card.
    static let brandGlow = NSColor.dynamic(light: NSColor(hex: 0x1F5BFF, alpha: 0.22), dark: NSColor(hex: 0x1F5BFF, alpha: 0.28))
    /// Recording: the fill behind white labels (4.7:1), the mark on `recordTint`, and the tint.
    static let recordFill = NSColor(hex: 0xD93036)
    static let recordMark = NSColor.dynamic(light: NSColor(hex: 0xD93036), dark: NSColor(hex: 0xE5484D))
    static let recordTint = NSColor.dynamic(light: NSColor(hex: 0xFDEBEC), dark: NSColor(hex: 0x3A1D20))
    /// "Ready" and "needs attention" cards, e.g. the sidebar's permission card.
    static let readyMark = NSColor.dynamic(light: NSColor(hex: 0x189449), dark: NSColor(hex: 0x4CC27A))
    static let readyTint = NSColor.dynamic(light: NSColor(hex: 0xE3F4EA), dark: NSColor(hex: 0x183526))
    static let attentionMark = NSColor.dynamic(light: NSColor(hex: 0xB86E00), dark: NSColor(hex: 0xF2B04A))
    static let attentionTint = NSColor.dynamic(light: NSColor(hex: 0xFFF6E8), dark: NSColor(hex: 0x2B2417))
    static let attentionLine = NSColor.dynamic(light: NSColor(hex: 0xF3DDB8), dark: NSColor(hex: 0x4A3B1E),
                                               highContrastLight: NSColor(hex: 0x8A5300), highContrastDark: NSColor(hex: 0xB98A3C))

    // MARK: Status
    static let infoText = NSColor.dynamic(light: NSColor(hex: 0x1D4E9E), dark: NSColor(hex: 0x8DB4F5))
    static let infoTint = NSColor.dynamic(light: NSColor(hex: 0xE8EFFB), dark: NSColor(hex: 0x1A2A44))
    static let warningText = NSColor.dynamic(light: NSColor(hex: 0x8A4300), dark: NSColor(hex: 0xF2B26B))
    static let warningTint = NSColor.dynamic(light: NSColor(hex: 0xFBF0E2), dark: NSColor(hex: 0x3D2C17))
    static let successText = NSColor.dynamic(light: NSColor(hex: 0x04773B), dark: NSColor(hex: 0x6BD9A0))
    static let successTint = NSColor.dynamic(light: NSColor(hex: 0xE4F5EB), dark: NSColor(hex: 0x15301F))
    /// Status dots and marks that mean "on" or "done" (3:1 on white and on dark cards); never the accent.
    static let success = NSColor(hex: 0x189449)
    static let dangerText = NSColor.dynamic(light: NSColor(hex: 0xA61F1F), dark: NSColor(hex: 0xF28B8B))
    static let dangerTint = NSColor.dynamic(light: NSColor(hex: 0xFCE9E9), dark: NSColor(hex: 0x3D1A1A))
    static let dangerFill = NSColor(hex: 0xC62828)
    static let recording = NSColor(hex: 0xFF5A5A)

    // MARK: HUD (always dark)
    static let hudBackground = hudSurface(0x212121, alpha: 0.96)
    static let hudHover = NSColor(hex: 0x2F2F2F)
    static let hudSelected = NSColor(hex: 0x3D3D3D)
    static let hudBorder = NSColor.dynamic(light: NSColor(white: 1, alpha: 0.12), dark: NSColor(white: 1, alpha: 0.12),
                                           highContrastLight: NSColor(white: 1, alpha: 0.45), highContrastDark: NSColor(white: 1, alpha: 0.45))
    static let hudDivider = NSColor(hex: 0x3D3D3D)
    static let hudText = NSColor(hex: 0xF3F3F3)
    static let hudSecondaryText = NSColor(hex: 0xB3B3B3)
    static let hudWarningText = NSColor(hex: 0xFFC47A)
    static let hudWarningTint = NSColor(hex: 0x3D2C17)
    static let hudSuccessText = NSColor(hex: 0x7CE0A8)
    /// The brand on HUD surfaces, for chosen tools, icons and text (4.5:1 on `hudSelected`).
    static let hudBrand = NSColor(hex: 0x8AAEFF)
    /// The brand tint on HUD surfaces, behind `hudBrand`.
    static let hudBrandTint = NSColor(hex: 0x1C2A52)
    static let mask = NSColor(white: 0, alpha: 0.45)
    static let desktop = NSColor(hex: 0xAEBDB6)

    // MARK: Annotation palette
    // Red #F2382C, Yellow #FFCB30, Green #14A57A, Blue #3A8DFF, Purple #A84FCC, White #FFFFFF, Black #1B1D21.
    // Red, green, blue and purple keep 3:1 or more behind white (outlines, step numbers) and against black, so they
    // read on light and dark shots. The green leans blue so red and green stay apart (ΔE2000 19 or more) with
    // protanopia, deuteranopia and tritanopia.
    static let annotationRed = NSColor(hex: 0xF2382C)
    static let annotationYellow = NSColor(hex: 0xFFCB30)
    static let annotationGreen = NSColor(hex: 0x14A57A)
    static let annotationBlue = NSColor(hex: 0x3A8DFF)
    /// The palette's black, and dark text on light annotation fills.
    static let ink = NSColor(hex: 0x1B1D21)
    // The order is stored (AnnotationColor), so new colors go at the end.
    static let palette: [(name: String, color: NSColor)] = [
        (L("Red"), annotationRed), (L("Yellow"), annotationYellow), (L("Green"), annotationGreen),
        (L("Blue"), annotationBlue), (L("Purple"), NSColor(hex: 0xA84FCC)), (L("White"), NSColor(hex: 0xFFFFFF)),
        (L("Black"), ink)
    ]
    /// The palette's first colors by the ones that replaced them, so a setting that chose one keeps its entry.
    /// Documents keep the colors they were drawn with.
    static let formerPalette = ["#FA5151": "#F2382C", "#FFC300": "#FFCB30", "#07C160": "#14A57A", "#10AEFF": "#3A8DFF",
                                "#6467F0": "#A84FCC", "#191919": "#1B1D21"]
    /// `hex` ("#RRGGBB"), or the color that replaced it in the palette.
    static func currentPaletteHex(_ hex: String) -> String { formerPalette[hex.uppercased()] ?? hex }

    // MARK: Type
    // Every system font the app draws with comes from here, from any thread. AppKit isn't safe making system fonts on
    // two threads at once: monospaced ones in different sizes, made together, throw "attempt to insert nil object" from
    // CoreText (every NeatShot crash from 10-24 to 10-27: the loupe made its fonts on each mouse move while a background
    // render made its own). One lock makes them one at a time, and each is kept, so after its first use it's never made
    // again.
    private enum FontKind { case system, mono, digits }
    private struct FontKey: Hashable { let kind: FontKind; let size: CGFloat; let weight: CGFloat }
    private static let fontLock = NSLock()
    private static var fonts: [FontKey: NSFont] = [:]
    /// Sizes that change with content (a text annotation's size, an export's scale) are kept too, up to this many.
    private static let keptFontLimit = 512

    private static func font(_ kind: FontKind, _ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let key = FontKey(kind: kind, size: size, weight: weight.rawValue)
        return fontLock.withLock {
            if let font = fonts[key] { return font }
            let font: NSFont
            switch kind {
            case .system: font = .systemFont(ofSize: size, weight: weight)
            case .mono: font = .monospacedSystemFont(ofSize: size, weight: weight)
            case .digits: font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
            }
            if fonts.count < keptFontLimit { fonts[key] = font }
            return font
        }
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { font(.system, size, weight) }
    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { font(.mono, size, weight) }
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { font(.digits, size, weight) }

    // MARK: Metrics
    static let radiusSmall: CGFloat = 6
    static let radius: CGFloat = 8
    static let radiusLarge: CGFloat = 12
    static let hudRadius: CGFloat = 14

    // MARK: Accessibility
    #if DEBUG
    /// Lets tests resolve the Increase Contrast colors, which no `NSAppearance(named:)` produces.
    static var increaseContrastForTesting: Bool?
    #endif

    #if DEBUG
    /// Lets tests resolve the Reduce Transparency colors.
    static var reduceTransparencyForTesting: Bool?
    #endif

    /// Whether the user turned on Reduce Transparency (System Settings › Accessibility › Display).
    static var reducesTransparency: Bool {
        #if DEBUG
        if let reduceTransparencyForTesting { return reduceTransparencyForTesting }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// A HUD surface that lets a little of the screen through, and none with Reduce Transparency.
    /// Resolved when drawn, so a HUD follows the setting without being rebuilt.
    static func hudSurface(_ hex: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { _ in NSColor(hex: hex, alpha: reducesTransparency ? 1 : alpha) }
    }

    /// Whether the user turned on Increase Contrast (System Settings › Accessibility › Display).
    static func increasesContrast(_ appearance: NSAppearance? = nil) -> Bool {
        #if DEBUG
        if let increaseContrastForTesting { return increaseContrastForTesting }
        #endif
        if let match = appearance?.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]),
           match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua { return true }
        // HUDs force a dark appearance, which may not carry the setting.
        return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
}

/// Non-essential animation (fades of toasts, notices and HUD cards, flashes) is left out while the user
/// has Reduce Motion on: things then appear and disappear at once.
enum Motion {
    #if DEBUG
    static var reduceForTesting: Bool?
    #endif

    static var isReduced: Bool {
        #if DEBUG
        if let reduceForTesting { return reduceForTesting }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
