import Cocoa
import ApplicationServices

/// The sizes a picked window can be given before it is recorded, so the video comes out 16:9 at a size exports
/// scale cleanly: the window's frame, title bar included, in points (on a Retina display, 1280 × 720 records
/// 2560 × 1440). Set through Accessibility, which macOS 27 lists as Device Control and Data Access.
enum RecordingWindowSize {
    static let presets: [CGSize] = [CGSize(width: 1280, height: 720), CGSize(width: 1920, height: 1080)]

    enum Failure: Error, Equatable {
        /// NeatShot isn't allowed to control other apps' windows.
        case notAllowed
        /// The window is gone, or its app doesn't list it.
        case notFound
        /// The app keeps the window at its size.
        case fixedSize
        /// Larger than the screen leaves room for.
        case tooLarge
    }

    /// Whether windows can be resized: the switch is on.
    static var isAllowed: () -> Bool = { AXIsProcessTrusted() }
    /// Resizes window `id` to `size` within `visible` (global AppKit coordinates): the frame it has now, which may
    /// be a little off `size` where the app rounds it (Terminal keeps whole rows and columns). Checks replace it.
    static var resize: (_ id: CGWindowID, _ size: CGSize, _ visible: CGRect) -> Result<CGRect, Failure> = { id, size, visible in
        resizeWithAccessibility(id, to: size, within: visible)
    }

    /// Where a window with `frame` goes at `size`: its top-left corner stays where it is, moved as little as it takes
    /// for the window to lie within `visible` (the screen without the menu bar and the Dock). Nil when it can't.
    static func frame(_ frame: CGRect, resizedTo size: CGSize, in visible: CGRect) -> CGRect? {
        guard size.width <= visible.width + 0.5, size.height <= visible.height + 0.5 else { return nil }
        var resized = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        resized.origin.x = max(visible.minX, min(resized.minX, visible.maxX - size.width))
        resized.origin.y = max(visible.minY, min(resized.minY, visible.maxY - size.height))
        return resized
    }

    /// Whether `frame` is `size`, give or take the rounding of points.
    static func matches(_ frame: CGRect, _ size: CGSize) -> Bool {
        abs(frame.width - size.width) < 1 && abs(frame.height - size.height) < 1
    }

    // MARK: Accessibility

    private static func resizeWithAccessibility(_ id: CGWindowID, to size: CGSize, within visible: CGRect) -> Result<CGRect, Failure> {
        guard isAllowed() else { return .failure(.notAllowed) }
        guard let (_, quartz) = listed(id) else { return .failure(.notFound) }
        guard let wanted = frame(ScreenGeometry.flipped(quartz, primaryHeight: ScreenGeometry.primaryHeight), resizedTo: size, in: visible) else {
            return .failure(.tooLarge)
        }
        return setFrame(id, wanted)
    }

    /// Gives window `id` `frame` (global AppKit coordinates) through Accessibility: the frame it has now.
    static func setFrame(_ id: CGWindowID, _ frame: CGRect) -> Result<CGRect, Failure> {
        guard isAllowed() else { return .failure(.notAllowed) }
        guard let (pid, quartz) = listed(id) else { return .failure(.notFound) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let element = window(of: app, at: quartz) else { return .failure(.notFound) }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success, settable.boolValue else {
            return .failure(.fixedSize)
        }
        let primary = ScreenGeometry.primaryHeight
        let target = ScreenGeometry.flipped(frame, primaryHeight: primary)
        // Moved first, so the app doesn't cut the new size down to the room left below it; again in case it moved it.
        set(element, kAXPositionAttribute, target.origin)
        set(element, kAXSizeAttribute, target.size)
        set(element, kAXPositionAttribute, target.origin)
        guard let now = self.frame(of: element) else { return .failure(.notFound) }
        if matches(now, quartz.size), !matches(now, frame.size) { return .failure(.fixedSize) }
        return .success(ScreenGeometry.flipped(now, primaryHeight: primary))
    }

    /// Window `id`'s app and frame (global, top-left origin) as the window server lists it.
    private static func listed(_ id: CGWindowID) -> (pid: pid_t, frame: CGRect)? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?
                .first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }),
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let quartz = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
        return (pid, quartz)
    }

    /// The app's window at `quartz` (global, top-left origin), as CGWindowList and Accessibility both give it.
    private static func window(of app: AXUIElement, at quartz: CGRect) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { window in
            guard let found = frame(of: window) else { return false }
            return abs(found.minX - quartz.minX) < 1 && abs(found.minY - quartz.minY) < 1 && matches(found, quartz.size)
        }
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var position = CGPoint.zero, size = CGSize.zero
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success, let point = value,
              CFGetTypeID(point) == AXValueGetTypeID(), AXValueGetValue(point as! AXValue, .cgPoint, &position) else { return nil }
        value = nil
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success, let extent = value,
              CFGetTypeID(extent) == AXValueGetTypeID(), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func set(_ window: AXUIElement, _ attribute: String, _ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window, attribute as CFString, value) }
    }

    private static func set(_ window: AXUIElement, _ attribute: String, _ size: CGSize) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, attribute as CFString, value) }
    }
}
