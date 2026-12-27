import Cocoa

func runCaptureSourceChecks() throws {
    try runDisplayGeometryChecks()
    try runCropChecks()
    try runExclusionChecks()
    try runFallbackChecks()
    try runSecondaryDisplayChecks()
    runWindowLayerChecks()
}

/// A primary 1440×900 display, a 1920×1080 one arranged above it and a 1680×1050 one to its left and lower,
/// listed with the primary display last.
private let primaryFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
private let aboveFrame = NSRect(x: -240, y: 900, width: 1920, height: 1080)
private let leftFrame = NSRect(x: -1680, y: -150, width: 1680, height: 1050)
private let arrangement = [leftFrame, aboveFrame, primaryFrame]

private func runDisplayGeometryChecks() throws {
    check(ScreenGeometry.primaryHeight(arrangement) == 900, "the primary display is the one at (0, 0), wherever it's listed")
    check(ScreenGeometry.primaryHeight([NSRect(x: 0, y: 0, width: 2560, height: 1440)]) == 1440, "a single display is the primary one")

    // Quartz rectangles start at the primary display's top-left corner, with y down.
    check(ScreenGeometry.flipped(aboveFrame, primaryHeight: 900) == CGRect(x: -240, y: -1080, width: 1920, height: 1080),
          "a display above the primary one has negative Quartz y")
    check(ScreenGeometry.flipped(leftFrame, primaryHeight: 900) == CGRect(x: -1680, y: 0, width: 1680, height: 1050),
          "a display to the left keeps its negative x")
    for frame in arrangement {
        check(ScreenGeometry.flipped(ScreenGeometry.flipped(frame, primaryHeight: 900), primaryHeight: 900) == frame,
              "converting \(frame) to Quartz and back is exact")
    }
    // A window in Quartz coordinates (as CGWindowList reports it) on the display above.
    check(ScreenGeometry.flipped(CGRect(x: 100, y: -1000, width: 800, height: 600), primaryHeight: 900) == NSRect(x: 100, y: 1300, width: 800, height: 600),
          "a window on the display above lands inside its AppKit frame")

    // Clicks reported by events in Quartz coordinates, mapped to the display they were made on.
    func display(_ quartz: CGPoint) -> NSRect? {
        ScreenGeometry.displayIndex(containing: ScreenGeometry.flipped(quartz, primaryHeight: 900), in: arrangement).map { arrangement[$0] }
    }
    check(display(CGPoint(x: 300, y: 0)) == primaryFrame, "a click on the primary display's top row (its menu bar) belongs to it, not to the display above")
    check(display(CGPoint(x: 300, y: -0.5)) == aboveFrame, "a click on the bottom row of the display above belongs to that display")
    check(display(CGPoint(x: 300, y: -1080)) == aboveFrame, "a click on the top row of the display above belongs to it")
    check(display(CGPoint(x: -1, y: 400)) == leftFrame && display(CGPoint(x: -1680, y: 1049.5)) == leftFrame,
          "clicks on the display to the left (negative x, below the primary's bottom) belong to it")
    check(display(CGPoint(x: 0, y: 899.5)) == primaryFrame, "a click on the primary display's bottom-left pixel belongs to it")
    check(display(CGPoint(x: 1500, y: 400)) == nil, "a point outside every display belongs to none")
}

/// A display capture whose pixel at (x, y) from the top encodes its position.
private func coordinateImage(width: Int, height: Int) -> CGImage {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height { for x in 0..<width {
        let i = (y * width + x) * 4
        pixels[i] = UInt8(x & 255); pixels[i + 1] = UInt8(y & 255); pixels[i + 2] = UInt8((x >> 8) << 4 | (y >> 8) & 15)
    } }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// The (x, y) a `coordinateImage` pixel encodes, for the top-left pixel of `image`.
private func origin(of image: CGImage) -> (x: Int, y: Int)? {
    var pixel = [UInt8](repeating: 0, count: 4)
    let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // Only the top-left pixel lands in the 1×1 context.
        context.draw(image, in: CGRect(x: 0, y: 1 - image.height, width: image.width, height: image.height))
        return true
    }
    guard drawn else { return nil }
    return (Int(pixel[0]) | Int(pixel[2] >> 4) << 8, Int(pixel[1]) | Int(pixel[2] & 15) << 8)
}

private func runCropChecks() throws {
    let display = NSSize(width: 1440, height: 900)

    // Retina: half-point edges are whole pixels.
    check(ScreenGeometry.pixelRect(of: NSRect(x: 100.5, y: 200.5, width: 320, height: 250), displaySize: display, pixelWidth: 2880, pixelHeight: 1800)
          == CGRect(x: 201, y: 899, width: 640, height: 500), "a region on a Retina display maps to its pixels, top row first")
    check(ScreenGeometry.pixelRect(of: NSRect(origin: .zero, size: display), displaySize: display, pixelWidth: 1440, pixelHeight: 900)
          == CGRect(x: 0, y: 0, width: 1440, height: 900), "the whole display is the whole capture")
    check(ScreenGeometry.pixelRect(of: NSRect(x: 1400, y: -20, width: 100, height: 60), displaySize: display, pixelWidth: 2880, pixelHeight: 1800)
          == CGRect(x: 2800, y: 1720, width: 80, height: 80), "a region past the display's edges is clipped to it")
    check(ScreenGeometry.pixelRect(of: NSRect(x: 2000, y: 100, width: 50, height: 50), displaySize: display, pixelWidth: 2880, pixelHeight: 1800) == nil,
          "a region off the display crops nothing")

    // The overlay hands the scrolling capture a region made from whole pixels; every later frame must crop to the
    // same pixels at any pixel scale (a 1× display, Retina, a scaled capture), or stitching stops with "size changed".
    for (pixelWidth, pixelHeight) in [(1440, 900), (2880, 1800), (2160, 1350), (4320, 2700), (1920, 1200)] {
        let sx = CGFloat(pixelWidth) / display.width, sy = CGFloat(pixelHeight) / display.height
        var stable = true
        for pixels in [CGRect(x: 7, y: 13, width: 641, height: 503), CGRect(x: 333, y: 1, width: 97, height: 271), CGRect(x: 0, y: 0, width: 211, height: 89)] {
            let region = NSRect(x: pixels.minX / sx, y: display.height - pixels.maxY / sy, width: pixels.width / sx, height: pixels.height / sy)
            stable = stable && ScreenGeometry.pixelRect(of: region, displaySize: display, pixelWidth: pixelWidth, pixelHeight: pixelHeight) == pixels
        }
        check(stable, "a region on the pixel grid crops exactly its pixels at \(pixelWidth)×\(pixelHeight)")
    }

    // The crop is taken from the right place of a real (synthetic) capture.
    let capture = coordinateImage(width: 1440, height: 900)
    let half = NSSize(width: 720, height: 450)
    let crop = ScreenGeometry.crop(capture, to: NSRect(x: 50, y: 100, width: 200, height: 150), displaySize: half)
    check(crop?.width == 400 && crop?.height == 300, "a crop of a 2× capture has twice the region's size")
    if let crop, let topLeft = origin(of: crop) {
        check(topLeft.x == 100 && topLeft.y == 2 * (450 - 250), "a crop starts at the region's top-left pixel")
    } else { check(false, "the crop's top-left pixel can be read") }

    // A click on the display to the left (negative origin) crops its window from that display's capture.
    let click = ScreenGeometry.flipped(CGPoint(x: -1500, y: 700), primaryHeight: 900)
    let local = NSPoint(x: click.x - leftFrame.minX, y: click.y - leftFrame.minY)
    check(local == NSPoint(x: 180, y: 350) && NSMouseInRect(local, NSRect(origin: .zero, size: leftFrame.size), false),
          "a click on a display with a negative origin lands in its local coordinates")
}

private func runExclusionChecks() throws {
    let me: pid_t = 501, other: pid_t = 777
    // NeatShot's pin (1), recorder HUD (2) and scroll mask (3), and another app's window (4).
    let windows: [(id: CGWindowID, pid: pid_t)] = [(1, me), (2, me), (3, me), (4, other)]
    check(CaptureExclusion.plan(ownPID: me, applications: [other, me], windows: windows, kept: [1, 99])
          == CaptureExclusion.Plan(excludesApplication: true, windows: [1]),
          "captures leave out NeatShot as an application and keep only its pins")
    check(CaptureExclusion.plan(ownPID: me, applications: [me], windows: windows, kept: [])
          == CaptureExclusion.Plan(excludesApplication: true, windows: []), "without pins none of NeatShot's windows is kept")
    check(CaptureExclusion.plan(ownPID: me, applications: [other], windows: windows, kept: [1])
          == CaptureExclusion.Plan(excludesApplication: false, windows: [2, 3]),
          "when ScreenCaptureKit doesn't list NeatShot, its windows except pins are left out one by one, never another app's")

    // Only pins on screen are kept: not their toolbars, HUD panels or the scrolling capture's windows.
    let image = NSImage(cgImage: testImage(width: 200, height: 120), size: NSSize(width: 200, height: 120))
    let pin = PinManager.shared.pin(image: image, screenRect: NSRect(x: 200, y: 200, width: 200, height: 120))
    defer { pin.closePin() }
    pin.showToolbarForTesting()
    let hud = HUDPanel()
    hud.orderFrontRegardless()
    defer { hud.orderOut(nil) }
    let pinNumber = CGWindowID(max(0, pin.window?.windowNumber ?? 0))
    let toolbarNumber = CGWindowID(max(0, pin.toolbarWindowForTesting?.windowNumber ?? 0))
    let kept = CaptureExclusion.keptWindowNumbers()
    check(pinNumber > 0 && kept.contains(pinNumber), "a pin on screen stays in captures")
    check(toolbarNumber > 0 && !kept.contains(toolbarNumber) && !kept.contains(CGWindowID(hud.windowNumber)),
          "pin toolbars and HUD panels are left out of captures")
    pin.window?.orderOut(nil)
    check(!CaptureExclusion.keptWindowNumbers().contains(pinNumber), "a hidden pin is not kept")
}

/// `screencapture` can't leave windows out: it stands in for ScreenCaptureKit only when it can't show NeatShot's interface.
private func runFallbackChecks() throws {
    let display = NSRect(x: 0, y: 0, width: 1440, height: 900)
    func window(_ number: CGWindowID, _ frame: NSRect, showing: Bool = true, statusItem: Bool = false) -> CaptureExclusion.OwnWindow {
        CaptureExclusion.OwnWindow(number: number, frame: frame, showing: showing, isStatusItem: statusItem)
    }
    let pin = window(1, NSRect(x: 100, y: 100, width: 300, height: 200))
    let statusItem = window(2, NSRect(x: 1200, y: 876, width: 24, height: 24), statusItem: true)
    let hiddenLibrary = window(3, NSRect(x: 200, y: 100, width: 900, height: 600), showing: false)
    let notice = window(4, NSRect(x: 1068, y: 760, width: 360, height: 120))
    let otherDisplay = window(5, NSRect(x: 1600, y: 200, width: 800, height: 600))
    let toastAcrossDisplays = window(6, NSRect(x: 1400, y: 72, width: 240, height: 40))
    check(CaptureExclusion.shownByUnfilteredCapture([pin, statusItem, hiddenLibrary, otherDisplay], display: display, kept: [1]).isEmpty,
          "the fallback capture may run with pins, the menu bar item, hidden windows and windows on other displays around")
    check(CaptureExclusion.shownByUnfilteredCapture([pin, notice, statusItem, toastAcrossDisplays], display: display, kept: [1]) == [4, 6],
          "a notice or toast showing on the display stops the fallback capture, which would include it")
    check(CaptureExclusion.shownByUnfilteredCapture([pin], display: display, kept: []) == [1], "only pins on screen are let into a fallback capture")

    // Real windows: listed with their frames, and not showing once ordered out.
    let hud = HUDPanel()
    hud.setFrame(NSRect(x: 40, y: 40, width: 200, height: 80), display: false)
    hud.orderFrontRegardless()
    let number = CGWindowID(max(0, hud.windowNumber))
    check(number > 0 && CaptureExclusion.ownWindows().contains { $0.number == number && $0.frame == hud.frame && !$0.isStatusItem },
          "NeatShot's windows are checked before a fallback capture")
    hud.orderOut(nil)
    check(CaptureExclusion.ownWindows().first { $0.number == number }?.showing != true, "a window ordered out doesn't stop a fallback capture")

    // The overlay and full-screen captures say why the fallback didn't run.
    ScreenshotCoordinator.showCaptureFailure(.failure(.ownWindowsOnScreen), retry: {})
    let explained = NoticeCenter.shared.lastNoticeForTesting
    check(explained?.message.contains("NeatShot's own windows") == true && explained?.actions.contains { $0.title == "Try Again" && $0.isPrimary } == true,
          "a capture stopped by NeatShot's own windows explains it and offers Try Again")
    ScreenshotCoordinator.showCaptureFailure(.failure(.unavailable), retry: {})
    check(NoticeCenter.shared.lastNoticeForTesting?.message != explained?.message && NoticeCenter.shared.lastNoticeForTesting?.key == explained?.key,
          "other capture failures keep the general explanation, replacing the earlier notice")
    NoticeCenter.shared.dismissAll()
}

/// The overlay on a 1× display left of a Retina one (negative origin) highlights, selects and picks windows in that
/// display's own coordinates and crops at its own pixel scale.
private func runSecondaryDisplayChecks() throws {
    let desktop = coordinateImage(width: Int(leftFrame.width), height: Int(leftFrame.height))
    // A Notes window as CGWindowList reports it (Quartz points), converted the way detectOnScreenWindows does.
    let global = ScreenGeometry.flipped(CGRect(x: -1500, y: 200, width: 600, height: 400), primaryHeight: 900)
    let local = NSRect(x: global.minX - leftFrame.minX, y: global.minY - leftFrame.minY, width: global.width, height: global.height)
    check(local == NSRect(x: 180, y: 450, width: 600, height: 400), "a window on the display to the left lands in its local coordinates")
    let windows = [DetectedWindow(windowID: 77, ownerName: "Notes", title: "", frame: local),
                   DetectedWindow(windowID: 0, ownerName: "Screen", title: L("Full Screen"), frame: NSRect(origin: .zero, size: leftFrame.size))]
    for mode in [CaptureMode.area, .window] {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: leftFrame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: leftFrame.size), screenImage: NSImage(cgImage: desktop, size: leftFrame.size),
                                          screenCGImage: desktop, detectedWindows: windows, mode: mode, settings: TestEnv.settings)
        let delegate = CanvasDelegate()
        canvas.delegate = delegate
        window.contentView = canvas
        let inside = NSPoint(x: local.midX, y: local.midY)
        canvas.mouseMoved(with: mouseEvent(.mouseMoved, inside.x, inside.y, window: window))
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, inside.x, inside.y, window: window))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, inside.x, inside.y, window: window))
        if mode == .window {
            check(delegate.pickedWindow?.windowID == 77, "window mode on a secondary display picks the window under the pointer")
        } else {
            check(canvas.pixelScale == 1 && canvas.selectionRect == local, "a click on a 1× secondary display selects the window's frame")
            let selection = try canvas.makeSelection()
            let topLeft = origin(of: selection.image)
            check(try selection.document().basePixelSize == local.size && selection.logicalSize == local.size
                  && topLeft?.x == 180 && topLeft?.y == Int(leftFrame.height - local.maxY),
                  "the window is cropped from that display's capture at its own scale, from its top-left pixel")
        }
        window.close()
    }
}

/// Floating panels such as Raycast's sit above the normal window layer; they're selectable, system interface isn't.
private func runWindowLayerChecks() {
    let panel = CGSize(width: 900, height: 620)
    check(ScreenCaptureManager.isSelectableWindow(layer: 0, owner: "Notes", size: panel), "a normal window is selectable")
    check(ScreenCaptureManager.isSelectableWindow(layer: 8, owner: "Raycast", size: panel), "a Raycast-style floating panel is selectable")
    check(ScreenCaptureManager.isSelectableWindow(layer: 27, owner: "Launcher", size: panel), "a panel above the status bar level is selectable")
    check(!ScreenCaptureManager.isSelectableWindow(layer: 24, owner: "Window Server", size: CGSize(width: 1728, height: 33)),
          "the menu bar is not a window")
    check(!ScreenCaptureManager.isSelectableWindow(layer: 20, owner: "Dock", size: CGSize(width: 1200, height: 90)), "the Dock is not a window")
    check(!ScreenCaptureManager.isSelectableWindow(layer: 25, owner: "SomeApp", size: CGSize(width: 38, height: 30)),
          "a status item is not a window")
    check(!ScreenCaptureManager.isSelectableWindow(layer: Int(CGWindowLevelForKey(.screenSaverWindow)), owner: "Saver", size: panel),
          "screen saver and shield levels are not windows")
    check(!ScreenCaptureManager.isSelectableWindow(layer: -20, owner: "Finder", size: panel), "desktop-level windows are not offered")
}
