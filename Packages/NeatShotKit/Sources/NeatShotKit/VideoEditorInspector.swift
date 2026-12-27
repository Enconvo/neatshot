import Cocoa

// The video editor's inspector panes: the look (presets, background, the canvas's shape, the crop, padding, corners,
// shadow and the drawn pointer), the zooms (the chosen zoom's level and aim, and the zooms made from the recorded
// clicks), the speed-ups (the chosen one's rate) and the masks (the chosen one's kind, amount and area).

/// Pieces shared by the inspector's panes.
enum VideoInspector {
    static func caption(_ text: String) -> NSTextField { makeLabel(text, size: 12, weight: .semibold, color: Theme.secondaryText) }
    static func heading(_ text: String) -> NSTextField { makeLabel(text, size: 15, weight: .bold) }
    static func note(_ text: String) -> NSTextField { makeLabel(text, size: 12, color: Theme.secondaryText, lines: 5) }

    /// A titled group whose views fill its width.
    static func group(_ title: String?, _ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView.vertical((title.map { [caption($0)] } ?? []) + views, spacing: spacing)
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    static func segmented(_ labels: [String], identifier: String, label: String, _ handler: @escaping (Int) -> Void) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        control.segmentDistribution = .fillEqually
        control.font = Theme.font(12)
        control.setAccessibilityLabel(label)
        RecUI.identify(control, identifier)
        ClosureTarget.shared.register(control) { [weak control] in control.map { handler($0.selectedSegment) } }
        return control
    }

    /// `stack` in a vertical scroll view that fills the pane, with the inspector's insets.
    static func scrolling(_ stack: NSStackView, in pane: NSView) {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        stack.pinEdges(to: document, insets: NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20))
        scroll.documentView = document
        pane.addSubview(scroll)
        scroll.pinEdges(to: pane)
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
    }
}

/// A slider with its title and value above it.
final class VideoSliderRow: NSStackView {
    let slider: NSSlider
    private let value = makeLabel("", size: 12)
    private let format: (Double) -> String
    /// The value, and whether the drag goes on.
    var onChange: ((Double, Bool) -> Void)?

    init(_ title: String, range: ClosedRange<Double>, identifier: String, format: @escaping (Double) -> String) {
        slider = NSSlider(value: range.lowerBound, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        self.format = format
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        slider.isContinuous = true
        slider.controlSize = .small
        slider.trackFillColor = Theme.brandMark
        slider.setAccessibilityLabel(title)
        RecUI.identify(slider, identifier)
        ClosureTarget.shared.register(slider) { [weak self] in
            guard let self else { return }
            self.value.stringValue = self.format(self.slider.doubleValue)
            self.slider.setAccessibilityValueDescription(self.value.stringValue)
            self.onChange?(self.slider.doubleValue, NSApp.currentEvent?.type == .leftMouseDragged)
        }
        value.font = Theme.mono(12)
        value.alignment = .right
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = NSStackView.horizontal([makeLabel(title, size: 12, color: Theme.secondaryText), Spacer(), value], spacing: 8)
        addArrangedSubview(top)
        addArrangedSubview(slider)
        top.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        slider.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ number: Double) {
        slider.doubleValue = number
        value.stringValue = format(number)
        slider.setAccessibilityValueDescription(value.stringValue)
    }

    var isEnabled: Bool {
        get { slider.isEnabled }
        set { slider.isEnabled = newValue; alphaValue = newValue ? 1 : 0.45 }
    }
}

/// A background to choose: none, a color or a gradient, ringed when chosen.
final class VideoBackdropSwatch: NSButton {
    let backdrop: VideoBackdrop?
    var isChosen = false { didSet { needsDisplay = true; setAccessibilityValue(isChosen ? L("Selected") : nil) } }
    static let side: CGFloat = 30

    init(_ backdrop: VideoBackdrop?) {
        self.backdrop = backdrop
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        title = ""; isBordered = false
        let name = backdrop?.name ?? L("No Background")
        toolTip = name
        setAccessibilityLabel(name)
        size(width: Self.side, height: Self.side)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: isChosen ? 4 : 2, dy: isChosen ? 4 : 2)
        let path = NSBezierPath(roundedRect: inner, xRadius: 6, yRadius: 6)
        let colors = backdrop?.nsColors ?? []
        if colors.count >= 2, let gradient = NSGradient(starting: colors[0], ending: colors[1]) {
            gradient.draw(in: path, angle: -45)
            if colors.count >= 3, let glow = NSGradient(colors: [colors[2].withAlphaComponent(0.85), colors[2].withAlphaComponent(0)]) {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                glow.draw(fromCenter: NSPoint(x: inner.maxX, y: inner.minY), radius: 0, toCenter: NSPoint(x: inner.maxX, y: inner.minY),
                          radius: inner.width * 1.1, options: [])
                NSGraphicsContext.restoreGraphicsState()
            }
        } else if let color = colors.first {
            color.setFill(); path.fill()
        } else {
            VideoEditorStyle.stage.setFill(); path.fill()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: inner.minX, y: inner.minY)); slash.line(to: NSPoint(x: inner.maxX, y: inner.maxY))
            slash.lineWidth = 1.5
            VideoEditorStyle.cutMark.setStroke(); slash.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        NSColor(white: 1, alpha: 0.16).setStroke()
        path.lineWidth = 1; path.stroke()
        if isChosen {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
            ring.lineWidth = 2
            NSColor.white.setStroke(); ring.stroke()
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill() }
}

// MARK: - Look

/// Presets, background, shape, padding, corners and shadow, the drawn pointer and click rings, and the keys.
final class VideoLookPane: NSView {
    /// Whether the editor can draw the pointer (or the keys): not recorded, recorded into the picture, or recorded on
    /// its own.
    enum Pointer { case none, inVideo, drawable }

    /// The new look, and whether a slider is still being dragged.
    var onLook: ((VideoLook, Bool) -> Void)?
    /// The new pointer (nil hides it), and whether a slider is still being dragged.
    var onCursor: ((VideoCursorStyle?, Bool) -> Void)?
    /// The new click rings (nil draws none).
    var onRings: ((VideoClickStyle?) -> Void)?
    /// Click sounds turned on or off.
    var onClickSounds: ((Bool) -> Void)?
    /// The motion blur, and whether the drag goes on.
    var onMotionBlur: ((Double, Bool) -> Void)?
    /// The new keys (nil draws none), and whether a slider is still being dragged.
    var onKeys: ((VideoKeysStyle?, Bool) -> Void)?
    /// The camera's bubble, and whether a slider is still being dragged.
    var onBubble: ((VideoBubble, Bool) -> Void)?
    /// The part of the recording kept (nil: all of it), and whether it's still being dragged.
    var onCrop: ((CGRect?, Bool) -> Void)?
    /// The color rings get when turned on, until one is chosen.
    var ringColor = RecordingOptions().clickColor
    var onSaveDefault: (() -> Void)?

    private(set) var look = VideoLook()
    private var cursor: VideoCursorStyle?
    private var presetButtons: [EditorPillButton] = []
    private var swatches: [VideoBackdropSwatch] = []
    private let customSwatch = SymbolButton(symbol: "eyedropper", label: L("Custom Color…"), style: .toolbar, side: VideoBackdropSwatch.side)
    private var aspectControl: NSSegmentedControl!
    private let framingPopup = NSPopUpButton()
    private lazy var savedPresetsButton = EditorPillButton(L("Saved Presets…"), target: self, action: #selector(showSavedPresets(_:)))
    /// The phone a phone recording was made of; nil for any other recording, which has no device frame to show.
    private var recordedDevice: RecordingEvents.Device?
    private let deviceSwitch = NSSwitch()
    private lazy var deviceRow = NSStackView.horizontal([makeLabel(L("Device frame"), size: 13), Spacer(), deviceSwitch], spacing: 8)
    private var deviceSwatches: [(color: PhoneFrameColor, swatch: SwatchButton)] = []
    private lazy var deviceColors = NSStackView.horizontal(deviceSwatches.map(\.swatch), spacing: 6)
    private let padding = VideoSliderRow(L("Padding"), range: VideoLook.paddings, identifier: "video.look.padding") { "\(Int(($0 * 100).rounded()))%" }
    private let roundness = VideoSliderRow(L("Corners"), range: 0...1, identifier: "video.look.corners") { "\(Int(($0 * 100).rounded()))%" }
    private let shadowRow = VideoSliderRow(L("Shadow"), range: 0...1, identifier: "video.look.shadow") { "\(Int(($0 * 100).rounded()))%" }
    private let cropPad = VideoAreaPad(label: L("Crop Area"), smallest: VideoCrop.smallest, dimsOutside: true)
    private let cropSize = makeLabel("", size: 12, color: Theme.secondaryText)
    private let cropReset = ENButton(L("Reset Crop"), style: .link)
    private lazy var cropRow = NSStackView.horizontal([cropSize, Spacer(), cropReset], spacing: 8)
    private let cropNote = VideoInspector.note(L("Drag the edges to keep part of the recording. Zooms, masks and the pointer stay on the same spots."))
    /// The recording's size in pixels, which the crop is counted in.
    private var source = CGSize(width: 16, height: 9)
    private let pointerTitle = VideoInspector.caption(L("Pointer"))
    private let pointerNote = VideoInspector.note(L("The pointer is part of this recording's picture. To smooth and resize it here, turn off Show the pointer in Recording Settings before you record."))
    private let pointerSwitch = NSSwitch()
    private lazy var pointerRow = NSStackView.horizontal([makeLabel(L("Show Pointer"), size: 13), Spacer(), pointerSwitch], spacing: 8)
    private let pointerSize = VideoSliderRow(L("Size"), range: VideoCursorStyle.sizes, identifier: "video.pointer.size") { VideoEditorFormat.zoomScale($0) }
    private let pointerSmoothing = VideoSliderRow(L("Smoothing"), range: 0...1, identifier: "video.pointer.smoothing") { "\(Int(($0 * 100).rounded()))%" }
    private let pointerIdle = NSButton(checkboxWithTitle: L("Hide when still"), target: nil, action: nil)
    private let pointerPulse = NSButton(checkboxWithTitle: L("Shrink on click"), target: nil, action: nil)
    private let pointerEnding = NSPopUpButton()
    private lazy var pointerEndingRow = NSStackView.horizontal([makeLabel(L("At the End"), size: 13), Spacer(), pointerEnding], spacing: 8)
    private var pointerViews: [NSView] = []
    private var rings: VideoClickStyle?
    private let ringsSwitch = NSSwitch()
    private lazy var ringsRow = NSStackView.horizontal([makeLabel(L("Show Click Rings"), size: 13), Spacer(), ringsSwitch], spacing: 8)
    private var ringSwatches: [SwatchButton] = []
    private lazy var ringColors = NSStackView.horizontal(ringSwatches, spacing: 6)
    private let clickSounds = NSButton(checkboxWithTitle: L("Click sounds"), target: nil, action: nil)
    private var keys: VideoKeysStyle?
    private let keysTitle = VideoInspector.caption(L("Keys"))
    private let keysNote = VideoInspector.note("")
    private let keysSwitch = NSSwitch()
    private lazy var keysRow = NSStackView.horizontal([makeLabel(L("Show Keys"), size: 13), Spacer(), keysSwitch], spacing: 8)
    private let keysSize = VideoSliderRow(L("Size"), range: VideoKeysStyle.sizes, identifier: "video.keys.size") { VideoEditorFormat.zoomScale($0) }
    private var keysPosition: NSSegmentedControl!
    private lazy var keysPositionRow = VideoInspector.group(L("Position"), [keysPosition])
    private var bubble: VideoBubble?
    /// The canvas the bubble sits on, which its corners depend on.
    private var canvas = CGSize(width: 16, height: 9)
    private let cameraTitle = VideoInspector.caption(L("Camera"))
    private let cameraSwitch = NSSwitch()
    private lazy var cameraRow = NSStackView.horizontal([makeLabel(L("Show Camera"), size: 13), Spacer(), cameraSwitch], spacing: 8)
    private var cameraShape: NSSegmentedControl!
    private let cameraSize = VideoSliderRow(L("Size"), range: VideoBubble.sizes, identifier: "video.camera.size") { "\(Int(($0 * 100).rounded()))%" }
    private let cameraZoomed = VideoSliderRow(L("Size When Zoomed In"), range: VideoBubble.zoomedSizes, identifier: "video.camera.zoomedSize") {
        "\(Int(($0 * 100).rounded()))%"
    }
    private var cameraCorner: NSSegmentedControl!
    private lazy var cameraCornerRow = VideoInspector.group(L("Corner"), [cameraCorner])
    private let cameraMirror = NSButton(checkboxWithTitle: L("Mirror"), target: nil, action: nil)
    private let cameraNote = VideoInspector.note(L("Drag the camera in the preview to put it anywhere. Zooms leave it where it is."))
    private var cameraViews: [NSView] = []
    private let motionTitle = VideoInspector.caption(L("Motion"))
    private let motionBlur = VideoSliderRow(L("Motion Blur"), range: 0...1, identifier: "video.motionBlur") { "\(Int(($0 * 100).rounded()))%" }
    private let motionNote = VideoInspector.note(L("Blurs zooms and the drawn pointer as they move, as a camera does."))

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        RecUI.identify(savedPresetsButton, "video.look.savedPresets")
        presetButtons = VideoLook.presets.enumerated().map { index, preset in
            let button = EditorPillButton(preset.name, target: nil, action: #selector(ClosureTarget.fire(_:)))
            RecUI.identify(button, "video.look.preset.\(index)")
            ClosureTarget.shared.register(button) { [weak self] in self?.choosePreset(index) }
            return button
        }
        let presets = NSStackView.horizontal(presetButtons, spacing: 6)
        presets.distribution = .fillProportionally

        swatches = ([nil] + VideoBackdrop.all.map { Optional($0) }).enumerated().map { index, backdrop in
            let swatch = VideoBackdropSwatch(backdrop)
            RecUI.identify(swatch, "video.look.background.\(index)")
            ClosureTarget.shared.register(swatch) { [weak self] in self?.chooseBackground(backdrop?.id) }
            return swatch
        }
        RecUI.identify(customSwatch, "video.look.background.custom")
        ClosureTarget.shared.register(customSwatch) { [weak self] in self?.openColorPanel() }
        let cells: [NSView] = swatches + [customSwatch]
        // Two rows of seven fixed columns, so the swatches line up whatever the pane's width.
        let columns = 7
        let grid = NSGridView(views: stride(from: 0, to: cells.count, by: columns).map { start in
            var row = Array(cells[start..<min(start + columns, cells.count)])
            while row.count < columns { row.append(NSGridCell.emptyContentView) }
            return row
        })
        // 7 × 30 + 6 × 7 = 252 pt, leaving room inside the 258 pt column when a 17 pt legacy scroll bar shows.
        grid.rowSpacing = 8; grid.columnSpacing = 7
        for index in 0..<grid.numberOfColumns { grid.column(at: index).width = VideoBackdropSwatch.side }
        grid.setContentHuggingPriority(.required, for: .horizontal)
        let background = NSStackView.vertical([VideoInspector.caption(L("Background")), grid], spacing: 8)

        aspectControl = VideoInspector.segmented(VideoAspect.allCases.map(\.title), identifier: "video.look.aspect", label: L("Shape")) { [weak self] index in
            guard let self, VideoAspect.allCases.indices.contains(index) else { return }
            self.change { $0.aspect = VideoAspect.allCases[index] }
        }
        framingPopup.addItems(withTitles: VideoFraming.allCases.map(\.title))
        framingPopup.font = Theme.font(12)
        framingPopup.setAccessibilityLabel(L("Framing"))
        RecUI.identify(framingPopup, "video.look.framing")
        ClosureTarget.shared.register(framingPopup) { [weak self] in
            guard let self, VideoFraming.allCases.indices.contains(self.framingPopup.indexOfSelectedItem) else { return }
            self.change { $0.framing = VideoFraming.allCases[self.framingPopup.indexOfSelectedItem] }
        }
        RecUI.identify(cropPad, "video.crop.area")
        cropPad.onChange = { [weak self] area, finished in
            guard let self else { return }
            let crop = VideoCrop.normalized(area)
            self.cropSize.stringValue = Format.pixels(VideoCrop.pixels(crop, of: self.source).size)
            self.onCrop?(crop, !finished)
        }
        cropSize.font = Theme.mono(12)
        RecUI.identify(cropSize, "video.crop.size")
        RecUI.identify(cropReset, "video.crop.reset")
        ClosureTarget.shared.register(cropReset) { [weak self] in self?.onCrop?(nil, false) }
        padding.onChange = { [weak self] value, continuous in self?.change(continuous: continuous) { $0.padding = value } }
        roundness.onChange = { [weak self] value, continuous in self?.change(continuous: continuous) { $0.roundness = value } }
        shadowRow.onChange = { [weak self] value, continuous in self?.change(continuous: continuous) { $0.shadow = value } }
        deviceSwitch.setAccessibilityLabel(L("Device frame"))
        RecUI.identify(deviceSwitch, "video.look.device")
        ClosureTarget.shared.register(deviceSwitch) { [weak self] in
            guard let self, let recorded = self.recordedDevice else { return }
            let on = self.deviceSwitch.state == .on
            self.change { $0.device = on ? recorded : nil }
        }
        deviceSwatches = PhoneFrameColor.allCases.map { color in
            let swatch = SwatchButton(color: color.color, name: color.title, side: 20)
            RecUI.identify(swatch, "video.look.device.\(color)")
            ClosureTarget.shared.register(swatch) { [weak self] in
                guard let self, let recorded = self.recordedDevice else { return }
                self.change { $0.device = RecordingEvents.Device(recorded.phoneKind, frame: color) }
            }
            return (color, swatch)
        }
        deviceColors.setAccessibilityElement(true)
        deviceColors.setAccessibilityRole(.group)
        deviceColors.setAccessibilityLabel(L("Frame color"))

        let saveDefault = EditorPillButton(L("Use for New Recordings"), target: nil, action: #selector(ClosureTarget.fire(_:)))
        saveDefault.dashed = true
        saveDefault.toolTip = L("New recordings open in the editor with this look")
        RecUI.identify(saveDefault, "video.look.saveDefault")
        ClosureTarget.shared.register(saveDefault) { [weak self] in self?.onSaveDefault?() }

        pointerSwitch.setAccessibilityLabel(L("Show Pointer"))
        RecUI.identify(pointerSwitch, "video.pointer.show")
        ClosureTarget.shared.register(pointerSwitch) { [weak self] in
            guard let self else { return }
            var style = self.cursor ?? VideoCursorStyle()
            style.shows = self.pointerSwitch.state == .on
            self.cursor = style
            self.onCursor?(style.shows ? style : nil, false)
            self.refreshPointer(.drawable)
        }
        pointerSize.onChange = { [weak self] value, continuous in self?.changeCursor(continuous: continuous) { $0.size = value } }
        pointerSmoothing.onChange = { [weak self] value, continuous in self?.changeCursor(continuous: continuous) { $0.smoothing = value } }
        pointerIdle.font = Theme.font(13)
        RecUI.identify(pointerIdle, "video.pointer.idle")
        ClosureTarget.shared.register(pointerIdle) { [weak self] in
            guard let self else { return }
            self.changeCursor { $0.hidesWhenIdle = self.pointerIdle.state == .on }
        }
        pointerPulse.font = Theme.font(13)
        RecUI.identify(pointerPulse, "video.pointer.pulse")
        ClosureTarget.shared.register(pointerPulse) { [weak self] in
            guard let self else { return }
            self.changeCursor { $0.pulsesOnClick = self.pointerPulse.state == .on }
        }
        pointerEnding.font = Theme.font(13)
        pointerEnding.addItems(withTitles: VideoPointerEnding.allCases.map(\.name))
        pointerEnding.setAccessibilityLabel(L("At the End"))
        pointerEnding.toolTip = L("Back to Start lets the video loop without the pointer jumping")
        RecUI.identify(pointerEnding, "video.pointer.ending")
        ClosureTarget.shared.register(pointerEnding) { [weak self] in
            guard let self, VideoPointerEnding.allCases.indices.contains(self.pointerEnding.indexOfSelectedItem) else { return }
            let ending = VideoPointerEnding.allCases[self.pointerEnding.indexOfSelectedItem]
            self.changeCursor { $0.ending = ending }
        }
        ringsSwitch.setAccessibilityLabel(L("Show Click Rings"))
        ringsSwitch.toolTip = L("Draws a ring at each click, as Recording Settings can while recording")
        RecUI.identify(ringsSwitch, "video.clicks.show")
        ClosureTarget.shared.register(ringsSwitch) { [weak self] in
            guard let self else { return }
            self.setRings(self.ringsSwitch.state == .on ? VideoClickStyle(color: self.ringColor) : nil)
        }
        ringSwatches = RecordingClickColors.all.enumerated().map { index, entry in
            let swatch = SwatchButton(color: NSColor(hexString: entry.hex) ?? .systemYellow, name: entry.name, side: 20)
            RecUI.identify(swatch, "video.clicks.color.\(index)")
            ClosureTarget.shared.register(swatch) { [weak self] in
                self?.ringColor = entry.hex
                self?.setRings(VideoClickStyle(color: entry.hex))
            }
            return swatch
        }
        motionBlur.onChange = { [weak self] value, continuous in self?.onMotionBlur?(value, continuous) }
        clickSounds.font = Theme.font(13)
        clickSounds.toolTip = L("Plays a soft click at each recorded click")
        RecUI.identify(clickSounds, "video.clicks.sound")
        ClosureTarget.shared.register(clickSounds) { [weak self] in
            guard let self else { return }
            self.onClickSounds?(self.clickSounds.state == .on)
        }
        keysSwitch.setAccessibilityLabel(L("Show Keys"))
        keysSwitch.toolTip = L("Draws the keys pressed while recording in a card over the video")
        RecUI.identify(keysSwitch, "video.keys.show")
        ClosureTarget.shared.register(keysSwitch) { [weak self] in
            guard let self else { return }
            self.keys = self.keysSwitch.state == .on ? (self.keys ?? VideoKeysStyle()) : nil
            self.onKeys?(self.keys, false)
            self.refreshKeys(.drawable)
        }
        keysSize.onChange = { [weak self] value, continuous in self?.changeKeys(continuous: continuous) { $0.size = value } }
        keysPosition = VideoInspector.segmented(VideoKeysStyle.Position.allCases.map(\.name), identifier: "video.keys.position", label: L("Position")) { [weak self] index in
            guard VideoKeysStyle.Position.allCases.indices.contains(index) else { return }
            self?.changeKeys { $0.position = VideoKeysStyle.Position.allCases[index] }
        }
        buildCamera()
        ringColors.setAccessibilityElement(true)
        ringColors.setAccessibilityRole(.group)
        ringColors.setAccessibilityLabel(L("Click ring color"))
        pointerViews = [pointerTitle, pointerNote, pointerRow, pointerSize, pointerSmoothing, pointerIdle, pointerPulse, pointerEndingRow, ringsRow, ringColors, clickSounds]

        let stack = NSStackView.vertical([
            VideoInspector.group(L("Presets"), [presets, savedPresetsButton]),
            background,
            VideoInspector.group(L("Shape"), [aspectControl, NSStackView.horizontal([makeLabel(L("Framing"), size: 13), Spacer(), framingPopup], spacing: 8)]),
            VideoInspector.group(L("Crop"), [cropPad, cropRow, cropNote]),
            deviceRow, deviceColors,
            padding, roundness, shadowRow, saveDefault,
            pointerTitle, pointerNote, pointerRow, pointerSize, pointerSmoothing, pointerIdle, pointerPulse, pointerEndingRow, ringsRow, ringColors, clickSounds,
            keysTitle, keysNote, keysRow, keysSize, keysPositionRow,
            cameraTitle, cameraRow, cameraShape, cameraSize, cameraZoomed, cameraCornerRow, cameraMirror, cameraNote,
            motionTitle, motionBlur, motionNote
        ], spacing: 16)
        stack.setCustomSpacing(8, after: cameraTitle)
        stack.setCustomSpacing(10, after: cameraRow)
        stack.setCustomSpacing(10, after: cameraMirror)
        stack.setCustomSpacing(26, after: cameraNote)
        stack.setCustomSpacing(26, after: clickSounds)
        stack.setCustomSpacing(8, after: keysTitle)
        stack.setCustomSpacing(10, after: keysRow)
        stack.setCustomSpacing(26, after: keysPositionRow)
        stack.setCustomSpacing(8, after: motionTitle)
        stack.setCustomSpacing(8, after: motionBlur)
        stack.setCustomSpacing(8, after: pointerIdle)
        stack.setCustomSpacing(8, after: pointerTitle)
        stack.setCustomSpacing(10, after: pointerRow)
        stack.setCustomSpacing(10, after: ringsRow)
        stack.setCustomSpacing(26, after: saveDefault)
        stack.setCustomSpacing(10, after: deviceRow)
        for view in stack.arrangedSubviews where ![saveDefault, pointerIdle, pointerPulse, ringColors, clickSounds, cameraMirror, deviceColors].contains(where: { $0 === view }) {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        cropPad.heightAnchor.constraint(equalTo: cropPad.widthAnchor, multiplier: 9.0 / 16.0).isActive = true
        VideoInspector.scrolling(stack, in: self)
    }

    /// The crop (nil keeps all of the recording) over `frame`, the recording's picture, of a recording `source` pixels big.
    func refreshCrop(_ crop: CGRect?, frame: CGImage?, source: CGSize) {
        self.source = source
        cropPad.image = frame
        cropPad.pictureSize = source
        cropPad.area = VideoCrop.normalized(crop) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        cropSize.stringValue = Format.pixels(VideoCrop.pixels(crop, of: source).size)
        cropReset.isEnabled = VideoCrop.normalized(crop) != nil
    }

    /// `canRing`: the recording has clicks, and no rings in its picture. `clickSounds`: whether clicks sound; nil for a
    /// recording without clicks. `keysState`: whether keys were recorded apart from the picture. `bubble`: the camera's,
    /// nil for a recording without the camera beside it, on a `canvas` of that shape. `device`: the phone a phone
    /// recording was made of, nil for any other.
    func refresh(look: VideoLook, cursor: VideoCursorStyle?, pointer: Pointer, rings: VideoClickStyle?, canRing: Bool, clickSounds: Bool?,
                 keys: VideoKeysStyle?, keysState: Pointer, motionBlur: Double, bubble: VideoBubble? = nil, canvas: CGSize = CGSize(width: 16, height: 9),
                 device: RecordingEvents.Device? = nil) {
        recordedDevice = device
        self.motionBlur.set(motionBlur)
        self.bubble = bubble
        self.canvas = canvas
        refreshCamera()
        self.keys = keys
        refreshKeys(keysState)
        self.look = look
        self.cursor = cursor
        self.rings = rings
        if let rings { ringColor = rings.color }
        for (index, button) in presetButtons.enumerated() {
            var preset = VideoLook.presets[index].look
            preset.aspect = look.aspect
            preset.device = look.device
            preset.framing = look.framing
            button.isChosen = preset == look
        }
        deviceRow.isHidden = device == nil
        deviceColors.isHidden = device == nil
        deviceSwitch.state = look.device != nil ? .on : .off
        for (color, swatch) in deviceSwatches {
            swatch.isChosen = look.device?.frameColor == RecordingEvents.Device(.iPhone, frame: color).frameColor
            swatch.isEnabled = look.device != nil
            swatch.alphaValue = look.device != nil ? 1 : 0.4
        }
        // A device frame has the phone's corners.
        roundness.isHidden = look.device != nil
        let chosen = VideoBackdrop.resolve(look.background)?.id
        for swatch in swatches { swatch.isChosen = swatch.backdrop?.id == chosen }
        customSwatch.isSelectedState = chosen != nil && VideoBackdrop.all.allSatisfy { $0.id != chosen }
        aspectControl.selectedSegment = VideoAspect.allCases.firstIndex(of: look.aspect) ?? 0
        framingPopup.selectItem(at: VideoFraming.allCases.firstIndex(of: look.framing) ?? 0)
        framingPopup.isEnabled = look.device == nil
        padding.set(look.padding)
        roundness.set(look.roundness)
        shadowRow.set(look.shadow)
        refreshPointer(pointer)
        refreshRings(canRing)
        self.clickSounds.isHidden = clickSounds == nil
        self.clickSounds.state = clickSounds == true ? .on : .off
        pointerTitle.isHidden = pointer == .none && !canRing && clickSounds == nil
    }

    private func refreshRings(_ canRing: Bool) {
        ringsRow.isHidden = !canRing
        ringColors.isHidden = !canRing
        ringsSwitch.state = rings != nil ? .on : .off
        for (index, swatch) in ringSwatches.enumerated() {
            swatch.isChosen = RecordingClickColors.all[index].hex.caseInsensitiveCompare(ringColor) == .orderedSame
            swatch.isEnabled = rings != nil
            swatch.alphaValue = rings != nil ? 1 : 0.4
        }
    }

    private func setRings(_ style: VideoClickStyle?) {
        rings = style
        refreshRings(true)
        onRings?(style)
    }

    private func refreshKeys(_ state: Pointer) {
        let drawable = state == .drawable
        switch state {
        case .none: keysNote.stringValue = L("To show keys here, turn on Show keystrokes in Recording Settings before you record.")
        case .inVideo: keysNote.stringValue = L("The keys are part of this recording's picture.")
        case .drawable: keysNote.stringValue = L("Click a key on the timeline to leave it out.")
        }
        keysNote.isHidden = drawable && keys == nil
        for view in [keysRow, keysSize, keysPositionRow] as [NSView] { view.isHidden = !drawable }
        keysSwitch.state = keys != nil ? .on : .off
        keysSize.isEnabled = keys != nil
        keysPosition.isEnabled = keys != nil
        keysSize.set((keys ?? VideoKeysStyle()).size)
        keysPosition.selectedSegment = VideoKeysStyle.Position.allCases.firstIndex(of: (keys ?? VideoKeysStyle()).position) ?? 0
    }

    private func buildCamera() {
        cameraSwitch.setAccessibilityLabel(L("Show Camera"))
        cameraSwitch.toolTip = L("Draws the camera recorded with the video in a bubble over it")
        RecUI.identify(cameraSwitch, "video.camera.show")
        ClosureTarget.shared.register(cameraSwitch) { [weak self] in
            guard let self else { return }
            self.changeBubble { $0.shows = self.cameraSwitch.state == .on }
        }
        cameraShape = VideoInspector.segmented([L("Circle"), L("Rounded Rectangle")], identifier: "video.camera.shape", label: L("Camera Shape")) { [weak self] index in
            self?.changeBubble { $0.shape = index == 0 ? .circle : .roundedRect; $0.cornerRadius = nil }
        }
        cameraSize.onChange = { [weak self] value, continuous in
            self?.changeBubble(continuous: continuous) { bubble in
                // One in a corner stays in it.
                let corner = bubble.corner(canvas: self?.canvas ?? .zero)
                bubble.size = value
                if let corner, let canvas = self?.canvas { bubble.center = bubble.place(in: corner, canvas: canvas) }
            }
        }
        cameraZoomed.onChange = { [weak self] value, continuous in self?.changeBubble(continuous: continuous) { $0.zoomedSize = value } }
        let corners = VideoBubble.Corner.allCases
        cameraCorner = NSSegmentedControl(images: corners.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.name) ?? NSImage() },
                                          trackingMode: .selectOne, target: nil, action: nil)
        cameraCorner.segmentDistribution = .fillEqually
        cameraCorner.setAccessibilityLabel(L("Corner"))
        for (index, corner) in corners.enumerated() { cameraCorner.setToolTip(corner.name, forSegment: index) }
        RecUI.identify(cameraCorner, "video.camera.corner")
        ClosureTarget.shared.register(cameraCorner) { [weak self] in
            guard let self, corners.indices.contains(self.cameraCorner.selectedSegment) else { return }
            let corner = corners[self.cameraCorner.selectedSegment], canvas = self.canvas
            self.changeBubble { $0.center = $0.place(in: corner, canvas: canvas) }
        }
        cameraMirror.font = Theme.font(13)
        cameraMirror.toolTip = L("Shows the camera as a mirror does, as the bubble did while recording")
        RecUI.identify(cameraMirror, "video.camera.mirror")
        ClosureTarget.shared.register(cameraMirror) { [weak self] in
            guard let self else { return }
            self.changeBubble { $0.mirrors = self.cameraMirror.state == .on }
        }
        cameraViews = [cameraTitle, cameraRow, cameraShape, cameraSize, cameraZoomed, cameraCornerRow, cameraMirror, cameraNote]
    }

    private func refreshCamera() {
        cameraViews.forEach { $0.isHidden = bubble == nil }
        guard let bubble else { return }
        cameraSwitch.state = bubble.shows ? .on : .off
        for control in [cameraShape, cameraCorner, cameraMirror] as [NSControl] { control.isEnabled = bubble.shows }
        cameraSize.isEnabled = bubble.shows
        cameraZoomed.isEnabled = bubble.shows
        cameraShape.selectedSegment = bubble.shape == .circle ? 0 : 1
        cameraSize.set(bubble.size)
        cameraZoomed.set(bubble.zoomedSize)
        cameraCorner.selectedSegment = bubble.corner(canvas: canvas)?.rawValue ?? -1
        cameraMirror.state = bubble.mirrors ? .on : .off
    }

    private func changeBubble(continuous: Bool = false, _ body: (inout VideoBubble) -> Void) {
        guard var style = bubble else { return }
        body(&style)
        bubble = style
        refreshCamera()
        onBubble?(style, continuous)
    }

    private func changeKeys(continuous: Bool = false, _ body: (inout VideoKeysStyle) -> Void) {
        var style = keys ?? VideoKeysStyle()
        body(&style)
        keys = style
        onKeys?(style, continuous)
    }

    private func refreshPointer(_ pointer: Pointer) {
        pointerNote.isHidden = pointer != .inVideo
        let drawable = pointer == .drawable
        let style = cursor ?? VideoCursorStyle()
        let shows = cursor?.shows == true
        pointerRow.isHidden = !drawable
        pointerSwitch.state = shows ? .on : .off
        for view in [pointerSize, pointerSmoothing] { view.isHidden = !drawable; view.isEnabled = shows }
        for view in [pointerIdle, pointerPulse, pointerEndingRow] { view.isHidden = !drawable }
        for control in [pointerIdle, pointerPulse, pointerEnding] as [NSControl] { control.isEnabled = shows }
        pointerIdle.state = style.hidesWhenIdle ? .on : .off
        pointerPulse.state = style.pulsesOnClick ? .on : .off
        pointerEnding.selectItem(at: VideoPointerEnding.allCases.firstIndex(of: style.ending) ?? 0)
        pointerSize.set(style.size)
        pointerSmoothing.set(style.smoothing)
    }

    private func change(continuous: Bool = false, _ body: (inout VideoLook) -> Void) {
        var next = look
        body(&next)
        look = next.validated()
        onLook?(look, continuous)
    }

    private func changeCursor(continuous: Bool = false, _ body: (inout VideoCursorStyle) -> Void) {
        var style = cursor ?? VideoCursorStyle()
        body(&style)
        cursor = style
        onCursor?(style.shows ? style : nil, continuous)
    }

    private func choosePreset(_ index: Int) {
        let aspect = look.aspect, device = look.device, framing = look.framing
        change { $0 = VideoLook.presets[index].look; $0.aspect = aspect; $0.device = device; $0.framing = framing }
    }

    @objc private func showSavedPresets(_ sender: NSView) {
        let menu = NSMenu()
        @discardableResult
        func item(_ title: String, _ action: Selector, tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self; item.tag = tag
            menu.addItem(item)
            return item
        }
        item(L("Save Preset…"), #selector(saveLookPreset))
        item(L("Import Preset…"), #selector(importLookPreset))
        item(L("Export Preset…"), #selector(exportLookPreset))
        let saved = AppSettings.shared.videoLookPresets
        if !saved.isEmpty {
            menu.addItem(.separator())
            for (index, preset) in saved.enumerated() { item(preset.name, #selector(chooseSavedPreset(_:)), tag: index) }
            let delete = NSMenuItem(title: L("Delete Preset"), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for (index, preset) in saved.enumerated() {
                let entry = NSMenuItem(title: preset.name, action: #selector(deleteLookPreset(_:)), keyEquivalent: "")
                entry.target = self; entry.tag = index; submenu.addItem(entry)
            }
            delete.submenu = submenu; menu.addItem(delete)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func saveLookPreset() {
        let alert = NSAlert()
        alert.messageText = L("Save Preset")
        let field = NSTextField(string: L("Preset %d", AppSettings.shared.videoLookPresets.count + 1))
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        field.setAccessibilityLabel(L("Preset Name"))
        alert.accessoryView = field
        alert.addButton(withTitle: L("Save")); alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        let save: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { try VideoLookPreset.save(name: field.stringValue, look: self.look) } catch { CaptureUI.show(error) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: save) } else { save(alert.runModal()) }
    }

    @objc private func importLookPreset() {
        AppearancePreset.choose(in: window, screenshot: false) { [weak self] preset in
            if let look = preset.video { self?.change { $0 = look } }
        }
    }

    @objc private func exportLookPreset() { AppearancePreset(name: L("Look"), video: look).export(in: window) }

    @objc private func chooseSavedPreset(_ sender: NSMenuItem) {
        let saved = AppSettings.shared.videoLookPresets
        guard saved.indices.contains(sender.tag) else { return }
        change { $0 = saved[sender.tag].look }
    }

    @objc private func deleteLookPreset(_ sender: NSMenuItem) {
        var saved = AppSettings.shared.videoLookPresets
        guard saved.indices.contains(sender.tag) else { return }
        saved.remove(at: sender.tag)
        AppSettings.shared.videoLookPresets = saved
    }

    /// A background on a bare look also brings padding, corners and a shadow, so it shows at once.
    private func chooseBackground(_ id: String?, continuous: Bool = false) {
        change(continuous: continuous) { look in
            look.background = id
            if id != nil, look.padding == 0, look.roundness == 0, look.shadow == 0 {
                look.padding = 0.06; look.roundness = 0.4; look.shadow = 0.5
            }
        }
    }

    /// Whether the shared color panel reports to this pane.
    private var ownsColorPanel = false
    /// Saves the color once the panel stops changing it.
    private var colorCommit: DispatchWorkItem?

    private func openColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = VideoBackdrop.resolve(look.background)?.nsColors.first ?? .white
        panel.setTarget(self)
        panel.setAction(#selector(colorChosen(_:)))
        ownsColorPanel = true
        panel.orderFront(nil)
    }

    /// The panel reports every step of a drag in its wheel: each shows at once, and the color is saved (one step to
    /// undo) when it rests.
    @objc private func colorChosen(_ sender: NSColorPanel) {
        chooseBackground((sender.color.usingColorSpace(.sRGB) ?? sender.color).hexString, continuous: true)
        colorCommit?.cancel()
        let commit = DispatchWorkItem { [weak self] in self?.commitColor() }
        colorCommit = commit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: commit)
    }

    private func commitColor() {
        guard colorCommit != nil else { return }
        colorCommit?.cancel()
        colorCommit = nil
        onLook?(look, false)
    }

    /// The color panel no longer reports to a pane that is going away.
    func releaseColorPanel() {
        commitColor()
        guard ownsColorPanel else { return }
        ownsColorPanel = false
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
    }
}

extension VideoBubble.Corner {
    var name: String {
        switch self {
        case .topLeft: L("Top Left")
        case .topRight: L("Top Right")
        case .bottomLeft: L("Bottom Left")
        case .bottomRight: L("Bottom Right")
        }
    }
    var symbol: String {
        switch self {
        case .topLeft: "arrow.up.left"
        case .topRight: "arrow.up.right"
        case .bottomLeft: "arrow.down.left"
        case .bottomRight: "arrow.down.right"
        }
    }
}

// MARK: - Zoom

/// The chosen zoom's level and aim, adding zooms, and the zooms made from the clicks.
final class VideoZoomPane: NSView {
    var onScale: ((Double, Bool) -> Void)?
    /// The point zoomed on (nil follows the pointer), and whether it is still being dragged.
    var onFocus: ((CGPoint?, Bool) -> Void)?
    var onDelete: (() -> Void)?
    var onAdd: (() -> Void)?
    var onAutomatic: (() -> Void)?
    var onRemoveAll: (() -> Void)?
    /// How the chosen zoom moves in and out; nil moves it as all the others.
    var onMotion: ((VideoZoomMotion?) -> Void)?
    /// How zooms without their own motion move.
    var onAllMotion: ((VideoZoomMotion) -> Void)?

    private let title = VideoInspector.heading(L("Zoom"))
    private let range = makeLabel("", size: 12, color: Theme.secondaryText)
    private let level = VideoSliderRow(L("Level"), range: VideoZoom.scales, identifier: "video.zoom.level") { VideoEditorFormat.zoomScale($0) }
    private var aimControl: NSSegmentedControl!
    private let pad = VideoFocusPad()
    private let padNote = VideoInspector.note(L("Click or drag on the picture to choose where the zoom points."))
    private let motionPopup = NSPopUpButton()
    private let deleteButton = ENButton(L("Delete Zoom"), style: .secondary, size: .small, symbol: "trash")
    private let emptyNote = VideoInspector.note(L("Choose a zoom on the timeline to change it, or click the zoom lane to add one."))
    private var allMotionControl: NSSegmentedControl!
    private let allMotionNote = VideoInspector.note(L("How zooms move in and out. Zooms from clicks are fully in a moment before each click."))
    private let addButton = ENButton(L("Add Zoom at Playhead"), style: .secondary, symbol: "plus.magnifyingglass")
    private let autoNote = VideoInspector.note("")
    private let autoButton = ENButton(L("Zoom on Clicks"), style: .secondary, symbol: "cursorarrow.click")
    private let removeAllButton = ENButton(L("Remove All Zooms"), style: .link)
    private var selectedViews: [NSView] = []

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        range.font = Theme.mono(12)
        RecUI.identify(range, "video.zoom.range")
        level.onChange = { [weak self] value, continuous in self?.onScale?(value, continuous) }
        aimControl = VideoInspector.segmented([L("Follow Pointer"), L("Fixed Point")], identifier: "video.zoom.aim", label: L("Aim")) { [weak self] index in
            guard let self else { return }
            self.onFocus?(index == 0 ? nil : self.pad.focus, false)
        }
        pad.onChange = { [weak self] point, finished in self?.onFocus?(point, !finished) }
        RecUI.identify(pad, "video.zoom.point")
        motionPopup.font = Theme.font(13)
        motionPopup.setAccessibilityLabel(L("Motion"))
        RecUI.identify(motionPopup, "video.zoom.motion")
        ClosureTarget.shared.register(motionPopup) { [weak self] in
            guard let self else { return }
            self.onMotion?((self.motionPopup.selectedItem?.representedObject as? String).flatMap(VideoZoomMotion.init(rawValue:)))
        }
        allMotionControl = VideoInspector.segmented(VideoZoomMotion.allCases.map(\.name), identifier: "video.zoom.allMotion", label: L("Motion")) { [weak self] index in
            guard VideoZoomMotion.allCases.indices.contains(index) else { return }
            self?.onAllMotion?(VideoZoomMotion.allCases[index])
        }
        RecUI.identify(deleteButton, "video.zoom.delete")
        ClosureTarget.shared.register(deleteButton) { [weak self] in self?.onDelete?() }
        deleteButton.toolTip = L("Delete Zoom") + " (⌫)"
        addButton.shortcutHint = "Z"
        addButton.toolTip = L("Add Zoom at Playhead") + " (Z)"
        RecUI.identify(addButton, "video.zoom.add")
        ClosureTarget.shared.register(addButton) { [weak self] in self?.onAdd?() }
        RecUI.identify(autoButton, "video.zoom.auto")
        ClosureTarget.shared.register(autoButton) { [weak self] in self?.onAutomatic?() }
        RecUI.identify(removeAllButton, "video.zoom.removeAll")
        ClosureTarget.shared.register(removeAllButton) { [weak self] in self?.onRemoveAll?() }
        RecUI.identify(autoNote, "video.zoom.autoNote")

        let aim = VideoInspector.group(L("Aim"), [aimControl])
        let motion = VideoInspector.group(L("Motion"), [motionPopup])
        let header = NSStackView.vertical([title, range], spacing: 2)
        selectedViews = [header, level, aim, pad, padNote, motion, deleteButton]
        let line = VideoEditorDivider()
        let all = VideoInspector.group(L("All Zooms"), [allMotionControl, allMotionNote])
        let automatic = VideoInspector.group(L("Automatic Zoom"), [autoNote, autoButton, removeAllButton])
        let stack = NSStackView.vertical([header, level, aim, pad, padNote, motion, deleteButton, emptyNote, addButton, line, all, automatic], spacing: 14)
        stack.setCustomSpacing(8, after: pad)
        stack.setCustomSpacing(20, after: deleteButton)
        stack.setCustomSpacing(18, after: addButton)
        stack.setCustomSpacing(18, after: line)
        stack.setCustomSpacing(18, after: all)
        for view in [level, aim, pad, padNote, motion, emptyNote, addButton, line, all, automatic] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        pad.heightAnchor.constraint(equalTo: pad.widthAnchor, multiplier: 9.0 / 16.0).isActive = true
        VideoInspector.scrolling(stack, in: self)
    }

    /// `clicks` is the number of recorded clicks, nil for a recording made without events; `motion` is how zooms
    /// without their own move.
    /// `kept` is the part of the recording kept by the crop, which the zoom moves over.
    func refresh(selected: VideoZoom?, count: Int, clicks: Int?, followsPointer: Bool, frame: CGImage?, motion: VideoZoomMotion,
                 kept: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        allMotionControl.selectedSegment = VideoZoomMotion.allCases.firstIndex(of: motion) ?? 0
        selectedViews.forEach { $0.isHidden = selected == nil }
        emptyNote.isHidden = selected != nil
        if let selected {
            title.stringValue = selected.isAutomatic ? L("Zoom from Clicks") : L("Zoom")
            range.stringValue = VideoEditorFormat.clock(selected.start, digits: 1) + " – " + VideoEditorFormat.clock(selected.end, digits: 1)
            level.set(selected.scale)
            aimControl.setEnabled(followsPointer || selected.focus == nil, forSegment: 0)
            aimControl.selectedSegment = selected.focus == nil ? 0 : 1
            pad.focus = selected.focus ?? CGPoint(x: 0.5, y: 0.5)
            pad.scale = selected.scale
            pad.kept = kept
            pad.image = frame
            pad.isHidden = selected.focus == nil
            padNote.isHidden = selected.focus == nil
            motionPopup.removeAllItems()
            motionPopup.addItem(withTitle: L("Like All Zooms (%@)", motion.name))
            motionPopup.menu?.addItem(.separator())
            for option in VideoZoomMotion.allCases {
                motionPopup.addItem(withTitle: option.name)
                motionPopup.lastItem?.representedObject = option.rawValue
            }
            motionPopup.selectItem(at: selected.motion.flatMap { VideoZoomMotion.allCases.firstIndex(of: $0) }.map { $0 + 2 } ?? 0)
        }
        switch clicks {
        case nil: autoNote.stringValue = L("This recording was made without click data, so zooms can't be made for it automatically.")
        case 0?: autoNote.stringValue = L("No clicks were recorded.")
        case let count?: autoNote.stringValue = count == 1 ? L("1 click was recorded.") : L("%d clicks were recorded.", count)
        }
        autoButton.isEnabled = (clicks ?? 0) > 0
        removeAllButton.isEnabled = count > 0
    }
}

// MARK: - Speed

/// The chosen speed-up's rate, adding speed-ups, and how much shorter they make the video.
final class VideoSpeedPane: NSView {
    var onRate: ((Double) -> Void)?
    var onDelete: (() -> Void)?
    var onAdd: (() -> Void)?
    var onRemoveAll: (() -> Void)?
    /// Speeds up the recorded typing not sped up yet.
    var onTyping: (() -> Void)?

    private let title = VideoInspector.heading(L("Speed-Up"))
    private let range = makeLabel("", size: 12, color: Theme.secondaryText)
    private var rateControl: NSSegmentedControl!
    private let played = makeLabel("", size: 12, color: Theme.text)
    private let soundNote = VideoInspector.note(L("Sound is left out while sped up."))
    private let deleteButton = ENButton(L("Remove Speed-Up"), style: .secondary, size: .small, symbol: "trash")
    private let emptyNote = VideoInspector.note(L("Speed up the slow parts, such as waiting or typing. Choose a speed-up on the timeline to change it, or click the speed lane to add one."))
    private let addButton = ENButton(L("Speed Up at Playhead"), style: .secondary, symbol: "hare")
    private let summary = VideoInspector.note("")
    private let removeAllButton = ENButton(L("Remove All Speed-Ups"), style: .link)
    private let typingNote = VideoInspector.note("")
    private let typingButton = ENButton(L("Speed Up Typing"), style: .secondary, symbol: "keyboard")
    private lazy var typingGroup = VideoInspector.group(L("Typing"), [typingNote, typingButton])
    private var selectedViews: [NSView] = []

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        range.font = Theme.mono(12)
        RecUI.identify(range, "video.speed.range")
        rateControl = VideoInspector.segmented(VideoSpeed.rates.map(VideoEditorFormat.zoomScale), identifier: "video.speed.rate", label: L("Speed")) { [weak self] index in
            guard VideoSpeed.rates.indices.contains(index) else { return }
            self?.onRate?(VideoSpeed.rates[index])
        }
        RecUI.identify(played, "video.speed.played")
        RecUI.identify(deleteButton, "video.speed.delete")
        ClosureTarget.shared.register(deleteButton) { [weak self] in self?.onDelete?() }
        deleteButton.toolTip = L("Remove Speed-Up") + " (⌫)"
        addButton.shortcutHint = "S"
        addButton.toolTip = L("Speed Up at Playhead") + " (S)"
        RecUI.identify(addButton, "video.speed.add")
        ClosureTarget.shared.register(addButton) { [weak self] in self?.onAdd?() }
        RecUI.identify(summary, "video.speed.summary")
        RecUI.identify(removeAllButton, "video.speed.removeAll")
        ClosureTarget.shared.register(removeAllButton) { [weak self] in self?.onRemoveAll?() }
        RecUI.identify(typingNote, "video.speed.typingNote")
        RecUI.identify(typingButton, "video.speed.typing")
        typingButton.toolTip = L("Plays each part of typing longer than 2 seconds at 2×")
        ClosureTarget.shared.register(typingButton) { [weak self] in self?.onTyping?() }

        let header = NSStackView.vertical([title, range], spacing: 2)
        let rate = VideoInspector.group(L("Speed"), [rateControl, played])
        selectedViews = [header, rate, soundNote, deleteButton]
        let line = VideoEditorDivider()
        let all = VideoInspector.group(L("All Speed-Ups"), [summary, removeAllButton])
        let stack = NSStackView.vertical([header, rate, soundNote, deleteButton, emptyNote, addButton, typingGroup, line, all], spacing: 14)
        stack.setCustomSpacing(20, after: deleteButton)
        stack.setCustomSpacing(18, after: addButton)
        stack.setCustomSpacing(18, after: typingGroup)
        stack.setCustomSpacing(18, after: line)
        for view in [rate, soundNote, emptyNote, addButton, typingGroup, line, all] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        VideoInspector.scrolling(stack, in: self)
    }

    /// `shortened`: how much shorter all the speed-ups make the video. `typing`: the parts of recorded typing not sped
    /// up yet.
    func refresh(selected: VideoSpeed?, count: Int, shortened: TimeInterval, typing: Int = 0) {
        typingGroup.isHidden = typing == 0
        typingNote.stringValue = typing == 1 ? L("1 part of typing isn't sped up yet.") : L("%d parts of typing aren't sped up yet.", typing)
        selectedViews.forEach { $0.isHidden = selected == nil }
        emptyNote.isHidden = selected != nil
        if let selected {
            range.stringValue = VideoEditorFormat.clock(selected.start, digits: 1) + " – " + VideoEditorFormat.clock(selected.end, digits: 1)
            rateControl.selectedSegment = VideoSpeed.rates.firstIndex { abs($0 - selected.rate) < 0.001 } ?? -1
            let length = selected.end - selected.start
            played.stringValue = L("Plays in %@ instead of %@", VideoEditorFormat.clock(length / selected.rate, digits: 1), VideoEditorFormat.clock(length, digits: 1))
        }
        let less = VideoEditorFormat.clock(shortened, digits: 1)
        switch count {
        case 0: summary.stringValue = L("Nothing is sped up.")
        case 1: summary.stringValue = L("1 speed-up makes the video %@ shorter.", less)
        default: summary.stringValue = L("%d speed-ups make the video %@ shorter.", count, less)
        }
        removeAllButton.isEnabled = count > 0
    }
}

/// The sound: how loud the microphone and the system sound play, and the voice evened out and with its noise taken
/// out.
final class VideoSoundPane: NSView {
    /// The track, its volume, and whether the drag goes on.
    var onVolume: ((RecordingAudioRole, Double, Bool) -> Void)?
    var onEvenOut: ((Bool) -> Void)?
    var onReduceNoise: ((Bool) -> Void)?

    /// What the voice's processing is doing.
    enum Voice: Equatable {
        case idle
        /// Measuring the voice, or taking out its noise (0 to 1).
        case measuring, reducing(Double)
        /// Even Out Voice changes the voice by this many dB.
        case evened(Double)
        /// No voice was heard: nothing to even out.
        case silent
        case failed(String)
    }

    private let emptyNote = VideoInspector.note(L("This recording has no sound."))
    private let microphoneTitle = VideoInspector.caption(L("Microphone"))
    private let microphoneVolume = VideoSliderRow(L("Volume"), range: VideoVoice.volumes, identifier: "video.sound.microphoneVolume") { "\(Int(($0 * 100).rounded()))%" }
    private let evenOutSwitch = NSSwitch()
    private lazy var evenOutRow = NSStackView.horizontal([makeLabel(L("Even Out Voice"), size: 13), Spacer(), evenOutSwitch], spacing: 8)
    private let evenOutNote = VideoInspector.note("")
    private let noiseSwitch = NSSwitch()
    private lazy var noiseRow = NSStackView.horizontal([makeLabel(L("Reduce Noise"), size: 13), Spacer(), noiseSwitch], spacing: 8)
    private let noiseNote = VideoInspector.note("")
    private let line = VideoEditorDivider()
    private let systemTitle = VideoInspector.caption(L("System Audio"))
    private let systemVolume = VideoSliderRow(L("Volume"), range: VideoVoice.volumes, identifier: "video.sound.systemVolume") { "\(Int(($0 * 100).rounded()))%" }
    private var content: NSStackView?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        microphoneVolume.onChange = { [weak self] value, continuous in self?.onVolume?(.microphone, value, continuous) }
        systemVolume.onChange = { [weak self] value, continuous in self?.onVolume?(.systemAudio, value, continuous) }
        microphoneVolume.slider.setAccessibilityLabel(L("Microphone Volume"))
        systemVolume.slider.setAccessibilityLabel(L("System Audio Volume"))
        evenOutSwitch.setAccessibilityLabel(L("Even Out Voice"))
        evenOutSwitch.toolTip = L("Brings your voice to the loudness most videos and podcasts use")
        RecUI.identify(evenOutSwitch, "video.sound.evenOut")
        ClosureTarget.shared.register(evenOutSwitch) { [weak self] in
            guard let self else { return }
            self.onEvenOut?(self.evenOutSwitch.state == .on)
        }
        noiseSwitch.setAccessibilityLabel(L("Reduce Noise"))
        noiseSwitch.toolTip = L("Takes out fans, hum and other noise around your voice")
        RecUI.identify(noiseSwitch, "video.sound.reduceNoise")
        ClosureTarget.shared.register(noiseSwitch) { [weak self] in
            guard let self else { return }
            self.onReduceNoise?(self.noiseSwitch.state == .on)
        }
        RecUI.identify(evenOutNote, "video.sound.evenOutNote")
        RecUI.identify(noiseNote, "video.sound.noiseNote")
        RecUI.identify(emptyNote, "video.sound.empty")

        let stack = NSStackView.vertical([emptyNote, microphoneTitle, microphoneVolume, evenOutRow, evenOutNote, noiseRow, noiseNote, line,
                                          systemTitle, systemVolume], spacing: 14)
        stack.setCustomSpacing(8, after: microphoneTitle)
        stack.setCustomSpacing(18, after: microphoneVolume)
        stack.setCustomSpacing(6, after: evenOutRow)
        stack.setCustomSpacing(16, after: evenOutNote)
        stack.setCustomSpacing(6, after: noiseRow)
        stack.setCustomSpacing(18, after: noiseNote)
        stack.setCustomSpacing(18, after: line)
        stack.setCustomSpacing(8, after: systemTitle)
        for view in stack.arrangedSubviews where view !== microphoneTitle && view !== systemTitle {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        content = stack
        VideoInspector.scrolling(stack, in: self)
    }

    /// Adds `section` below the sound, as wide as the rest (the editor's captions).
    func addSection(_ section: NSView) {
        guard let content else { return }
        content.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    /// `microphone` and `system`: the tracks' volumes, nil for a track the recording doesn't have.
    func refresh(microphone: Double?, system: Double?, evensOut: Bool, reducesNoise: Bool, voice: Voice, noise: Voice) {
        emptyNote.isHidden = microphone != nil || system != nil
        for view in [microphoneTitle, microphoneVolume, evenOutRow, evenOutNote, noiseRow, noiseNote] as [NSView] { view.isHidden = microphone == nil }
        for view in [systemTitle, systemVolume] as [NSView] { view.isHidden = system == nil }
        line.isHidden = microphone == nil || system == nil
        if let microphone { microphoneVolume.set(microphone) }
        if let system { systemVolume.set(system) }
        evenOutSwitch.state = evensOut ? .on : .off
        noiseSwitch.state = reducesNoise ? .on : .off
        var even = L("Brings your voice to the loudness most videos and podcasts use.")
        if evensOut {
            switch voice {
            case .measuring: even += " " + L("Measuring your voice…")
            case .evened(let change) where abs(change) < 0.5: even += " " + L("It's there already.")
            case .evened(let change) where change > 0: even += " " + L("Raised by %@ dB.", String(format: "%.1f", change))
            case .evened(let change): even += " " + L("Lowered by %@ dB.", String(format: "%.1f", -change))
            case .silent: even += " " + L("No voice was heard in this recording.")
            case .failed(let message): even = message
            case .idle, .reducing: break
            }
        }
        evenOutNote.stringValue = even
        evenOutNote.textColor = { if case .failed = voice, evensOut { return Theme.warningText }; return Theme.secondaryText }()
        var quiet = L("Takes out fans, hum and other noise around your voice. It's done once, on this Mac.")
        if reducesNoise {
            switch noise {
            case .reducing(let done): quiet = L("Reducing noise… %d%%", Int((done * 100).rounded(.down)))
            case .failed(let message): quiet = message
            case .idle, .measuring, .evened, .silent: break
            }
        }
        noiseNote.stringValue = quiet
        noiseNote.textColor = { if case .failed = noise, reducesNoise { return Theme.warningText }; return Theme.secondaryText }()
    }
}

/// A small picture of the recording with a dot where the zoom points and the part it shows outlined; click or drag to
/// move it, arrow keys nudge it.
final class VideoFocusPad: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var scale = VideoZoom.defaultScale { didSet { if scale != oldValue { needsDisplay = true } } }
    /// The part of the recording the crop keeps, which the camera moves over; all of it uncropped.
    var kept = CGRect(x: 0, y: 0, width: 1, height: 1) { didSet { if kept != oldValue { needsDisplay = true } } }
    /// Fractions of the recording, origin top left.
    var focus = CGPoint(x: 0.5, y: 0.5) { didSet { needsDisplay = true; setAccessibilityValue(String(format: "%d%%, %d%%", Int(focus.x * 100), Int(focus.y * 100))) } }
    var onChange: ((CGPoint, Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Zoom Point"))
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the picture is drawn: fitted, centered.
    private var pictureRect: NSRect {
        let size = image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 16, height: 9)
        let scale = min(bounds.width / max(1, size.width), bounds.height / max(1, size.height))
        let fitted = NSSize(width: size.width * scale, height: size.height * scale)
        return NSRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = pictureRect
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        VideoEditorStyle.stage.setFill(); path.fill()
        if let image, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            path.addClip()
            context.translateBy(x: 0, y: rect.maxY + rect.minY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .medium
            context.draw(image, in: rect)
            context.restoreGState()
        }
        Theme.line.setStroke(); path.lineWidth = 1; path.stroke()
        // What the zoom shows, as the camera frames it over the part kept (the view is flipped, so fractions read from
        // the top).
        let inKept = CGPoint(x: (focus.x - kept.minX) / max(0.0001, kept.width), y: (focus.y - kept.minY) / max(0.0001, kept.height))
        let view = VideoCameraState(scale: scale, focus: inKept).visible
        let shown = CGRect(x: kept.minX + view.minX * kept.width, y: kept.minY + view.minY * kept.height, width: view.width * kept.width,
                           height: view.height * kept.height)
        let frame = NSRect(x: rect.minX + shown.minX * rect.width, y: rect.minY + shown.minY * rect.height,
                           width: shown.width * rect.width, height: shown.height * rect.height)
        let outside = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        outside.append(NSBezierPath(rect: frame))
        outside.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.45).setFill(); outside.fill()
        let outline = NSBezierPath(rect: frame.insetBy(dx: 0.75, dy: 0.75))
        outline.lineWidth = 1.5
        NSColor(white: 1, alpha: 0.85).setStroke(); outline.stroke()
        let point = NSPoint(x: rect.minX + focus.x * rect.width, y: rect.minY + focus.y * rect.height)
        NSColor(white: 0, alpha: 0.35).setFill()
        NSBezierPath(ovalIn: NSRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20)).fill()
        let ring = NSBezierPath(ovalIn: NSRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16))
        ring.lineWidth = 2
        NSColor.white.setStroke(); ring.stroke()
        VideoEditorStyle.zoomMark.setFill()
        NSBezierPath(ovalIn: NSRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)).fill()
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); move(event, finished: false) }
    override func mouseDragged(with event: NSEvent) { move(event, finished: false) }
    override func mouseUp(with event: NSEvent) { move(event, finished: true) }

    private func move(_ event: NSEvent, finished: Bool) {
        let rect = pictureRect
        let point = convert(event.locationInWindow, from: nil)
        focus = CGPoint(x: min(max((point.x - rect.minX) / max(1, rect.width), 0), 1), y: min(max((point.y - rect.minY) / max(1, rect.height), 0), 1))
        onChange?(focus, finished)
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 0.1 : 0.02
        var next = focus
        switch event.keyCode {
        case 123: next.x -= step
        case 124: next.x += step
        case 125: next.y += step
        case 126: next.y -= step
        default: super.keyDown(with: event); return
        }
        focus = CGPoint(x: min(max(next.x, 0), 1), y: min(max(next.y, 0), 1))
        onChange?(focus, true)
    }

    override var focusRingMaskBounds: NSRect { pictureRect }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: pictureRect, xRadius: 6, yRadius: 6).fill() }
}

// MARK: - Masks

/// The chosen mask: what it does, how strongly and where; adding masks and removing them all.
final class VideoMaskPane: NSView {
    var onKind: ((VideoMask.Kind) -> Void)?
    /// The amount, and whether the drag goes on.
    var onAmount: ((Double, Bool) -> Void)?
    /// The area, and whether it's still being dragged.
    var onArea: ((CGRect, Bool) -> Void)?
    var onDelete: (() -> Void)?
    var onAdd: (() -> Void)?
    var onRemoveAll: (() -> Void)?

    private let title = VideoInspector.heading(L("Mask"))
    private let range = makeLabel("", size: 12, color: Theme.secondaryText)
    private var kindControl: NSSegmentedControl!
    private let amount = VideoSliderRow(L("Amount"), range: 0...1, identifier: "video.mask.amount") { "\(Int(($0 * 100).rounded()))%" }
    private let pad = VideoAreaPad(label: L("Mask Area"), smallest: VideoMask.smallest, dimsOutside: false)
    private let padNote = VideoInspector.note(L("Drag on the picture to choose the area. A mask stays where you put it: it doesn't follow what scrolls."))
    private let deleteButton = ENButton(L("Delete Mask"), style: .secondary, size: .small, symbol: "trash")
    // Longer than the other notes: all of it shows.
    private let emptyNote = makeLabel(L("Blur or pixelate what shouldn't be seen, such as a password or an email address, or highlight a part to draw the eye. Choose a mask on the timeline to change it, or click the mask lane to add one."), size: 12, color: Theme.secondaryText, lines: 0)
    private let addButton = ENButton(L("Add Mask at Playhead"), style: .secondary, symbol: "plus.rectangle.on.rectangle")
    private let removeAllButton = ENButton(L("Remove All Masks"), style: .link)
    private var selectedViews: [NSView] = []

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        range.font = Theme.mono(12)
        RecUI.identify(range, "video.mask.range")
        let kinds = VideoMask.Kind.allCases
        kindControl = VideoInspector.segmented(kinds.map(\.name), identifier: "video.mask.kind", label: L("Mask")) { [weak self] index in
            guard kinds.indices.contains(index) else { return }
            self?.onKind?(kinds[index])
        }
        amount.onChange = { [weak self] value, continuous in self?.onAmount?(value, continuous) }
        pad.onChange = { [weak self] area, finished in self?.onArea?(area, !finished) }
        RecUI.identify(pad, "video.mask.area")
        RecUI.identify(deleteButton, "video.mask.delete")
        ClosureTarget.shared.register(deleteButton) { [weak self] in self?.onDelete?() }
        deleteButton.toolTip = L("Delete Mask") + " (⌫)"
        addButton.shortcutHint = "M"
        addButton.toolTip = L("Add Mask at Playhead") + " (M)"
        RecUI.identify(addButton, "video.mask.add")
        ClosureTarget.shared.register(addButton) { [weak self] in self?.onAdd?() }
        RecUI.identify(removeAllButton, "video.mask.removeAll")
        ClosureTarget.shared.register(removeAllButton) { [weak self] in self?.onRemoveAll?() }

        let header = NSStackView.vertical([title, range], spacing: 2)
        selectedViews = [header, kindControl, amount, pad, padNote, deleteButton]
        let line = VideoEditorDivider()
        let stack = NSStackView.vertical([header, kindControl, amount, pad, padNote, deleteButton, emptyNote, addButton, line, removeAllButton], spacing: 14)
        stack.setCustomSpacing(8, after: pad)
        stack.setCustomSpacing(20, after: deleteButton)
        stack.setCustomSpacing(18, after: addButton)
        stack.setCustomSpacing(18, after: line)
        for view in [kindControl, amount, pad, padNote, emptyNote, addButton, line] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        pad.heightAnchor.constraint(equalTo: pad.widthAnchor, multiplier: 9.0 / 16.0).isActive = true
        VideoInspector.scrolling(stack, in: self)
    }

    /// `frame` is the recording's picture at the playhead, of a recording `source` pixels big.
    func refresh(selected: VideoMask?, count: Int, frame: CGImage?, source: CGSize) {
        selectedViews.forEach { $0.isHidden = selected == nil }
        emptyNote.isHidden = selected != nil
        if let selected {
            range.stringValue = VideoEditorFormat.clock(selected.start, digits: 1) + " – " + VideoEditorFormat.clock(selected.end, digits: 1)
            kindControl.selectedSegment = VideoMask.Kind.allCases.firstIndex(of: selected.kind) ?? 0
            amount.set(selected.amount)
            pad.image = frame
            pad.pictureSize = source
            pad.area = selected.rect
            // A highlight darkens around its area, as it will in the video.
            pad.dimsOutside = selected.kind == .highlight
        }
        removeAllButton.isEnabled = count > 0
    }
}

/// The frame at the playhead made small for the inspector's pictures. Drawn full size, each frame had every pixel's
/// colour converted on the main thread whenever the playhead stopped. Safe on any thread.
enum VideoPadPicture {
    static let longestSide = 720

    static func make(_ image: CGImage) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > longestSide else { return image }
        return ScrollStitchWorker.downscale(image, width: max(1, image.width * longestSide / longest)) ?? image
    }
}

/// The recording's picture with an area on it, in fractions of the recording with the origin top left: drag inside the
/// area to move it, near its edges or corners to resize it, elsewhere to draw a new one, or click there to move it
/// there. Arrow keys move it; with ⌥ they resize it.
final class VideoAreaPad: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    /// The recording's shape, for before its picture is in.
    var pictureSize = CGSize(width: 16, height: 9) { didSet { if pictureSize != oldValue { needsDisplay = true } } }
    var area = CGRect(x: 0, y: 0, width: 1, height: 1) {
        didSet {
            guard area != oldValue else { return }
            needsDisplay = true
            setAccessibilityValue(String(format: "%d%%, %d%%, %d%% × %d%%", Int((area.minX * 100).rounded()), Int((area.minY * 100).rounded()),
                                         Int((area.width * 100).rounded()), Int((area.height * 100).rounded())))
            window?.invalidateCursorRects(for: self)
        }
    }
    /// Darkens what's outside the area, as a crop or a highlight does; otherwise tints the area.
    var dimsOutside: Bool { didSet { if dimsOutside != oldValue { needsDisplay = true } } }
    /// The area, and whether the drag is over.
    var onChange: ((CGRect, Bool) -> Void)?
    /// The shortest side, as a fraction of the picture's.
    private let smallest: CGFloat
    private enum Grab { case move(from: CGPoint, start: CGRect), resize(left: Bool, right: Bool, top: Bool, bottom: Bool), draw(from: CGPoint) }
    private var grab: Grab?
    private var moved = false
    /// How near an edge, in points, a press resizes.
    private static let reach: CGFloat = 7

    init(label: String, smallest: CGFloat, dimsOutside: Bool) {
        self.smallest = smallest
        self.dimsOutside = dimsOutside
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
        setAccessibilityHelp(L("Arrow keys move it; with Option they resize it."))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the picture is drawn: fitted, centered.
    private var pictureRect: NSRect {
        let size = image.map { CGSize(width: $0.width, height: $0.height) } ?? pictureSize
        let scale = min(bounds.width / max(1, size.width), bounds.height / max(1, size.height))
        let fitted = NSSize(width: size.width * scale, height: size.height * scale)
        return NSRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    /// The area in the view.
    private var areaRect: NSRect {
        let rect = pictureRect
        return NSRect(x: rect.minX + area.minX * rect.width, y: rect.minY + area.minY * rect.height, width: area.width * rect.width, height: area.height * rect.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = pictureRect
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        VideoEditorStyle.stage.setFill(); path.fill()
        if let image, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            path.addClip()
            context.translateBy(x: 0, y: rect.maxY + rect.minY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .medium
            context.draw(image, in: rect)
            context.restoreGState()
        }
        Theme.line.setStroke(); path.lineWidth = 1; path.stroke()
        let frame = areaRect
        if dimsOutside {
            let outside = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            outside.append(NSBezierPath(rect: frame))
            outside.windingRule = .evenOdd
            NSColor(white: 0, alpha: 0.5).setFill(); outside.fill()
        } else {
            VideoEditorStyle.maskMark.withAlphaComponent(0.3).setFill()
            NSBezierPath(rect: frame).fill()
        }
        let outline = NSBezierPath(rect: frame.insetBy(dx: 0.75, dy: 0.75))
        outline.lineWidth = 1.5
        NSColor(white: 1, alpha: 0.9).setStroke(); outline.stroke()
        NSColor.white.setFill()
        for x in [frame.minX, frame.maxX] {
            for y in [frame.minY, frame.maxY] { NSBezierPath(rect: NSRect(x: x - 3, y: y - 3, width: 6, height: 6)).fill() }
        }
    }

    override func resetCursorRects() { addCursorRect(areaRect.insetBy(dx: Self.reach, dy: Self.reach), cursor: .openHand) }

    /// `point` in the view as fractions of the picture, kept on it.
    private func fraction(_ point: NSPoint) -> CGPoint {
        let rect = pictureRect
        return CGPoint(x: min(max((point.x - rect.minX) / max(1, rect.width), 0), 1), y: min(max((point.y - rect.minY) / max(1, rect.height), 0), 1))
    }

    /// `rect` on the picture, each side at least `smallest`.
    private func kept(_ rect: CGRect) -> CGRect {
        let width = min(max(rect.width, smallest), 1), height = min(max(rect.height, smallest), 1)
        return CGRect(x: min(max(rect.minX, 0), 1 - width), y: min(max(rect.minY, 0), 1 - height), width: width, height: height)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil), frame = areaRect, reach = Self.reach
        moved = false
        let around = frame.insetBy(dx: -reach, dy: -reach).contains(point)
        let left = abs(point.x - frame.minX) <= reach, right = abs(point.x - frame.maxX) <= reach
        let top = abs(point.y - frame.minY) <= reach, bottom = abs(point.y - frame.maxY) <= reach
        if around, left || right || top || bottom {
            // Of two edges within reach (a small area), the nearer.
            let leftNearer = abs(point.x - frame.minX) <= abs(point.x - frame.maxX), topNearer = abs(point.y - frame.minY) <= abs(point.y - frame.maxY)
            grab = .resize(left: left && leftNearer, right: right && !(left && leftNearer), top: top && topNearer, bottom: bottom && !(top && topNearer))
        } else if frame.contains(point) {
            grab = .move(from: fraction(point), start: area)
        } else {
            grab = .draw(from: fraction(point))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        moved = true
        let point = fraction(convert(event.locationInWindow, from: nil))
        switch grab {
        case let .move(from, start):
            area = kept(start.offsetBy(dx: point.x - from.x, dy: point.y - from.y))
        case let .resize(left, right, top, bottom):
            var minX = area.minX, maxX = area.maxX, minY = area.minY, maxY = area.maxY
            if left { minX = min(point.x, maxX - smallest) }
            if right { maxX = max(point.x, minX + smallest) }
            if top { minY = min(point.y, maxY - smallest) }
            if bottom { maxY = max(point.y, minY + smallest) }
            area = kept(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        case let .draw(from):
            area = kept(CGRect(x: min(from.x, point.x), y: min(from.y, point.y), width: abs(point.x - from.x), height: abs(point.y - from.y)))
        }
        onChange?(area, false)
    }

    override func mouseUp(with event: NSEvent) {
        defer { grab = nil }
        if !moved, case let .draw(from)? = grab {
            // A click beside the area moves it there.
            area = kept(CGRect(x: from.x - area.width / 2, y: from.y - area.height / 2, width: area.width, height: area.height))
        } else if !moved {
            return
        }
        onChange?(area, true)
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 0.05 : 0.01
        let resizes = event.modifierFlags.contains(.option)
        var next = area
        switch event.keyCode {
        case 123: if resizes { next.size.width -= step } else { next.origin.x -= step }
        case 124: if resizes { next.size.width += step } else { next.origin.x += step }
        case 125: if resizes { next.size.height += step } else { next.origin.y += step }
        case 126: if resizes { next.size.height -= step } else { next.origin.y -= step }
        default: super.keyDown(with: event); return
        }
        area = kept(next)
        onChange?(area, true)
    }

    override var focusRingMaskBounds: NSRect { pictureRect }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: pictureRect, xRadius: 6, yRadius: 6).fill() }
}

// MARK: - Export

/// An export preset: its name, and below it about how big the file it makes would be.
final class VideoPresetButton: NSButton {
    var isChosen = false { didSet { if isChosen != oldValue { needsDisplay = true; refreshAccessibility() } } }
    /// "12.4 MB"; empty before the recording loads.
    var byteSize = "" { didSet { if byteSize != oldValue { needsDisplay = true; refreshAccessibility() } } }

    init(_ title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryPushIn)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 44) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refreshAccessibility() {
        setAccessibilityValue([byteSize.isEmpty ? nil : L("About %@", byteSize), isChosen ? L("Selected") : nil].compactMap { $0 }.joined(separator: ", "))
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        (isChosen ? Theme.brandTint : (isHighlighted ? Theme.fill : Theme.card)).setFill(); path.fill()
        (isChosen ? Theme.brandMark : Theme.strongLine).setStroke()
        path.lineWidth = 1; path.stroke()
        let name: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: isChosen ? Theme.brandText : Theme.text]
        let size: [NSAttributedString.Key: Any] = [.font: Theme.mono(10), .foregroundColor: isEnabled ? Theme.secondaryText : Theme.tertiaryText]
        let nameSize = (title as NSString).size(withAttributes: name), sizeSize = (byteSize as NSString).size(withAttributes: size)
        let top = (bounds.height - nameSize.height - sizeSize.height - 1) / 2
        (title as NSString).draw(at: NSPoint(x: (bounds.width - nameSize.width) / 2, y: isFlipped ? top : bounds.height - top - nameSize.height), withAttributes: name)
        guard !byteSize.isEmpty else { return }
        let sizeY = top + nameSize.height + 1
        (byteSize as NSString).draw(at: NSPoint(x: (bounds.width - sizeSize.width) / 2, y: isFlipped ? sizeY : bounds.height - sizeY - sizeSize.height), withAttributes: size)
    }
}
