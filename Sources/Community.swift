import AppKit

/// NeatShot's Discord server, opened from the app menu, the menu bar menu and Settings › General.
enum Community {
    /// A permanent invite, so it stays the same in every version of the app.
    static let discord = URL(string: "https://discord.gg/7dHQNgUmgc")!

    /// Opens the invite in the browser or the Discord app. Tests replace it, so nothing opens.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    static func showDiscord() { open(discord) }

    /// "Join Discord" for the app menu and the menu bar menu; no ellipsis, since it only opens a link.
    static func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: L("Join Discord"), action: #selector(MenuTarget.showFromMenu(_:)), keyEquivalent: "")
        item.target = MenuTarget.shared
        item.setAccessibilityIdentifier("menu.discord")
        return item
    }

    private final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @objc func showFromMenu(_ sender: Any?) { Community.showDiscord() }
    }
}
