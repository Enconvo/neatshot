import Cocoa

/// The eyedropper: a color picked from anywhere on screen with the system's loupe. The checks swap `show` for one
/// that answers at once.
enum ScreenColorSampler {
    /// Shows the loupe and hands back the color clicked, in sRGB, on the main thread; nil when Esc dismissed it.
    static var show: (@escaping (NSColor?) -> Void) -> Void = { done in
        let sampler = NSColorSampler()
        active = sampler
        sampler.show { color in
            let finish = {
                active = nil
                done(color.map { $0.usingColorSpace(.sRGB) ?? $0 })
            }
            if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
        }
    }
    /// The loupe showing, kept until it answers.
    private static var active: NSColorSampler?
}

extension AppSettings {
    /// Pins `hex` beside the recents, or unpins it when it is pinned. Past `maxFavoriteColors` nothing more is pinned.
    func toggleFavoriteColor(_ hex: String) {
        var favorites = favoriteColors
        if favorites.contains(hex) {
            favorites.removeAll { $0 == hex }
        } else if favorites.count < Self.maxFavoriteColors {
            favorites.append(hex)
        }
        favoriteColors = favorites
    }
}
