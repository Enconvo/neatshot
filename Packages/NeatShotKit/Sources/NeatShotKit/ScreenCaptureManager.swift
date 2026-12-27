import Cocoa
import CoreImage
import ScreenCaptureKit

/// Display geometry. AppKit's global coordinates start at the bottom-left corner of the primary display (the one at
/// (0, 0), with the menu bar in the Displays arrangement) with y up; Quartz's start at its top-left corner with y down.
/// Other displays can sit at negative coordinates in both.
enum ScreenGeometry {
    /// The height of the display at (0, 0), which both coordinate systems share.
    static func primaryHeight(_ frames: [NSRect]) -> CGFloat {
        (frames.first { $0.origin == .zero } ?? frames.first)?.height ?? 0
    }
    static var primaryHeight: CGFloat { primaryHeight(NSScreen.screens.map(\.frame)) }

    /// A global rectangle in the other coordinate system (Quartz ↔ AppKit; the conversion is its own inverse).
    static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    static func flipped(_ point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// The display under a pointer location (AppKit). On a display's top row the pointer reports y == maxY, which
    /// `NSRect.contains` leaves out, or gives to a display arranged above.
    static func displayIndex(containing point: NSPoint, in frames: [NSRect]) -> Int? {
        frames.firstIndex { NSMouseInRect(point, $0, false) }
    }

    /// The pixels of a capture of a display (`pixelWidth` × `pixelHeight`, top row first) under `rect`, in points from
    /// the display's bottom-left corner. Edges already on the pixel grid stay put, so a region always crops to the same size.
    static func pixelRect(of rect: NSRect, displaySize: NSSize, pixelWidth: Int, pixelHeight: Int) -> CGRect? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let sx = CGFloat(pixelWidth) / displaySize.width, sy = CGFloat(pixelHeight) / displaySize.height
        let x0 = floor(rect.minX * sx + 0.01), x1 = ceil(rect.maxX * sx - 0.01)
        let y0 = floor((displaySize.height - rect.maxY) * sy + 0.01), y1 = ceil((displaySize.height - rect.minY) * sy - 0.01)
        let pixels = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        return pixels.isNull || pixels.width < 1 || pixels.height < 1 ? nil : pixels
    }

    static func crop(_ image: CGImage, to rect: NSRect, displaySize: NSSize) -> CGImage? {
        pixelRect(of: rect, displaySize: displaySize, pixelWidth: image.width, pixelHeight: image.height).flatMap { image.cropping(to: $0) }
    }
}

/// What of NeatShot's own appears in its captures. Its interface never does: the capture overlay, the scrolling capture
/// mask and HUD, the recorder HUD, click ripples and step cards, toasts, notices, the quick-capture panel, pin toolbars,
/// the menu bar item, and its regular windows (a capture started from the Library doesn't show the Library).
/// Pinned images stay: they're content the user put on screen, as in CleanShot.
///
/// `screencapture`, the fallback when ScreenCaptureKit fails, can't leave windows out. Hiding NeatShot's windows while it
/// runs (alpha 0) isn't reliable: nothing reports when the window server has composited the change, toasts and notices
/// animate their own alpha meanwhile, a notice can open mid-capture, and the windows would blink for the 0.2–0.5 s
/// `screencapture` takes. So the fallback is used only when it can't show NeatShot's interface: when none of its windows
/// but pins (and the menu bar item, which sits among the other menu bar items) is visible on that display, checked
/// before and after it runs. Otherwise the capture fails with `ScreenCaptureFailure.ownWindowsOnScreen`, which callers
/// explain to the user.
/// ScreenCaptureKit's list of displays, applications and windows takes 25–30 ms to read, a fifth of the time from the
/// capture shortcut to the overlay. Display captures only need the displays, NeatShot as an application (which the filter
/// leaves out, new windows included) and the pins kept in the capture, so the list read after one capture serves the
/// next. Thread-safe.
enum ShareableContentCache {
    private static let lock = NSLock()
    private static var cached: SCShareableContent?
    private static var observer: NSObjectProtocol?

    /// A list that shows `displayID`, NeatShot as an application and every window in `kept`: the cached one when it does
    /// (and `allowsCached`), else a new one. `completion` runs on ScreenCaptureKit's queue; its flag tells a cached list.
    static func content(listing displayID: CGDirectDisplayID, kept: Set<CGWindowID>, allowsCached: Bool = true,
                        completion: @escaping (SCShareableContent?, Bool) -> Void) {
        lock.lock(); let current = cached; lock.unlock()
        if allowsCached, let current, isUsable(current, displayID: displayID, kept: kept) {
            completion(current, true)
            return
        }
        refresh { completion($0, false) }
    }

    static func isUsable(_ content: SCShareableContent, displayID: CGDirectDisplayID, kept: Set<CGWindowID>) -> Bool {
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.displays.contains { $0.displayID == displayID }
            && content.applications.contains { $0.processID == pid }
            && kept.isSubset(of: Set(content.windows.map(\.windowID)))
    }

    /// Reads the list again and keeps it. NeatShot is listed as an application only while it has windows in the list,
    /// and a menu bar app often has none on screen (at launch, or when a capture ended before its overlay reached the
    /// screen): then off-screen windows are listed too, so the next capture doesn't read the list again. Only then:
    /// captures filtered with that longer list take about 10 ms longer.
    static func refresh(_ completion: ((SCShareableContent?) -> Void)? = nil) {
        let pid = ProcessInfo.processInfo.processIdentifier
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            func keep(_ content: SCShareableContent?) {
                lock.lock(); cached = content; lock.unlock()
                completion?(content)
            }
            guard let content, !content.applications.contains(where: { $0.processID == pid }) else { keep(content); return }
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { all, _ in keep(all ?? content) }
        }
    }

    static func invalidate() {
        lock.lock(); cached = nil; lock.unlock()
    }

    #if DEBUG
    /// Off, every window capture reads the list again, as it used to: RuntimeE2E's latency run times both.
    static var servesWindowCaptures = true
    #else
    static let servesWindowCaptures = true
    #endif

    /// The window `windowID` from the kept list while the window server still has it on screen at the size listed there
    /// (`size`, its bounds now): the list read after the overlay's screen capture serves the window clicked in it too.
    /// Else the list is read again. `completion` runs at once or on ScreenCaptureKit's queue; its flag tells the kept list.
    static func window(_ windowID: CGWindowID, onScreenAt size: CGSize?, completion: @escaping (SCWindow?, Bool) -> Void) {
        lock.lock(); let current = cached; lock.unlock()
        if servesWindowCaptures, let window = current?.windows.first(where: { $0.windowID == windowID }), isCurrent(listed: window.frame.size, onScreen: size) {
            completion(window, true)
            return
        }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            completion(content?.windows.first { $0.windowID == windowID }, false)
        }
    }

    /// A window listed at `listed` (points) is still that window while the window server has it on screen at that size.
    static func isCurrent(listed: CGSize, onScreen: CGSize?) -> Bool {
        guard let onScreen else { return false }
        return abs(listed.width - onScreen.width) < 0.5 && abs(listed.height - onScreen.height) < 0.5
    }

    /// The window server's size for `windowID`, in points, while it's on screen.
    static func onScreenSize(of windowID: CGWindowID) -> CGSize? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return rect.size
    }

    /// At launch: reads the list once ScreenCaptureKit may be used (asking for it would show the permission prompt),
    /// and forgets it when displays change. Main thread.
    static func prepare() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                              queue: .main) { _ in invalidate() }
        }
        if CGPreflightScreenCaptureAccess() { refresh() }
    }
}

/// How far a window's shadow reaches, remembered from the last capture that measured one: a capture with the shadow
/// tries that first and needs one grab instead of two. The active window's shadow is larger than the others', and apps
/// can draw their own, so it's kept per application and activeness, with the last one of each activeness as the
/// guess for an application not seen yet. Thread-safe.
enum WindowShadowMemory {
    struct Key: Hashable {
        var processID: pid_t?
        var isActive: Bool
    }
    private static let lock = NSLock()
    /// Around the window, in points: the shadow's width and height added together.
    private static var margins: [Key: CGSize] = [:]

    #if DEBUG
    /// Off, the shadow is measured each time, as it used to be: RuntimeE2E's latency run times both.
    static var guesses = true
    #else
    static let guesses = true
    #endif

    /// The size to capture `window` pixels with its shadow at, at `scale` pixels per point, when one is remembered.
    static func pixels(for window: CGSize, scale: CGFloat, _ key: Key) -> CGSize? {
        guard guesses, scale > 0 else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let margin = margins[key] ?? margins[Key(processID: nil, isActive: key.isActive)] else { return nil }
        return CGSize(width: window.width + (margin.width * scale).rounded(), height: window.height + (margin.height * scale).rounded())
    }

    /// A capture at `pixels` showed `window` pixels at their true size inside the shadow.
    static func remember(_ pixels: CGSize, window: CGSize, scale: CGFloat, _ key: Key) {
        guard scale > 0, pixels.width >= window.width, pixels.height >= window.height else { return }
        let margin = CGSize(width: (pixels.width - window.width) / scale, height: (pixels.height - window.height) / scale)
        lock.lock(); defer { lock.unlock() }
        margins[key] = margin
        margins[Key(processID: nil, isActive: key.isActive)] = margin
    }

    static func forget() {
        lock.lock(); margins = [:]; lock.unlock()
    }
}

enum CaptureExclusion {
    /// The pins on screen. Main thread.
    static func keptWindowNumbers() -> Set<CGWindowID> {
        Set(PinManager.shared.controllers.compactMap { controller -> CGWindowID? in
            guard let window = controller.window, window.isVisible else { return nil }
            return window.cgWindowID
        }).union(EmbeddedCaptureSession.current?.keptWindowNumbers ?? [])
    }

    struct Plan: Equatable {
        /// Leaves out NeatShot as an application, which also covers windows opened after the shareable content was read.
        var excludesApplication: Bool
        /// NeatShot's windows kept despite `excludesApplication`; without it, NeatShot's windows left out one by one.
        var windows: [CGWindowID]
    }

    /// `windows` are the on-screen windows ScreenCaptureKit lists, with their owners.
    static func plan(ownPID: pid_t, applications: [pid_t], windows: [(id: CGWindowID, pid: pid_t)], kept: Set<CGWindowID>) -> Plan {
        let own = windows.filter { $0.pid == ownPID }.map(\.id)
        if applications.contains(ownPID) { return Plan(excludesApplication: true, windows: own.filter { kept.contains($0) }) }
        return Plan(excludesApplication: false, windows: own.filter { !kept.contains($0) })
    }

    /// With the desktop's icons and widgets left out as well. A filter that leaves out applications can only keep windows,
    /// not leave more out: the apps that draw them (Finder, Notification Center) are then left out too, keeping their
    /// other windows (`keptWindows`).
    struct IconPlan: Equatable {
        var windows: [CGWindowID]
        var keptWindows: [CGWindowID]?
    }

    /// `ownerWindows`: all the windows of the apps that draw `icons`.
    static func hidingDesktopIcons(_ plan: Plan, icons: [CGWindowID], ownerWindows: [CGWindowID]) -> IconPlan {
        guard !icons.isEmpty else { return IconPlan(windows: plan.windows, keptWindows: nil) }
        guard plan.excludesApplication else { return IconPlan(windows: plan.windows + icons, keptWindows: nil) }
        return IconPlan(windows: plan.windows, keptWindows: ownerWindows.filter { !icons.contains($0) })
    }

    /// `hidesDesktopIcons`: the desktop's icons and widgets are left out, as the screen recording does. The list should
    /// then be fresh: a Finder window opened since a cached one was read would be left out with them.
    static func filter(display: SCDisplay, content: SCShareableContent, kept: Set<CGWindowID>, hidesDesktopIcons: Bool = false) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let plan = plan(ownPID: pid, applications: content.applications.map(\.processID),
                        windows: content.windows.map { (id: $0.windowID, pid: $0.owningApplication?.processID ?? 0) }, kept: kept)
        let icons = hidesDesktopIcons ? ScreenCaptureSource.excludedWindows(content.windows, ids: [], hidesDesktopIcons: true) : []
        let owners = Set(icons.compactMap { $0.owningApplication?.processID })
        let ownerWindows = content.windows.filter { window in window.owningApplication.map { owners.contains($0.processID) } ?? false }
        let iconPlan = hidingDesktopIcons(plan, icons: icons.map(\.windowID), ownerWindows: ownerWindows.map(\.windowID))
        let windows = content.windows.filter { iconPlan.windows.contains($0.windowID) }
        guard plan.excludesApplication else { return SCContentFilter(display: display, excludingWindows: windows) }
        let own = content.applications.filter { $0.processID == pid }
        guard let keptWindows = iconPlan.keptWindows else {
            return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: windows)
        }
        return SCContentFilter(display: display, excludingApplications: own + content.applications.filter { owners.contains($0.processID) },
                               exceptingWindows: windows + ownerWindows.filter { keptWindows.contains($0.windowID) })
    }

    /// One of NeatShot's windows, as an unfiltered capture would see it.
    struct OwnWindow: Equatable {
        var number: CGWindowID
        /// AppKit global coordinates.
        var frame: NSRect
        /// On screen, not transparent, and not entirely covered by other windows.
        var showing: Bool
        /// The menu bar item.
        var isStatusItem: Bool
    }

    /// Of `windows`, those an unfiltered capture of the display at `display` (AppKit global coordinates) would show
    /// against these rules: everything of NeatShot's that's showing there, except pins and the menu bar item.
    static func shownByUnfilteredCapture(_ windows: [OwnWindow], display: NSRect, kept: Set<CGWindowID>) -> [CGWindowID] {
        windows.filter { $0.showing && !$0.isStatusItem && !kept.contains($0.number) && $0.frame.intersects(display) }.map(\.number)
    }

    /// NeatShot's windows. Main thread.
    static func ownWindows() -> [OwnWindow] {
        NSApp.windows.compactMap { window -> OwnWindow? in
            guard let number = window.cgWindowID else { return nil }
            return OwnWindow(number: number, frame: window.frame,
                             showing: window.isVisible && window.alphaValue > 0.01 && window.occlusionState.contains(.visible),
                             isStatusItem: String(describing: type(of: window)).contains("StatusBarWindow"))
        }
    }

    /// Whether `screencapture` can capture the display at `display` without showing NeatShot's interface. Main thread.
    static func unfilteredCaptureIsClean(of display: NSRect) -> Bool {
        shownByUnfilteredCapture(ownWindows(), display: display, kept: keptWindowNumbers()).isEmpty
    }
}

/// Why a capture of a display produced no image.
enum ScreenCaptureFailure: Error, Equatable {
    /// ScreenCaptureKit failed, and so did `screencapture` (or the caller doesn't allow it), or the display went away.
    case unavailable
    /// ScreenCaptureKit failed, and `screencapture` would have shown NeatShot's own windows (see `CaptureExclusion`).
    case ownWindowsOnScreen
}

final class ScreenCaptureManager {
    static let shared = ScreenCaptureManager()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {}

    /// Check if Screen Recording permission is currently granted
    var hasScreenRecordingPermission: Bool {
        return CGPreflightScreenCaptureAccess()
    }

    /// Request Screen Recording permission from macOS
    @discardableResult
    func requestPermission() -> Bool {
        return CGRequestScreenCaptureAccess()
    }

    /// Open macOS System Settings -> Privacy & Security -> Screen Recording
    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// System interface that is never offered as a window: the menu bar, the Dock, status items, notifications.
    static let systemWindowOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "SystemUIServer", "Notification Center", "WindowManager",
        "TextInputMenuAgent", "TextInputSwitcher", "Wallpaper", "loginwindow", "screencaptureui"
    ]

    /// Normal windows sit on layer 0. Floating panels (Raycast, launchers, chat panels) sit above it, so they count too,
    /// unless they belong to the system or are small strips like status items and badges.
    static func isSelectableWindow(layer: Int, owner: String, size: CGSize) -> Bool {
        if layer == 0 { return true }
        guard layer > 0, layer < Int(CGWindowLevelForKey(.screenSaverWindow)),
              !systemWindowOwners.contains(owner) else { return false }
        return size.width >= 120 && size.height >= 80
    }

    /// Enumerate all visible on-screen windows (excluding desktop elements & our own app)
    /// Converted to target screen local coordinates (bottom-left origin relative to screen.frame)
    func detectOnScreenWindows(for screen: NSScreen) -> [DetectedWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let primaryScreenHeight = ScreenGeometry.primaryHeight
        let myPID = ProcessInfo.processInfo.processIdentifier
        var results: [DetectedWindow] = []

        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID != myPID else { continue }

            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1.0
            if alpha < 0.05 { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let qX = boundsDict["X"],
                  let qY = boundsDict["Y"],
                  let qW = boundsDict["Width"],
                  let qH = boundsDict["Height"],
                  qW >= 24, qH >= 24 else {
                continue
            }
            guard Self.isSelectableWindow(layer: info[kCGWindowLayer as String] as? Int ?? 0,
                                          owner: info[kCGWindowOwnerName as String] as? String ?? "",
                                          size: CGSize(width: qW, height: qH)) else { continue }

            // Quartz global coordinates (top-left of the primary screen) to AppKit's (bottom-left)
            let globalRect = ScreenGeometry.flipped(CGRect(x: qX, y: qY, width: qW, height: qH), primaryHeight: primaryScreenHeight)

            // Intersect with target screen frame
            let clippedGlobal = globalRect.intersection(screen.frame)
            guard !clippedGlobal.isNull && clippedGlobal.width >= 20 && clippedGlobal.height >= 20 else {
                continue
            }

            // Convert to local coordinates of the overlay window on `screen`
            let localRect = NSRect(
                x: clippedGlobal.origin.x - screen.frame.origin.x,
                y: clippedGlobal.origin.y - screen.frame.origin.y,
                width: clippedGlobal.width,
                height: clippedGlobal.height
            )

            let windowID = info[kCGWindowNumber as String] as? CGWindowID ?? 0
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let title = info[kCGWindowName as String] as? String ?? ""

            results.append(DetectedWindow(
                windowID: windowID,
                ownerName: ownerName,
                title: title,
                frame: localRect
            ))
        }

        // Also add the full screen itself as the last fallback window
        let fullScreenLocal = NSRect(origin: .zero, size: screen.frame.size)
        results.append(DetectedWindow(
            windowID: 0,
            ownerName: "Screen",
            title: L("Full Screen"),
            frame: fullScreenLocal
        ))

        return results
    }

    /// Captures the whole display of `screen`, without NeatShot's interface (see `CaptureExclusion`); nil when it failed.
    /// `showsCursor` defaults to the Show Cursor setting; the overlay passes false and draws its own copy.
    /// Callers with interface on screen inside the captured area while they capture (the scrolling capture's hints, the
    /// recorder HUD and ripple) pass `allowsUnfilteredFallback: false`: without ScreenCaptureKit they get nil.
    /// Main thread; calls back on the main queue.
    func captureScreen(_ screen: NSScreen, showsCursor: Bool? = nil, allowsUnfilteredFallback: Bool = true,
                       completion: @escaping (NSImage?, CGImage?) -> Void) {
        let size = screen.frame.size
        captureDisplay(screen, showsCursor: showsCursor, allowsUnfilteredFallback: allowsUnfilteredFallback) { result in
            guard case .success(let image) = result else { completion(nil, nil); return }
            completion(NSImage(cgImage: image, size: size), image)
        }
    }

    /// Whether an unfiltered `screencapture` fallback is permitted: never when desktop icons must stay hidden (A06).
    static func allowsUnfilteredFallback(requested: Bool, hidesDesktopIcons: Bool) -> Bool {
        requested && !hidesDesktopIcons
    }

    #if DEBUG
    /// Test hooks for verifying fallback decisions without invoking live ScreenCaptureKit or `/usr/sbin/screencapture`.
    static var forceScreenCaptureKitFailureForTesting = false
    static var cliFallbackForTesting: ((CGRect, Bool, @escaping (CGImage?) -> Void) -> Void)?
    #endif

    /// `captureScreen`, telling why a capture failed. When ScreenCaptureKit fails, `screencapture` stands in only while
    /// that can't show NeatShot's interface (see `CaptureExclusion`) and desktop icons aren't set to stay hidden.
    /// Main thread; calls back on the main queue.
    func captureDisplay(_ screen: NSScreen, showsCursor: Bool? = nil, allowsUnfilteredFallback: Bool = true,
                        completion: @escaping (Result<CGImage, ScreenCaptureFailure>) -> Void) {
        // NSScreen, the settings and the windows are main-thread state: read them before ScreenCaptureKit calls back on its own queue.
        let frame = screen.frame
        let scaleFactor = screen.backingScaleFactor
        let cursor = showsCursor ?? AppSettings.shared.showCursor
        let quartzRect = ScreenGeometry.flipped(frame, primaryHeight: ScreenGeometry.primaryHeight)
        let kept = CaptureExclusion.keptWindowNumbers()
        let hidesIcons = AppSettings.shared.hidesDesktopIconsInScreenshots
        // On ScreenCaptureKit's queue: the windows are checked on the main thread, before and after `screencapture` runs,
        // since one could open meanwhile.
        let fallback = {
            DispatchQueue.main.async {
                guard Self.allowsUnfilteredFallback(requested: allowsUnfilteredFallback, hidesDesktopIcons: hidesIcons) else {
                    completion(.failure(.unavailable))
                    return
                }
                guard CaptureExclusion.unfilteredCaptureIsClean(of: frame) else { completion(.failure(.ownWindowsOnScreen)); return }
                #if DEBUG
                let runCLI = Self.cliFallbackForTesting ?? Self.captureViaScreencaptureCLI
                #else
                let runCLI = Self.captureViaScreencaptureCLI
                #endif
                runCLI(quartzRect, cursor) { image in
                    guard let image else { completion(.failure(.unavailable)); return }
                    guard CaptureExclusion.unfilteredCaptureIsClean(of: frame) else { completion(.failure(.ownWindowsOnScreen)); return }
                    completion(.success(image))
                }
            }
        }
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            DispatchQueue.main.async { completion(.failure(.unavailable)) }
            return
        }
        #if DEBUG
        if Self.forceScreenCaptureKitFailureForTesting {
            fallback()
            return
        }
        #endif

        // Use ScreenCaptureKit first for high-performance Retina capture
        func capture(cached: Bool) {
            ShareableContentCache.content(listing: displayID, kept: kept, allowsCached: cached) { content, wasCached in
                wasCached ? CaptureLatency.mark("content.cached") : CaptureLatency.mark("content.fresh")
                guard let content, let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else { fallback(); return }
                let config = SCStreamConfiguration()
                config.width = Int((frame.width * scaleFactor).rounded())
                config.height = Int((frame.height * scaleFactor).rounded())
                config.showsCursor = cursor
                config.capturesAudio = false
                let filter = CaptureExclusion.filter(display: scDisplay, content: content, kept: kept, hidesDesktopIcons: hidesIcons)
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { cgImage, _ in
                    CaptureLatency.mark("grab.done")
                    guard let cgImage else {
                        // A cached list can be out of date (a display rearranged): try once more with a fresh one.
                        if wasCached { ShareableContentCache.invalidate(); capture(cached: false) } else { fallback() }
                        return
                    }
                    DispatchQueue.main.async { completion(.success(cgImage)) }
                    // Ready for the next capture.
                    ShareableContentCache.refresh()
                }
            }
        }
        capture(cached: !hidesIcons)
    }

    /// Captures one window on its own, without what overlaps it or its shadow (rounded corners stay transparent),
    /// at the pixel scale of its display, including any part that's off screen.
    /// Calls back on the main queue with the image and its pixels per point; nil when ScreenCaptureKit
    /// can't find or capture the window (no permission, or minimized, closed or on another Space since it was detected).
    /// `showsCursor` defaults to the Show Cursor setting; `includesShadow` keeps the window's shadow on transparency,
    /// with the window at its true size (without the shadow when that can't be made).
    /// The window comes from the list kept from the overlay's screen capture while it hasn't changed size
    /// (`ShareableContentCache.window`), and its shadow is tried at the size the last one took (`WindowShadowMemory`):
    /// a click on a window is then one grab, not a list read and two grabs.
    func captureWindow(_ windowID: CGWindowID, showsCursor: Bool? = nil, includesShadow: Bool = false, completion: @escaping (CGImage?, CGFloat) -> Void) {
        captureShapedWindow(windowID, showsCursor: showsCursor, includesShadow: includesShadow) { image, scale, _ in completion(image, scale) }
    }

    /// `captureWindow`, also with where the window is inside the shadow that came with it: nil without a shadow.
    func captureShapedWindow(_ windowID: CGWindowID, showsCursor: Bool? = nil, includesShadow: Bool = false,
                             completion: @escaping (CGImage?, CGFloat, WindowCapture.Shape?) -> Void) {
        let cursor = showsCursor ?? AppSettings.shared.showCursor
        ShareableContentCache.window(windowID, onScreenAt: ShareableContentCache.onScreenSize(of: windowID)) { window, kept in
            kept ? DeliveryLatency.mark("list.kept") : DeliveryLatency.mark("list.read")
            guard let window else {
                DispatchQueue.main.async { completion(nil, 1, nil) }
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = CGSize(width: max(1, (filter.contentRect.width * scale).rounded()), height: max(1, (filter.contentRect.height * scale).rounded()))
            func capture(_ pixels: CGSize, shadow: Bool, _ done: @escaping (CGImage?) -> Void) {
                let config = SCStreamConfiguration()
                config.width = Int(pixels.width)
                config.height = Int(pixels.height)
                config.showsCursor = cursor
                config.ignoreShadowsSingleWindow = !shadow
                config.capturesAudio = false
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in done(image) }
            }
            let finish: (CGImage?, WindowCapture.Shape?) -> Void = { image, shape in
                DeliveryLatency.mark("grabbed")
                DispatchQueue.main.async { completion(image, scale, shape) }
            }
            let plain = { capture(size, shadow: false) { finish($0, nil) } }
            guard includesShadow else { plain(); return }
            let key = WindowShadowMemory.Key(processID: window.owningApplication?.processID, isActive: window.isActive)
            // ScreenCaptureKit fits the window and its shadow into the size asked for: asked for the window's own size, it
            // squeezes the window. The window's true size in that capture gives the shadow's, and it's captured that large.
            func measure() {
                capture(size, shadow: true) { squeezed in
                    DeliveryLatency.mark("grab.measured")
                    switch squeezed.map({ WindowCapture.shadowPlan(for: $0, window: size) }) {
                    case .whole?: finish(squeezed, nil)
                    case .capture(let pixels)?:
                        capture(pixels, shadow: true) { image in
                            guard let image, let shape = WindowCapture.shape(of: image, at: size) else { plain(); return }
                            WindowShadowMemory.remember(pixels, window: size, scale: scale, key)
                            finish(image, shape)
                        }
                    case .unknown?, nil: plain()
                    }
                }
            }
            guard let guess = WindowShadowMemory.pixels(for: size, scale: scale, key) else { measure(); return }
            capture(guess, shadow: true) { image in
                guard let image, let shape = WindowCapture.shape(of: image, at: size) else { DeliveryLatency.mark("guess.missed"); measure(); return }
                DeliveryLatency.mark("guess.held")
                finish(image, shape)
            }
        }
    }

    /// Fallback capture using /usr/sbin/screencapture -x (silent). `rect` is in global Quartz points (top-left origin).
    /// Calls back on the main queue; nil when it failed.
    private static func captureViaScreencaptureCLI(rect: CGRect, showsCursor: Bool, completion: @escaping (CGImage?) -> Void) {
        DispatchQueue.global(qos: .userInteractive).async {
            let tempPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("enshot_temp_\(UUID().uuidString).png")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            // -x: no sound, -R: rect, -C: the pointer, as the Show Cursor setting asks
            process.arguments = ["-x"] + (showsCursor ? ["-C"] : []) + ["-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", tempPath]
            var image: CGImage?
            do {
                try process.run()
                process.waitUntilExit()
                if let data = try? Data(contentsOf: URL(fileURLWithPath: tempPath)) {
                    image = NSBitmapImageRep(data: data)?.cgImage
                }
            } catch {
                // Reported to the caller as a failed capture.
            }
            try? FileManager.default.removeItem(atPath: tempPath)
            DispatchQueue.main.async { completion(image) }
        }
    }

    /// Renders now, on the calling (background) thread: a deferred image is rendered when it is first drawn, on the main thread.
    private func render(_ image: CIImage, from rect: CGRect) -> CGImage? {
        ciContext.createCGImage(image, from: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
    }

    /// A Gaussian-blurred copy of the image for the blur annotation.
    func createBlurImage(from cgImage: CGImage, size: NSSize, radius: CGFloat) -> NSImage? {
        let input = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent),
              let blurred = render(output, from: input.extent) else { return nil }
        return NSImage(cgImage: blurred, size: size)
    }

}

extension NSWindow {
    /// The window's number as the window server's ID; nil when it has none yet or the number doesn't fit one
    /// (a host app's menu bar windows report numbers above UInt32's range).
    var cgWindowID: CGWindowID? {
        guard windowNumber > 0 else { return nil }
        return CGWindowID(exactly: windowNumber)
    }
}
