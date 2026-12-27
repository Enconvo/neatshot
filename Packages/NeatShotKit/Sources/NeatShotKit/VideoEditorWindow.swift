import AVFoundation
import Cocoa
import UniformTypeIdentifiers

/// The editor a recording opens in (design board 22), always dark: a large preview drawn with the edit's look and zooms,
/// the timeline with the trim, the zooms, the speed-ups and the sound tracks below it, and an inspector for the look,
/// the zooms, the speed-ups and the export on the right. The recording itself is never changed: everything is saved as the entry's `VideoEdit`.
final class VideoEditorWindowController: WorkWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private static var editors: [UUID: VideoEditorWindowController] = [:]

    /// Opens the editor for a recording in history, or brings its open editor to the front.
    @discardableResult
    static func show(entryID: UUID) -> VideoEditorWindowController? {
        if let existing = editors[entryID], !existing.isClosed {
            existing.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let library = RecordingServices.library
        guard let url = library.videoURL(for: entryID), FileManager.default.fileExists(atPath: url.path) else {
            Toast.show(L("This recording can't be found"), symbol: "exclamationmark.triangle")
            return nil
        }
        let editor = VideoEditorWindowController(entryID: entryID, videoURL: url, edit: library.videoEdit(for: entryID))
        editors[entryID] = editor
        // Never resized: most of the screen the pointer is on.
        if !editor.hasSavedFrame, let window = editor.window,
           let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main {
            window.setFrame(defaultFrame(in: screen.visibleFrame, minSize: window.minSize), display: false)
        }
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        editor.window?.makeKeyAndOrderFront(nil)
        return editor
    }

    /// The inspector's tabs.
    enum Tab: Int, CaseIterable {
        case look, zoom, speed, mask, sound, export
        var title: String {
            switch self {
            case .look: L("Look")
            case .zoom: L("Zoom")
            case .speed: L("Speed")
            case .mask: L("Mask")
            case .sound: L("Sound")
            case .export: L("Export [tab]")
            }
        }
    }

    /// The editor's first frame on a screen: 90% of its height and width, no wider than 1.75 times as tall, centered.
    static func defaultFrame(in visible: NSRect, minSize: NSSize) -> NSRect {
        let height = min(visible.height, max(minSize.height, (visible.height * 0.9).rounded()))
        let width = min(visible.width, max(minSize.width, min(visible.width * 0.9, height * 1.75).rounded()))
        return NSRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(), width: width, height: height)
    }

    /// The longer side of the frames the preview draws; exports draw at their own size.
    static let previewLongSide: CGFloat = 1920
    /// The most moments a playing frame averages for motion blur; a paused frame and exports take more.
    static let previewSamples = 4
    /// What X cuts from the playhead; its ends are then dragged where they belong.
    static let cutLength: TimeInterval = 1

    let entryID: UUID
    let videoURL: URL
    private(set) var edit: VideoEdit
    private(set) var info: VideoFileInfo?
    /// The pointer, clicks and keys recorded with the video; nil for recordings made without them.
    private(set) var events: RecordingEvents?
    /// The recorded pointer's paths, made once for the renderers each change of the edit makes.
    private var pointerPaths: VideoPointerPathCache?
    /// The cards the recorded keys show in, for the keys lane.
    private var keyCards: [VideoKeyCard] = []
    /// Seconds of the recording (not of the edited video) at the playhead.
    private(set) var currentTime: TimeInterval = 0
    private(set) var exportSettings = VideoExportSettings()
    /// The export's frame rate follows the edit (`suggestedFrameRate`) until one is chosen.
    private var frameRateFollowsEdit = true
    private(set) var loadError: Error?
    private(set) var isClosed = false
    /// The window came back at the size and place it was last left at.
    private(set) var hasSavedFrame = false
    private(set) var selectedZoomID: UUID?
    private(set) var selectedCutID: UUID?
    private(set) var selectedSpeedID: UUID?
    private(set) var selectedPointerHideID: UUID?
    private(set) var selectedMaskID: UUID?
    private(set) var tab: Tab = .look
    /// Called on main once the recording's details and preview are loaded (or failed to load).
    var onLoad: (() -> Void)?

    private let settings: AppSettings
    private let player = AVPlayer()
    private var asset: AVURLAsset?
    private var videoTrack: AVAssetTrack?
    private var orientation: CGAffineTransform = .identity
    private var audioTracks: [(track: AVAssetTrack, role: RecordingAudioRole)] = []
    /// NeatShot's click sound, for a recording with clicks.
    private var clickSound: VideoClickSound.Track?
    /// The microphone without its noise, once made, played in its place while the edit reduces noise.
    private var denoisedVoice: (asset: AVURLAsset, track: AVAssetTrack)?
    /// The loudness of the microphone as it plays (without noise or not), which Even Out Voice works from.
    private var voiceLoudness: VideoLoudness?
    /// Measuring the voice, or taking out its noise, for the edit's sound.
    private var voiceTask: Task<Void, Never>?
    private var voiceState: VideoSoundPane.Voice = .idle
    private var noiseState: VideoSoundPane.Voice = .idle
    /// The recording's captions (`captions.json` beside it), in its time; nil without.
    private(set) var captions: RecordingCaptions?
    /// Counts the changes of `captions`, so the preview's are made again only when they change.
    private var captionsVersion = 0
    /// What the preview's captions were made for.
    private var overlayMadeFor: (version: Int, timeMap: VideoTimeMap)?
    /// Making captions.
    private var captionTask: Task<Void, Never>?
    private var captionState: VideoCaptionsPane.State = .checking
    /// The language captions are made in: the one they were made in, else the user's.
    private var captionLanguage: Locale?
    /// Whether the languages and whether captions can be made were asked, once the Sound tab first showed.
    private var checkedCaptions = false
    /// Counts the questions asked about making captions, so only the latest answer counts.
    private var captionCheck = 0
    /// The camera recorded beside the video, drawn in its bubble; nil without one.
    private var cameraMedia: (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)?
    /// The camera's pictures for the paused frame.
    private var cameraFrames: VideoBubbleFrames?
    /// The bubble as a drag in the preview found it.
    private var draggedBubble: VideoBubble?
    /// What the player plays: the kept parts back to back.
    private var editComposition: VideoEditComposition?
    private(set) var renderer: VideoSceneRenderer { didSet { followEditFrameRate() } }
    private(set) var timeMap: VideoTimeMap
    /// The player's frames are drawn from this, so a look or zoom change shows while playing; nil when plain.
    private var sceneSource: VideoSceneSource?
    private var playerCanvas: CGSize?
    private var playerFrameRate = 0
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var posterGenerator: AVAssetImageGenerator?
    /// The recording's frame at the paused playhead, drawn again with each change of the look or zooms.
    /// `picture` is it made small, for the inspector's pictures of it.
    private var posterFrame: (time: TimeInterval, image: CGImage, picture: CGImage, camera: CGImage?)?
    private var posterRendering = false
    private var posterDirty = false
    /// What the shown paused frame was drawn for.
    private var posterShown: (time: TimeInterval, renderer: VideoSceneRenderer)?
    private static let posterQueue = DispatchQueue(label: "ENShot.VideoEditor.poster", qos: .userInteractive)
    private var loadTasks: [Task<Void, Never>] = []
    /// Loads the frames the zoomed-in filmstrip lacks; replaced as the view changes.
    private var detailTask: Task<Void, Never>?
    private(set) var exportTask: VideoExportTask?
    /// The frame being drawn for Copy Frame.
    private var frameCopy: Task<Void, Never>?
    /// After each Copy Frame, copied or not; tests wait on it.
    var frameCopied: (() -> Void)?
    private var playbackSpeed: Float = 1
    /// Where in the edited video playback last started.
    private var playStart: TimeInterval = 0
    private var reportedSaveError = false
    /// The edit as last saved, which an undo goes back from.
    private var savedEdit: VideoEdit
    private let history = UndoManager()
    private var title: String

    // Header
    private let titleField: NSTextField = {
        let field = NSTextField()
        field.cell = VideoTitleCell(textCell: "")
        return field
    }()
    private let subtitle = NSTextField(labelWithString: "")
    private let headerCopyButton = ENButton(L("Copy"), style: .secondary)
    /// The names (and mute buttons) of the lanes that can be left out, and what places them beside their lane.
    private var laneLabels: [(lane: VideoTimelineView.OptionalLane, views: [NSView], center: NSLayoutConstraint)] = []
    private var timelineHeight: NSLayoutConstraint?
    private let headerShareButton = ENButton(L("Share"), style: .secondary, symbol: "square.and.arrow.up")
    private let headerExportButton = ENButton(L("Export…"), style: .primary)
    // Preview and transport
    private let stage = VideoEditorStage()
    private let playerView = VideoPlayerSurface()
    private let posterView = NSImageView()
    private let captionOverlay = VideoCaptionOverlay()
    private let previewMessage = makeLabel("", size: 13, color: Theme.hudSecondaryText, lines: 2)
    private let playButton = VideoPlayButton()
    private let timeLabel = NSTextField(labelWithString: "")
    private let addZoomButton = ENButton(L("Zoom"), style: .secondary, size: .small, symbol: "plus.magnifyingglass")
    private let cutButton = ENButton(L("Cut [video]"), style: .secondary, size: .small, symbol: "scissors")
    private let speedUpButton = ENButton(L("Speed Up"), style: .secondary, size: .small, symbol: "hare")
    private let trimButton = ENButton(L("Trim"), style: .secondary, size: .small, symbol: "timeline.selection")
    private let speedPopup = NSPopUpButton()
    private static let speeds: [Float] = [0.5, 1, 1.5, 2]
    // Timeline
    let timeline = VideoTimelineView()
    private let microphoneMute = SymbolButton(symbol: "speaker.wave.2", label: L("Mute Microphone"), style: .toolbar, side: 24)
    private let systemMute = SymbolButton(symbol: "speaker.wave.2", label: L("Mute System Audio"), style: .toolbar, side: 24)
    private let microphoneTitle = makeLabel(L("Microphone"), size: 12)
    private let systemTitle = makeLabel(L("System Audio"), size: 12)
    private let keepLabel = NSTextField(labelWithString: "")
    /// The keys between markers, after the others; shown for a recording with markers.
    private let markerKeys = makeLabel(" · " + L("; ' Markers"), size: 12, color: Theme.secondaryText)
    private let timelineZoom = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let timelineZoomOut = SymbolButton(symbol: "minus.magnifyingglass", label: L("Zoom Out of Timeline"), style: .toolbar, side: 20)
    private let timelineZoomIn = SymbolButton(symbol: "plus.magnifyingglass", label: L("Zoom Into Timeline"), style: .toolbar, side: 20)
    // Inspector
    private let tabControl = NSSegmentedControl(labels: Tab.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private var tabPanes: [Tab: NSView] = [:]
    private let lookPane = VideoLookPane()
    private let zoomPane = VideoZoomPane()
    private let speedPane = VideoSpeedPane()
    private let maskPane = VideoMaskPane()
    private let soundPane = VideoSoundPane()
    /// Made the first time the Sound tab shows, and in the view tree only while it does: its controls cost layout on
    /// every pass, hidden or not, and that cost lands between the frames of a scrub.
    private var captionsPane: VideoCaptionsPane?
    // Export
    private var presetButtons: [VideoPresetButton] = []
    private let formatControl = NSSegmentedControl(labels: [L("MP4 Video"), L("GIF")], trackingMode: .selectOne, target: nil, action: nil)
    private let resolutionPopup = NSPopUpButton()
    private let fpsControl = NSSegmentedControl(labels: VideoExportSettings.frameRates.map(String.init), trackingMode: .selectOne, target: nil, action: nil)
    private let fpsNote = makeLabel("", size: 12, color: Theme.secondaryText, lines: 3)
    private let qualityControl = NSSegmentedControl(labels: [L("High"), L("Standard"), L("Smaller")], trackingMode: .selectOne, target: nil, action: nil)
    private let codecControl = NSSegmentedControl(labels: [L("H.264 · Compatible"), L("HEVC · Smaller")], trackingMode: .selectOne, target: nil, action: nil)
    private let microphoneBox = NSButton(checkboxWithTitle: L("Microphone"), target: nil, action: nil)
    private let systemBox = NSButton(checkboxWithTitle: L("System Audio"), target: nil, action: nil)
    private let hdrBox = NSButton(checkboxWithTitle: L("Keep HDR"), target: nil, action: nil)
    private let hdrNote = makeLabel(L("Keeps the highlights of bright video and photos, as HEVC. It looks dull in apps that don't show HDR; turned off, the video looks the same everywhere."),
                                    size: 12, color: Theme.secondaryText, lines: 5)
    /// Shown for an HDR recording's video.
    private var hdrRows: [NSView] = []
    private let estimateValue = makeLabel("", size: 15, weight: .bold)
    private let estimateDetail = makeLabel("", size: 11, color: Theme.secondaryText, lines: 2)
    private let gifNote = makeLabel(L("GIFs can be at most 30 seconds long. Trim, cut or speed up the recording to 30 seconds or less to export a GIF."),
                                    size: 12, color: Theme.warningText, lines: 4)
    private let estimateStack = NSStackView()
    /// The running export's progress, then what it made; nil when not exporting.
    private(set) var exportSheet: VideoExportSheet?
    private let exportButton = ENButton(L("Export…"), style: .primary, size: .large)
    private let copyButton = ENButton(L("Copy to Clipboard"), style: .secondary, size: .large)
    private let saveNewButton = ENButton(L("Save as New Recording"), style: .link)
    private var soundRows: [NSView] = []
    private var deletionObserver: NSObjectProtocol?
    private var lossyRows: [NSView] = []
    private let burnCaptionsBox = NSButton(checkboxWithTitle: L("Burn Into Video"), target: nil, action: nil)
    private let captionFilesBox = NSButton(checkboxWithTitle: L("Save SRT and WebVTT Beside It"), target: nil, action: nil)
    private let exportCaptionsButton = ENButton(L("Export Captions…"), style: .secondary)
    /// Shown for a recording with captions.
    private var captionRows: [NSView] = []

    init(entryID: UUID, videoURL: URL, edit: VideoEdit, settings: AppSettings = .shared) {
        self.entryID = entryID
        self.videoURL = videoURL
        self.edit = edit
        savedEdit = edit
        self.settings = settings
        renderer = VideoSceneRenderer(edit: edit, sourceSize: CGSize(width: 16, height: 9), duration: 0, events: nil)
        timeMap = VideoTimeMap(edit: edit, duration: 0)
        self.title = (RecordingServices.library as? CaptureStore)?.entry(entryID)?.title ?? videoURL.deletingPathExtension().lastPathComponent
        let options = settings.recordingOptions
        // 120 is offered once a recording turns out to be made at 120; until then, at most 60.
        let recorded = min(options.framesPerSecond, 60)
        exportSettings.framesPerSecond = VideoExportSettings.frameRates.contains(recorded) ? recorded : 30
        exportSettings.quality = options.quality
        exportSettings.codec = options.codec
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        // Like the recording bar, the editor is always dark: the video is the brightest thing on screen.
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = VideoEditorStyle.panel
        window.minSize = NSSize(width: 1000, height: 680)
        window.setFrameAutosaveName("ENShot.VideoEditor")
        window.title = title
        super.init(window: window)
        window.delegate = self
        build(in: window)
        hasSavedFrame = window.frame.origin != .zero
        if !hasSavedFrame { window.center() }
        window.initialFirstResponder = timeline
        refreshAll()
        load()
        // External automation edits update the open preview; deletion leaves nothing to edit or export.
        if let store = RecordingServices.library as? CaptureStore {
            deletionObserver = NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: .main) { [weak self] note in
                guard let self, !self.isClosed, (note.userInfo?["changedIDs"] as? [UUID])?.contains(self.entryID) == true else { return }
                guard let entry = store.entry(self.entryID) else { self.window?.close(); return }
                let external = entry.videoEdit ?? VideoEdit()
                guard external != self.savedEdit else { return }
                self.edit = external
                self.commitEdit(persists: false)
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let deletionObserver { NotificationCenter.default.removeObserver(deletionObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        loadTasks.forEach { $0.cancel() }
        detailTask?.cancel()
        voiceTask?.cancel()
        captionTask?.cancel()
    }

    // MARK: Loading

    private func load() {
        let url = videoURL, id = entryID
        let library = RecordingServices.library
        // History's events and captions are read in the background; other libraries (tests) hand them over directly.
        let eventsFile = (library as? CaptureStore)?.eventsURL(id)
        let captionsFile = (library as? CaptureStore)?.captionsURL(id)
        loadTasks.append(Task { @MainActor [weak self] in
            do {
                let info = try await VideoExport.info(of: url)
                let asset = AVURLAsset(url: url)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw VideoExportError.noVideo }
                let transform = try await video.load(.preferredTransform)
                let events: RecordingEvents?
                if let eventsFile { events = await Task.detached(priority: .userInitiated) { RecordingEvents.load(from: eventsFile) }.value }
                else { events = library.recordingEvents(for: id) }
                let captions: RecordingCaptions?
                if let captionsFile { captions = await Task.detached(priority: .userInitiated) { RecordingCaptions.load(from: captionsFile) }.value }
                else { captions = (library as? RecordingCaptionLibrary)?.captions(for: id) }
                let clickSound = events?.clicks.isEmpty == false ? await VideoClickSound.track() : nil
                let camera = await VideoExport.cameraTrack(beside: url, events: events)
                guard let self, !Task.isCancelled else { return }
                self.clickSound = clickSound
                self.cameraMedia = camera
                self.cameraFrames = camera.map { VideoBubbleFrames(asset: $0.asset, range: $0.range) }
                self.captions = captions
                self.didLoad(info: info, asset: asset, video: video, orientation: transform, events: events,
                             audioTracks: Array(zip(tracks, info.audioRoles)).map { (track: $0.0, role: $0.1) })
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.loadError = error
                self.previewMessage.stringValue = L("This recording can't be played.")
                self.previewMessage.isHidden = false
                self.refreshAll()
                self.onLoad?()
            }
        })
    }

    private func didLoad(info: VideoFileInfo, asset: AVURLAsset, video: AVAssetTrack, orientation: CGAffineTransform, events: RecordingEvents?,
                         audioTracks: [(track: AVAssetTrack, role: RecordingAudioRole)]) {
        self.info = info
        self.asset = asset
        self.videoTrack = video
        self.orientation = orientation
        self.audioTracks = audioTracks
        self.events = events
        pointerPaths = events.map { VideoPointerPathCache(events: $0, duration: info.duration) }
        keyCards = VideoKeyCard.cards(events?.keys ?? [])
        timeline.markers = (events?.markers ?? []).map(\.t).filter { $0 >= 0 && $0 <= info.duration }.sorted()
        markerKeys.isHidden = timeline.markers.isEmpty
        let opened = edit
        edit = edit.clamped(duration: info.duration)
        // Without a microphone track there is nothing to mute (and nothing to export).
        if !info.hasMicrophone { edit.mutesMicrophone = false }
        if !info.hasSystemAudio { edit.mutesSystemAudio = false }
        // The first time the editor opens a recording (no zooms yet, not even none), its clicks become zooms, the
        // default look applies, and a pointer recorded on its own is drawn, as are the rings and keys chosen to show
        // while recording. Later a look set to None stays None.
        if edit.zooms == nil {
            edit.zooms = events.map { VideoZoom.automatic(from: $0, duration: info.duration, motion: edit.zoomMotion) } ?? []
            if edit.look == nil, let look = settings.defaultVideoLook { edit.look = look }
            if edit.cursor == nil, let events, !events.inVideo.cursor, !events.cursor.isEmpty { edit.cursor = VideoCursorStyle(recorded: events) }
            // Rings in the color they were recorded with, as a recording handed out unedited has them.
            if let events, let shown = VideoEdit.asRecorded(events, clickColor: events.clickColor ?? settings.recordingOptions.clickColor) {
                if edit.clicks == nil { edit.clicks = shown.clicks }
                if edit.keys == nil { edit.keys = shown.keys }
            }
            if info.hasMicrophone { edit.evensOutVoice = true }
            // A phone recording in the frame its screenshots get.
            if let device = phoneDevice, settings.phoneDeviceFrame {
                var look = edit.look ?? VideoLook()
                look.device = device
                edit.look = look
            }
        }
        // The camera beside the video shows in its bubble until it's turned off.
        if edit.bubble == nil, cameraMedia != nil, let events { edit.bubble = VideoEdit.asRecorded(events)?.bubble }
        if edit != opened { persist() }
        savedEdit = edit
        timeMap = VideoTimeMap(edit: edit, duration: info.duration)
        renderer = makeRenderer()
        player.actionAtItemEnd = .pause
        rebuildPlayerItem()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 2560)
        // An HDR frame as it is, for the renderer to bring into range as the preview does.
        if info.isHDR { VideoHDR.keepsRange(generator) }
        let frame = CMTime(seconds: 0.5 / max(1, info.framesPerSecond), preferredTimescale: 6000)
        generator.requestedTimeToleranceBefore = frame
        generator.requestedTimeToleranceAfter = frame
        posterGenerator = generator
        let interval = CMTime(seconds: 1.0 / 30, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            self?.playerTimeChanged(time.seconds)
        }
        exportSettings.resolution = .original
        timeline.duration = info.duration
        timeline.frameStep = 1 / max(1, info.framesPerSecond)
        refreshTimelineZoom()
        seek(to: timeMap.parts.first?.lowerBound ?? edit.start)
        refreshAll()
        refreshCaptions()
        if tab == .sound { checkCaptions() }
        loadTimelineMedia(info: info)
        prepareVoice()
        onLoad?()
    }

    private func loadTimelineMedia(info: VideoFileInfo) {
        let url = videoURL
        loadTasks.append(Task { @MainActor [weak self] in
            let frames = await VideoEditorMedia.filmstrip(url: url, duration: info.duration, aspect: info.pixelSize, count: 14, hdr: info.isHDR)
            guard let self, !Task.isCancelled else { return }
            self.timeline.frames = frames
            self.loadDetailFrames()
        })
        for (index, role) in info.audioRoles.enumerated() {
            loadTasks.append(Task { @MainActor [weak self] in
                // Enough slices to keep their shape with the timeline zoomed in.
                let peaks = await VideoEditorMedia.waveform(url: url, trackIndex: index, duration: info.duration, buckets: 2000)
                guard let self, !Task.isCancelled else { return }
                if role == .microphone { self.timeline.microphone = peaks } else { self.timeline.systemAudio = peaks }
            })
        }
    }

    /// Fills the zoomed-in filmstrip with frames of its own once the view stops changing, nearest the middle first.
    private func loadDetailFrames() {
        detailTask?.cancel()
        guard let info, !isClosed else { return }
        guard let need = timeline.neededDetail() else { timeline.clearDetailFrames(); return }
        guard !need.indexes.isEmpty else { return }
        let url = videoURL
        detailTask = Task { @MainActor [weak self] in
            // Pinching changes the view many times a second: wait for it to settle.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let generator = VideoEditorMedia.frameGenerator(url: url, aspect: info.pixelSize, tolerance: need.step / 2, hdr: info.isHDR)
            for index in need.indexes {
                let time = CMTime(seconds: min(info.duration, (Double(index) + 0.5) * need.step), preferredTimescale: 600)
                let image = (try? await generator.image(at: time).image).map(VideoHDR.standard)
                guard !Task.isCancelled else { generator.cancelAllCGImageGeneration(); return }
                if let image { self?.timeline.addDetailFrame(image, at: index, step: need.step) }
            }
        }
    }

    #if DEBUG
    /// Tests wait for this before reading the timeline.
    var hasTimelineMediaForTesting: Bool {
        guard let info else { return false }
        return !timeline.frames.isEmpty && (!info.hasMicrophone || timeline.microphone != nil) && (!info.hasSystemAudio || timeline.systemAudio != nil)
    }
    var hasPosterForTesting: Bool { posterView.image != nil }
    /// The paused frame as drawn, once it matches the edit.
    var posterImageForTesting: CGImage? {
        guard !posterRendering, !posterDirty, let shown = posterShown, shown.time == currentTime, shown.renderer === renderer else { return nil }
        return posterView.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    var exportButtonForTesting: ENButton { exportButton }
    var playerItemForTesting: AVPlayerItem? { player.currentItem }
    var voiceStateForTesting: VideoSoundPane.Voice { voiceState }
    var noiseStateForTesting: VideoSoundPane.Voice { noiseState }
    /// The preview plays the microphone without its noise.
    var playsDenoisedVoiceForTesting: Bool { edit.reducesNoise && denoisedVoice != nil }
    #endif

    // MARK: Layout

    private func build(in window: NSWindow) {
        let root = VideoEditorRootView()
        root.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        window.contentView = root

        // Header: name, facts, actions.
        let header = VideoEditorPane(fill: VideoEditorStyle.panel, bottomLine: true)
        titleField.stringValue = title
        titleField.font = Theme.font(15, .bold)
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.usesSingleLineMode = true
        titleField.placeholderString = L("Recording name")
        titleField.setAccessibilityLabel(L("Recording name"))
        titleField.delegate = self
        titleField.isEditable = RecordingServices.library is CaptureStore
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        RecUI.identify(titleField, "video.title")
        subtitle.font = Theme.mono(12)
        subtitle.textColor = Theme.secondaryText
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        RecUI.identify(subtitle, "video.subtitle")
        let names = NSStackView.vertical([titleField, subtitle], spacing: 1)
        names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        ClosureTarget.shared.register(headerCopyButton) { [weak self] in self?.copyToClipboard() }
        ClosureTarget.shared.register(headerShareButton) { [weak self] in
            guard let self else { return }
            self.share(from: self.headerShareButton)
        }
        RecUI.identify(headerShareButton, "video.header.share")
        headerShareButton.toolTip = L("Share what the export settings make")
        ClosureTarget.shared.register(headerExportButton) { [weak self] in self?.chooseExportDestination() }
        RecUI.identify(headerCopyButton, "video.header.copy")
        RecUI.identify(headerExportButton, "video.header.export")
        let headerRow = NSStackView.horizontal([names, Spacer(minWidth: 12), headerShareButton, headerCopyButton, headerExportButton], spacing: 8)
        header.addSubview(headerRow)
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -18),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.heightAnchor.constraint(equalToConstant: 54)
        ])

        // Preview
        playerView.playerLayer.player = player
        playerView.setAccessibilityLabel(L("Preview"))
        posterView.imageScaling = .scaleProportionallyUpOrDown
        posterView.setAccessibilityElement(false)
        previewMessage.alignment = .center
        previewMessage.isHidden = true
        stage.show([playerView, posterView, captionOverlay])
        captionOverlay.isHidden = true
        RecUI.identify(stage, "video.stage")
        stage.onClick = { [weak self] in
            guard let self, self.info != nil else { return }
            self.togglePlayback()
        }
        stage.bubbleRect = { [weak self] in
            guard let self, !self.isPlaying, self.cameraMedia != nil else { return nil }
            return self.renderer.bubbleRect(at: self.currentTime, canvas: self.previewCanvas)
        }
        stage.onDragBubble = { [weak self] moved, finished in self?.dragBubble(by: moved, finished: finished) }
        stage.menuItems = { [weak self] in
            guard let self, self.info != nil else { return nil }
            let menu = MainUI.ActionMenu()
            let copy = menu.add(L("Copy Frame"), symbol: "photo", identifier: "video.stage.copyFrame") { [weak self] in self?.copyFrame() }
            copy.keyEquivalent = "c"
            copy.keyEquivalentModifierMask = .command
            return menu
        }
        stage.addSubview(previewMessage)
        previewMessage.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            previewMessage.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            previewMessage.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            previewMessage.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, constant: -40)
        ])
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        stage.setContentHuggingPriority(.init(1), for: .vertical)
        stage.setContentHuggingPriority(.init(1), for: .horizontal)

        let inspector = buildInspector()
        let body = NSView()
        for view in [stage, inspector] as [NSView] {
            body.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            stage.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            stage.topAnchor.constraint(equalTo: body.topAnchor),
            stage.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            inspector.leadingAnchor.constraint(equalTo: stage.trailingAnchor),
            inspector.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            inspector.topAnchor.constraint(equalTo: body.topAnchor),
            inspector.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            inspector.widthAnchor.constraint(equalToConstant: 316)
        ])

        let transport = buildTransport()
        let timelinePane = buildTimeline()
        for view in [header, body, transport, timelinePane] as [NSView] {
            root.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.topAnchor.constraint(equalTo: header.bottomAnchor),
            transport.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            transport.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transport.topAnchor.constraint(equalTo: body.bottomAnchor),
            timelinePane.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            timelinePane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            timelinePane.topAnchor.constraint(equalTo: transport.bottomAnchor),
            timelinePane.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    /// Play in the middle, the time on the left; adding a zoom, a speed-up or a cut, the trim and the playback speed on
    /// the right.
    private func buildTransport() -> NSView {
        let transport = VideoEditorPane(fill: VideoEditorStyle.panel, bottomLine: true, topLine: true)
        ClosureTarget.shared.register(playButton) { [weak self] in self?.togglePlayback() }
        RecUI.identify(playButton, "video.play")
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        RecUI.identify(timeLabel, "video.time")
        addZoomButton.shortcutHint = "Z"
        addZoomButton.toolTip = L("Add Zoom at Playhead") + " (Z)"
        addZoomButton.setAccessibilityLabel(L("Add Zoom at Playhead"))
        ClosureTarget.shared.register(addZoomButton) { [weak self] in self?.addZoomAtPlayhead() }
        speedUpButton.shortcutHint = "S"
        speedUpButton.toolTip = L("Speed Up at Playhead") + " (S)"
        speedUpButton.setAccessibilityLabel(L("Speed Up at Playhead"))
        ClosureTarget.shared.register(speedUpButton) { [weak self] in self?.addSpeedAtPlayhead() }
        RecUI.identify(speedUpButton, "video.addSpeed")
        cutButton.shortcutHint = "X"
        cutButton.toolTip = L("Cuts a second from the playhead (X). Or hold ⌥ and drag across the video track to cut that part.")
        ClosureTarget.shared.register(cutButton) { [weak self] in self?.addCutAtPlayhead() }
        RecUI.identify(cutButton, "video.cut")
        trimButton.toolTip = L("Set Start") + " (I) · " + L("Set End") + " (O) · " + L("Reset Trim")
        ClosureTarget.shared.register(trimButton) { [weak self] in self?.showTrimMenu() }
        RecUI.identify(addZoomButton, "video.addZoom")
        RecUI.identify(trimButton, "video.trim")
        speedPopup.addItems(withTitles: Self.speeds.map { Self.speedTitle($0) })
        speedPopup.selectItem(at: 1)
        speedPopup.controlSize = .small
        speedPopup.font = Theme.mono(12)
        speedPopup.setAccessibilityLabel(L("Playback Speed"))
        speedPopup.toolTip = L("Playback Speed")
        ClosureTarget.shared.register(speedPopup) { [weak self] in self?.speedChanged() }
        RecUI.identify(speedPopup, "video.speed")
        let left = NSStackView.horizontal([timeLabel], spacing: 10)
        let right = NSStackView.horizontal([addZoomButton, speedUpButton, cutButton, trimButton, speedPopup], spacing: 8)
        for view in [left, playButton, right] as [NSView] {
            transport.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            transport.heightAnchor.constraint(equalToConstant: 54),
            left.leadingAnchor.constraint(equalTo: transport.leadingAnchor, constant: 20),
            left.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            playButton.centerXAnchor.constraint(equalTo: transport.centerXAnchor).withPriority(.defaultHigh),
            playButton.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 16),
            playButton.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: playButton.trailingAnchor, constant: 16),
            right.trailingAnchor.constraint(equalTo: transport.trailingAnchor, constant: -18),
            right.centerYAnchor.constraint(equalTo: transport.centerYAnchor)
        ])
        return transport
    }

    /// The timeline with its lane names and mute buttons, and the kept length and keys below it.
    private func buildTimeline() -> NSView {
        timeline.onScrub = { [weak self] time in self?.scrub(to: time) }
        timeline.onTrim = { [weak self] start, end, finished in self?.trimChanged(start: start, end: end, finished: finished) }
        timeline.onZooms = { [weak self] zooms, finished in self?.setZooms(zooms, finished: finished) }
        timeline.onSelectZoom = { [weak self] id in self?.selectZoom(id) }
        timeline.onAddZoom = { [weak self] time in self?.addZoom(around: time) }
        timeline.onCuts = { [weak self] cuts, finished in self?.setCuts(cuts, finished: finished) }
        timeline.onSelectCut = { [weak self] id in self?.selectCut(id) }
        timeline.onAddCut = { [weak self] time in self?.addCut(at: time) }
        timeline.onSpeeds = { [weak self] speeds, finished in self?.setSpeeds(speeds, finished: finished) }
        timeline.onSelectSpeed = { [weak self] id in self?.selectSpeed(id) }
        timeline.onAddSpeed = { [weak self] time in self?.addSpeed(around: time) }
        timeline.onSpeedRate = { [weak self] id, rate in self?.setSpeedRate(rate, of: id) }
        timeline.onPointerHides = { [weak self] hides, finished in self?.setPointerHides(hides, finished: finished) }
        timeline.onSelectPointerHide = { [weak self] id in self?.selectPointerHide(id) }
        timeline.onAddPointerHide = { [weak self] time in self?.addPointerHide(around: time) }
        timeline.onMasks = { [weak self] masks, finished in self?.setMasks(masks, finished: finished) }
        timeline.onSelectMask = { [weak self] id in self?.selectMask(id) }
        timeline.onAddMask = { [weak self] time in self?.addMask(around: time) }
        timeline.onToggleKey = { [weak self] start in self?.toggleKey(at: start) }
        timeline.onCaptionTimes = { [weak self] index, start, end, finished in self?.setCaptionTimes(index, start: start, end: end, finished: finished) }
        timeline.onChooseCaption = { [weak self] index in self?.goToCaption(index) }
        timeline.onEditCaption = { [weak self] index in self?.editCaption(index) }
        timeline.onRemoveCaption = { [weak self] index in self?.removeCaption(at: index) }
        timeline.onDelete = { [weak self] in self?.deleteSelection() }
        timeline.onView = { [weak self] in
            self?.refreshTimelineZoom()
            self?.loadDetailFrames()
        }
        timelineZoom.controlSize = .mini
        timelineZoom.setAccessibilityLabel(L("Timeline Zoom"))
        timelineZoom.toolTip = L("Timeline Zoom") + " (− =)"
        RecUI.identify(timelineZoom, "video.timelineZoom")
        ClosureTarget.shared.register(timelineZoom) { [weak self] in
            guard let self else { return }
            self.zoomTimeline(to: pow(self.timeline.maximumMagnification, self.timelineZoom.doubleValue))
        }
        for (button, factor) in [(timelineZoomOut, 0.5), (timelineZoomIn, 2.0)] {
            ClosureTarget.shared.register(button) { [weak self] in self?.zoomTimeline(by: factor) }
        }
        timelineZoomOut.toolTip = L("Zoom Out of Timeline") + " (−)"
        timelineZoomIn.toolTip = L("Zoom Into Timeline") + " (=)"
        RecUI.identify(timelineZoomOut, "video.timelineZoomOut")
        RecUI.identify(timelineZoomIn, "video.timelineZoomIn")
        timeline.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        RecUI.identify(timeline, "video.timeline")
        for (button, role) in [(microphoneMute, RecordingAudioRole.microphone), (systemMute, .systemAudio)] {
            ClosureTarget.shared.register(button) { [weak self] in self?.toggleMute(role) }
        }
        RecUI.identify(microphoneMute, "video.mute.microphone")
        RecUI.identify(systemMute, "video.mute.system")
        let videoTitle = makeLabel(L("Video"), size: 12, weight: .semibold)
        let zoomTitle = makeLabel(L("Zoom"), size: 12, weight: .semibold)
        let speedTitle = makeLabel(L("Speed"), size: 12, weight: .semibold)
        let maskTitle = makeLabel(L("Mask"), size: 12, weight: .semibold)
        let pointerTitle = makeLabel(L("Pointer"), size: 12, weight: .semibold)
        let keysTitle = makeLabel(L("Keys"), size: 12, weight: .semibold)
        let captionsTitle = makeLabel(L("Captions"), size: 12, weight: .semibold)
        let labels = NSView()
        labels.translatesAutoresizingMaskIntoConstraints = false
        let zoomRow = NSStackView.horizontal([timelineZoomOut, timelineZoom, timelineZoomIn], spacing: 2)
        for view in [videoTitle, zoomTitle, speedTitle, maskTitle, pointerTitle, keysTitle, captionsTitle, microphoneTitle, microphoneMute, systemTitle, systemMute,
                     zoomRow] as [NSView] {
            labels.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let lanes = VideoTimelineView.self
        NSLayoutConstraint.activate([
            // Wide enough for the longest translated track name (ja "システムオーディオ") beside its mute button.
            labels.widthAnchor.constraint(equalToConstant: 136),
            videoTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            videoTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            videoTitle.centerYAnchor.constraint(equalTo: labels.topAnchor, constant: lanes.filmRect.midY),
            zoomTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            zoomTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            zoomTitle.centerYAnchor.constraint(equalTo: labels.topAnchor, constant: lanes.zoomRect.midY),
            speedTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            speedTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            speedTitle.centerYAnchor.constraint(equalTo: labels.topAnchor, constant: lanes.speedRect.midY),
            maskTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            maskTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            pointerTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            pointerTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            keysTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            keysTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            captionsTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            captionsTitle.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor),
            microphoneTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            microphoneTitle.trailingAnchor.constraint(lessThanOrEqualTo: microphoneMute.leadingAnchor, constant: -2),
            microphoneMute.trailingAnchor.constraint(equalTo: labels.trailingAnchor),
            microphoneMute.centerYAnchor.constraint(equalTo: microphoneTitle.centerYAnchor),
            systemTitle.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
            systemTitle.trailingAnchor.constraint(lessThanOrEqualTo: systemMute.leadingAnchor, constant: -2),
            systemMute.trailingAnchor.constraint(equalTo: labels.trailingAnchor),
            systemMute.centerYAnchor.constraint(equalTo: systemTitle.centerYAnchor),
            // Zooming the timeline sits in the ruler's row, above the lane names.
            zoomRow.leadingAnchor.constraint(equalTo: labels.leadingAnchor, constant: -4),
            zoomRow.trailingAnchor.constraint(equalTo: labels.trailingAnchor),
            zoomRow.centerYAnchor.constraint(equalTo: labels.topAnchor, constant: lanes.rulerRect.midY)
        ])
        laneLabels = [(.masks, [maskTitle], maskTitle), (.pointer, [pointerTitle], pointerTitle), (.keys, [keysTitle], keysTitle),
                      (.captions, [captionsTitle], captionsTitle), (.microphone, [microphoneTitle, microphoneMute], microphoneTitle), (.system, [systemTitle, systemMute], systemTitle)].map { lane, views, title in
            let center = title.centerYAnchor.constraint(equalTo: labels.topAnchor, constant: timeline.laneRect(lane).midY)
            center.isActive = true
            return (lane, views, center)
        }
        timeline.onLanes = { [weak self] in self?.layoutLanes() }
        keepLabel.lineBreakMode = .byTruncatingTail
        keepLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        RecUI.identify(keepLabel, "video.keep")
        let keys = makeLabel(L("Space Play · ← → Frame · ⇧← ⇧→ 1 Second · Z Zoom · S Speed Up · M Mask · X Cut · ⌫ Delete"), size: 12, color: Theme.secondaryText)
        keys.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        markerKeys.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        markerKeys.isHidden = true
        RecUI.identify(markerKeys, "video.markerKeys")
        let footer = NSStackView.horizontal([keepLabel, Spacer(minWidth: 16), keys, markerKeys], spacing: 0)
        let pane = VideoEditorPane(fill: VideoEditorStyle.panel, bottomLine: false)
        for view in [labels, timeline, footer] as [NSView] {
            pane.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            labels.topAnchor.constraint(equalTo: timeline.topAnchor),
            labels.bottomAnchor.constraint(equalTo: timeline.bottomAnchor),
            timeline.leadingAnchor.constraint(equalTo: labels.trailingAnchor, constant: 2),
            timeline.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -8),
            timeline.topAnchor.constraint(equalTo: pane.topAnchor, constant: 12),
            footer.leadingAnchor.constraint(equalTo: timeline.leadingAnchor, constant: VideoTimelineView.handleWidth),
            footer.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
            footer.topAnchor.constraint(equalTo: timeline.bottomAnchor, constant: 10),
            footer.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -14)
        ])
        timelineHeight = timeline.heightAnchor.constraint(equalToConstant: timeline.contentHeight)
        timelineHeight?.isActive = true
        return pane
    }

    /// Places the lane names beside the lanes shown and fits the timeline to them; the preview takes the rest.
    private func layoutLanes() {
        for label in laneLabels {
            label.center.constant = timeline.laneRect(label.lane).midY
            label.views.forEach { $0.isHidden = timeline.hiddenLanes.contains(label.lane) }
        }
        timelineHeight?.constant = timeline.contentHeight
    }

    /// Tabs for the look, the zooms, the speed-ups and the export.
    private func buildInspector() -> NSView {
        let pane = VideoEditorPane(fill: VideoEditorStyle.panel, bottomLine: false, leadingLine: true)
        tabControl.segmentDistribution = .fillEqually
        tabControl.font = Theme.font(12, .medium)
        tabControl.setAccessibilityLabel(L("Inspector"))
        RecUI.identify(tabControl, "video.tabs")
        ClosureTarget.shared.register(tabControl) { [weak self] in
            guard let self, let tab = Tab(rawValue: self.tabControl.selectedSegment) else { return }
            self.show(tab)
        }
        lookPane.onLook = { [weak self] look, continuous in self?.setLook(look, continuous: continuous) }
        lookPane.onCursor = { [weak self] style, continuous in self?.setCursor(style, continuous: continuous) }
        lookPane.onRings = { [weak self] style in self?.setClickRings(style) }
        lookPane.onClickSounds = { [weak self] on in self?.setClickSounds(on) }
        lookPane.onMotionBlur = { [weak self] value, continuous in self?.setMotionBlur(value, continuous: continuous) }
        lookPane.onKeys = { [weak self] style, continuous in self?.setKeys(style, continuous: continuous) }
        lookPane.onBubble = { [weak self] style, continuous in self?.setBubble(style, continuous: continuous) }
        lookPane.onCrop = { [weak self] crop, continuous in self?.setCrop(crop, continuous: continuous) }
        lookPane.ringColor = settings.recordingOptions.clickColor
        lookPane.onSaveDefault = { [weak self] in self?.saveLookAsDefault() }
        zoomPane.onScale = { [weak self] scale, continuous in self?.setZoomScale(scale, continuous: continuous) }
        zoomPane.onFocus = { [weak self] focus, continuous in self?.setZoomFocus(focus, continuous: continuous) }
        zoomPane.onDelete = { [weak self] in self?.deleteSelectedZoom() }
        zoomPane.onAdd = { [weak self] in self?.addZoomAtPlayhead() }
        zoomPane.onAutomatic = { [weak self] in self?.makeAutomaticZooms() }
        zoomPane.onRemoveAll = { [weak self] in self?.removeAllZooms() }
        zoomPane.onMotion = { [weak self] motion in self?.setZoomMotion(motion) }
        zoomPane.onAllMotion = { [weak self] motion in self?.setAllZoomMotion(motion) }
        speedPane.onRate = { [weak self] rate in self?.setSpeedRate(rate) }
        speedPane.onDelete = { [weak self] in self?.deleteSelectedSpeed() }
        speedPane.onAdd = { [weak self] in self?.addSpeedAtPlayhead() }
        speedPane.onRemoveAll = { [weak self] in self?.removeAllSpeeds() }
        speedPane.onTyping = { [weak self] in self?.speedUpTyping() }
        maskPane.onKind = { [weak self] kind in self?.setMaskKind(kind) }
        maskPane.onAmount = { [weak self] amount, continuous in self?.setMaskAmount(amount, continuous: continuous) }
        maskPane.onArea = { [weak self] area, continuous in self?.setMaskArea(area, continuous: continuous) }
        maskPane.onDelete = { [weak self] in self?.deleteSelectedMask() }
        maskPane.onAdd = { [weak self] in self?.addMaskAtPlayhead() }
        maskPane.onRemoveAll = { [weak self] in self?.removeAllMasks() }
        soundPane.onVolume = { [weak self] role, value, continuous in self?.setVolume(role, value, continuous: continuous) }
        soundPane.onEvenOut = { [weak self] on in self?.setEvensOutVoice(on) }
        soundPane.onReduceNoise = { [weak self] on in self?.setReducesNoise(on) }
        tabControl.setToolTip(L("Sound and Captions"), forSegment: Tab.sound.rawValue)
        RecUI.identify(lookPane, "video.pane.look")
        RecUI.identify(zoomPane, "video.pane.zoom")
        RecUI.identify(speedPane, "video.pane.speed")
        RecUI.identify(maskPane, "video.pane.mask")
        RecUI.identify(soundPane, "video.pane.sound")
        let exportPane = buildExportPanel()
        RecUI.identify(exportPane, "video.pane.export")
        tabPanes = [.look: lookPane, .zoom: zoomPane, .speed: speedPane, .mask: maskPane, .sound: soundPane, .export: exportPane]
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        for tab in Tab.allCases {
            guard let view = tabPanes[tab] else { continue }
            content.addSubview(view)
            view.pinEdges(to: content)
        }
        for view in [tabControl, content] as [NSView] {
            pane.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            tabControl.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 14),
            tabControl.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -14),
            tabControl.topAnchor.constraint(equalTo: pane.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 1),
            content.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            content.topAnchor.constraint(equalTo: tabControl.bottomAnchor, constant: 6),
            content.bottomAnchor.constraint(equalTo: pane.bottomAnchor)
        ])
        show(.look)
        return pane
    }

    private func buildExportPanel() -> NSView {
        let pane = NSView()
        pane.translatesAutoresizingMaskIntoConstraints = false
        func setUp(_ control: NSSegmentedControl, _ identifier: String, label: String, _ handler: @escaping (Int) -> Void) {
            control.segmentDistribution = .fillEqually
            control.controlSize = .regular
            control.font = Theme.font(12)
            control.setAccessibilityLabel(label)
            RecUI.identify(control, identifier)
            ClosureTarget.shared.register(control) { [weak control] in control.map { handler($0.selectedSegment) } }
        }
        setUp(formatControl, "video.export.format", label: L("Format")) { [weak self] index in self?.setFormat(index == 1 ? .gif : .video) }
        setUp(fpsControl, "video.export.fps", label: L("Frame Rate")) { [weak self] index in
            guard let self, self.offeredFrameRates.indices.contains(index) else { return }
            self.setFrameRate(self.offeredFrameRates[index])
        }
        setUp(qualityControl, "video.export.quality", label: L("Quality")) { [weak self] index in
            self?.exportSettings.quality = [VideoQuality.high, .standard, .small][index]; self?.refreshExportPanel()
        }
        setUp(codecControl, "video.export.codec", label: L("Codec")) { [weak self] index in
            self?.exportSettings.codec = index == 1 ? .hevc : .h264; self?.refreshExportPanel()
        }
        presetButtons = VideoExportPreset.all.enumerated().map { index, preset in
            let button = VideoPresetButton(preset.name)
            button.toolTip = preset.detail
            RecUI.identify(button, "video.export.preset.\(index)")
            ClosureTarget.shared.register(button) { [weak self] in self?.choosePreset(preset) }
            return button
        }
        let presets = NSStackView.horizontal(presetButtons, spacing: 6)
        presets.distribution = .fillEqually
        resolutionPopup.font = Theme.font(13)
        resolutionPopup.setAccessibilityLabel(L("Resolution"))
        RecUI.identify(resolutionPopup, "video.export.resolution")
        ClosureTarget.shared.register(resolutionPopup) { [weak self] in self?.resolutionChanged() }
        hdrBox.font = Theme.font(13)
        RecUI.identify(hdrBox, "video.export.hdr")
        ClosureTarget.shared.register(hdrBox) { [weak self, weak hdrBox] in
            guard let self, let hdrBox else { return }
            self.setKeepsHDR(hdrBox.state == .on)
        }
        for (box, role, identifier) in [(microphoneBox, RecordingAudioRole.microphone, "video.export.microphone"), (systemBox, .systemAudio, "video.export.system")] {
            box.font = Theme.font(13)
            RecUI.identify(box, identifier)
            ClosureTarget.shared.register(box) { [weak self, weak box] in
                guard let self, let box else { return }
                self.setMuted(role, box.state != .on)
            }
        }

        for (box, identifier) in [(burnCaptionsBox, "video.export.captions.burn"), (captionFilesBox, "video.export.captions.files")] {
            box.font = Theme.font(13)
            RecUI.identify(box, identifier)
            ClosureTarget.shared.register(box) { [weak self, weak box] in
                guard let self, let box else { return }
                var options = self.edit.captions ?? VideoCaptionOptions()
                if box === self.burnCaptionsBox { options.burnsIn = box.state == .on } else { options.writesFiles = box.state == .on }
                self.edit.captions = options
                self.commitEdit()
            }
        }
        burnCaptionsBox.toolTip = L("Draws the captions into the picture, as the preview shows them")
        captionFilesBox.toolTip = L("Export… also saves the captions as subtitle files named like the video, which players show and can turn off")
        RecUI.identify(exportCaptionsButton, "video.export.captions.file")
        ClosureTarget.shared.register(exportCaptionsButton) { [weak self] in self?.chooseCaptionsDestination() }

        let estimateTitle = makeLabel(L("Estimated size"), size: 12, color: Theme.secondaryText)
        estimateDetail.font = Theme.mono(11)
        RecUI.identify(estimateValue, "video.export.estimate")
        RecUI.identify(gifNote, "video.export.gifNote")
        RecUI.identify(fpsNote, "video.export.fpsNote")
        estimateValue.setContentCompressionResistancePriority(.required, for: .horizontal)
        let estimateRow = NSStackView.horizontal([estimateTitle, Spacer(minWidth: 8), estimateValue], spacing: 0)
        estimateStack.orientation = .vertical
        estimateStack.alignment = .leading
        estimateStack.spacing = 2
        [estimateRow, estimateDetail, gifNote].forEach { estimateStack.addArrangedSubview($0) }
        estimateStack.setCustomSpacing(8, after: estimateDetail)
        for view in [estimateRow, estimateDetail, gifNote] { view.widthAnchor.constraint(equalTo: estimateStack.widthAnchor).isActive = true }

        ClosureTarget.shared.register(exportButton) { [weak self] in self?.chooseExportDestination() }
        ClosureTarget.shared.register(copyButton) { [weak self] in self?.copyToClipboard() }
        ClosureTarget.shared.register(saveNewButton) { [weak self] in self?.saveAsNewRecording() }
        RecUI.identify(exportButton, "video.export")
        RecUI.identify(copyButton, "video.copy")
        RecUI.identify(saveNewButton, "video.saveNew")
        // What the file will be stays in sight above the buttons, however far the settings are scrolled.
        let line = VideoEditorDivider()
        let actions = NSStackView.vertical([line, estimateStack, exportButton, copyButton, saveNewButton], spacing: 8, alignment: .centerX)
        actions.setCustomSpacing(12, after: line)
        actions.setCustomSpacing(12, after: estimateStack)
        for view in [line, estimateStack, exportButton, copyButton] as [NSView] { view.widthAnchor.constraint(equalTo: actions.widthAnchor).isActive = true }

        let sound = VideoInspector.group(L("Sound"), [microphoneBox, systemBox], spacing: 6)
        let quality = VideoInspector.group(L("Quality"), [qualityControl], spacing: 6)
        let codec = VideoInspector.group(L("Codec"), [codecControl], spacing: 6)
        let range = VideoInspector.group(L("Dynamic Range"), [hdrBox, hdrNote], spacing: 6)
        hdrNote.widthAnchor.constraint(equalTo: range.widthAnchor).isActive = true
        let captionGroup = VideoInspector.group(L("Captions"), [burnCaptionsBox, captionFilesBox, exportCaptionsButton], spacing: 6)
        captionGroup.setCustomSpacing(10, after: captionFilesBox)
        soundRows = [sound]
        lossyRows = [quality, codec]
        hdrRows = [range]
        captionRows = [captionGroup]
        let stack = NSStackView.vertical([
            VideoInspector.group(L("Presets"), [presets], spacing: 6),
            VideoInspector.group(L("Format"), [formatControl], spacing: 6),
            VideoInspector.group(L("Resolution"), [resolutionPopup], spacing: 6),
            VideoInspector.group(L("Frame Rate"), [fpsControl, fpsNote], spacing: 6),
            quality, codec, range, sound, captionGroup
        ], spacing: 14)
        for view in stack.arrangedSubviews { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        let scrollHost = NSView()
        scrollHost.translatesAutoresizingMaskIntoConstraints = false
        VideoInspector.scrolling(stack, in: scrollHost)
        for view in [scrollHost, actions] as [NSView] {
            pane.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            scrollHost.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            scrollHost.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            scrollHost.topAnchor.constraint(equalTo: pane.topAnchor),
            actions.topAnchor.constraint(equalTo: scrollHost.bottomAnchor, constant: 8),
            actions.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            actions.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
            actions.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -16)
        ])
        return pane
    }

    /// Shows an inspector tab.
    func show(_ tab: Tab) {
        let before = self.tab
        self.tab = tab
        tabControl.selectedSegment = tab.rawValue
        for (each, view) in tabPanes { view.isHidden = each != tab }
        // The Mask tab brings the mask lane, where masks are added.
        if (tab == .mask) != (before == .mask), info != nil { refreshTimeline() }
        if tab == .zoom { refreshZoomPane() }
        if tab == .speed { refreshSpeedPane() }
        if tab == .mask { refreshMaskPane() }
        placeCaptionsPane()
        if tab == .sound {
            refreshSoundPane()
            refreshCaptionsPane()
            checkCaptions()
        }
    }

    // MARK: Refresh

    private func refreshAll() {
        refreshHeader()
        refreshTimeline()
        refreshTimelineZoom()
        refreshTransport()
        refreshLookPane()
        refreshZoomPane()
        refreshSpeedPane()
        refreshMaskPane()
        refreshSoundPane()
        refreshExportPanel()
    }

    private func refreshHeader() {
        if let info {
            subtitle.stringValue = L("Original %@ · %@ · %@ · %@", VideoEditorFormat.clock(info.duration), Format.pixels(info.pixelSize),
                                     L("%d fps", Int(recordedFrameRate.rounded())), Format.bytes(info.byteCount))
        } else {
            subtitle.stringValue = loadError == nil ? L("Loading…") : ""
        }
    }

    private func refreshTransport() {
        let duration = info?.duration ?? 0
        let attributed = NSMutableAttributedString(string: VideoEditorFormat.clock(currentTime),
                                                   attributes: [.font: Theme.mono(13, .bold), .foregroundColor: Theme.text])
        attributed.append(NSAttributedString(string: " / " + VideoEditorFormat.clock(duration),
                                             attributes: [.font: Theme.mono(13), .foregroundColor: Theme.secondaryText]))
        timeLabel.attributedStringValue = attributed
        timeLabel.setAccessibilityLabel(L("%@ of %@", VideoEditorFormat.clock(currentTime), VideoEditorFormat.clock(duration)))
        let playing = isPlaying
        playButton.isPlaying = playing
        playButton.setAccessibilityLabel(playing ? L("Pause (Space)") : L("Play (Space)"))
        playButton.toolTip = playButton.accessibilityLabel()
        for control in [playButton, addZoomButton, speedUpButton, cutButton, trimButton, speedPopup] as [NSControl] { control.isEnabled = info != nil }
    }

    private func refreshTimeline() {
        let duration = info?.duration ?? 0
        let kept = edit.keptRange(duration: duration)
        timeline.start = kept.lowerBound
        timeline.end = kept.upperBound
        timeline.playhead = currentTime
        timeline.zooms = VideoZoom.normalized(edit.zooms ?? [], duration: duration)
        timeline.selectedZoom = selectedZoomID
        timeline.cuts = edit.cuts
        timeline.selectedCut = selectedCutID
        timeline.speeds = edit.speeds
        timeline.selectedSpeed = selectedSpeedID
        timeline.pointerHides = edit.pointerHides
        timeline.selectedPointerHide = selectedPointerHideID
        timeline.masks = edit.masks
        timeline.selectedMask = selectedMaskID
        timeline.canHidePointer = canHidePointer
        switch pointerState {
        case .none: timeline.pointerNote = L("No pointer was recorded")
        case .inVideo: timeline.pointerNote = L("The pointer is part of this recording's picture")
        case .drawable: timeline.pointerNote = L("Turn on Show Pointer to hide it in parts")
        }
        // Lanes with nothing to show are left out once the recording is loaded; Zoom and Speed always show.
        var hidden: Set<VideoTimelineView.OptionalLane> = []
        if let info {
            if edit.masks.isEmpty, tab != .mask { hidden.insert(.masks) }
            if pointerState != .drawable { hidden.insert(.pointer) }
            if keysState != .drawable { hidden.insert(.keys) }
            if captions?.lines.isEmpty != false { hidden.insert(.captions) }
            if !info.hasMicrophone { hidden.insert(.microphone) }
            if !info.hasSystemAudio { hidden.insert(.system) }
        }
        timeline.hiddenLanes = hidden
        timeline.captionLines = captions?.lines ?? []
        timeline.keyCards = keysState == .drawable && edit.keys != nil ? keyCards : []
        timeline.hiddenKeys = edit.hiddenKeys
        switch keysState {
        case .none: timeline.keysNote = L("No keys were recorded")
        case .inVideo: timeline.keysNote = L("The keys are part of this recording's picture")
        case .drawable: timeline.keysNote = edit.keys == nil ? L("Turn on Show Keys to leave out some of them") : L("No keys were recorded")
        }
        timeline.mutesMicrophone = edit.mutesMicrophone
        timeline.mutesSystemAudio = edit.mutesSystemAudio
        timeline.hasMicrophone = info?.hasMicrophone ?? false
        timeline.hasSystemAudio = info?.hasSystemAudio ?? false
        let length = edit.keptDuration(of: duration)
        let keep = NSMutableAttributedString(string: L("Keep") + " ", attributes: [.font: Theme.font(12, .semibold), .foregroundColor: Theme.text])
        keep.append(NSAttributedString(string: VideoEditorFormat.clock(kept.lowerBound, digits: 1) + " – " + VideoEditorFormat.clock(kept.upperBound, digits: 1),
                                       attributes: [.font: Theme.mono(12), .foregroundColor: Theme.text]))
        keep.append(NSAttributedString(string: " · " + L("Duration") + " ", attributes: [.font: Theme.font(12), .foregroundColor: Theme.text]))
        keep.append(NSAttributedString(string: VideoEditorFormat.clock(length, digits: 1),
                                       attributes: [.font: Theme.mono(12, .semibold), .foregroundColor: Theme.text]))
        keepLabel.attributedStringValue = info == nil ? NSAttributedString() : keep
        for (button, title, role, present) in [(microphoneMute, microphoneTitle, RecordingAudioRole.microphone, info?.hasMicrophone ?? false),
                                               (systemMute, systemTitle, .systemAudio, info?.hasSystemAudio ?? false)] {
            let muted = edit.mutes(role)
            button.isEnabled = present
            button.symbolName = muted ? "speaker.slash" : "speaker.wave.2"
            button.isSelectedState = false
            button.tint = muted ? Theme.warningText : nil
            button.setAccessibilityValue(muted ? L("Muted") : nil)
            let label = role == .microphone ? (muted ? L("Unmute Microphone") : L("Mute Microphone")) : (muted ? L("Unmute System Audio") : L("Mute System Audio"))
            button.setAccessibilityLabel(label)
            button.toolTip = label
            title.textColor = present && !muted ? Theme.text : Theme.secondaryText
        }
        refreshHeader()
    }

    private func refreshTimelineZoom() {
        let maximum = timeline.maximumMagnification
        timelineZoom.doubleValue = maximum > 1.0001 ? log(timeline.magnification) / log(maximum) : 0
        timelineZoom.setAccessibilityValue(String(format: "%.1f×", timeline.magnification))
        let enabled = info != nil && maximum > 1.0001
        timelineZoom.isEnabled = enabled
        timelineZoomOut.isEnabled = enabled && timeline.magnification > 1.0001
        timelineZoomIn.isEnabled = enabled && timeline.magnification < maximum - 0.0001
    }

    /// Zooms the timeline around the playhead when it's in view, else around the middle of what's shown.
    func zoomTimeline(to magnification: Double) {
        let inView = currentTime >= timeline.visibleStart && currentTime <= timeline.visibleStart + timeline.visibleLength
        timeline.setMagnification(magnification, around: inView ? currentTime : timeline.visibleStart + timeline.visibleLength / 2)
    }

    func zoomTimeline(by factor: Double) { zoomTimeline(to: timeline.magnification * factor) }

    private var pointerState: VideoLookPane.Pointer {
        guard let events, !events.cursor.isEmpty else { return .none }
        return events.inVideo.cursor ? .inVideo : .drawable
    }

    /// NeatShot draws the pointer, so it can be hidden in parts.
    private var canHidePointer: Bool { pointerState == .drawable && edit.cursor?.shows == true }

    /// Whether the editor can draw the recorded keys.
    private var keysState: VideoLookPane.Pointer {
        guard let events, !events.keys.isEmpty else { return .none }
        return events.inVideo.keys ? .inVideo : .drawable
    }

    /// The recording has clicks, and no rings in its picture.
    private var canRingClicks: Bool { events.map { !$0.clicks.isEmpty && !$0.inVideo.clicks } ?? false }

    private func refreshLookPane() {
        lookPane.refresh(look: edit.look ?? VideoLook(), cursor: edit.cursor, pointer: pointerState, rings: edit.clicks, canRing: canRingClicks,
                         clickSounds: events?.clicks.isEmpty == false ? edit.clickSounds : nil, keys: edit.keys, keysState: keysState,
                         motionBlur: edit.motionBlur, bubble: cameraMedia == nil ? nil : edit.bubble, canvas: previewCanvas, device: phoneDevice)
        refreshCropPad()
    }

    /// The phone a phone recording was made of, for its device frame; nil for any other recording.
    private var phoneDevice: RecordingEvents.Device? { events?.source.kind == .phone ? events?.source.device : nil }

    private func refreshCropPad() {
        lookPane.refreshCrop(edit.crop, frame: posterFrame?.picture, source: info?.pixelSize ?? CGSize(width: 16, height: 9))
    }

    private func refreshZoomPane() {
        let zooms = edit.zooms ?? []
        zoomPane.refresh(selected: selectedZoom, count: zooms.count, clicks: events.map { $0.clicks.count },
                         followsPointer: (events?.cursor.count ?? 0) > 1, frame: posterFrame?.picture, motion: edit.zoomMotion, kept: renderer.crop)
    }

    private func refreshSpeedPane() {
        var unhurried = edit
        unhurried.speeds = []
        let duration = info?.duration ?? 0
        speedPane.refresh(selected: selectedSpeed, count: edit.speeds.count,
                          shortened: max(0, unhurried.keptDuration(of: duration) - edit.keptDuration(of: duration)), typing: typingSpeeds.count)
    }

    private func refreshSoundPane() {
        soundPane.refresh(microphone: info?.hasMicrophone == true ? edit.microphoneVolume : nil, system: info?.hasSystemAudio == true ? edit.systemVolume : nil,
                          evensOut: edit.evensOutVoice, reducesNoise: edit.reducesNoise, voice: voiceState, noise: noiseState)
    }

    private func refreshExportPanel() {
        let settings = exportSettings
        let gif = settings.format == .gif
        formatControl.selectedSegment = gif ? 1 : 0
        let rates = offeredFrameRates
        if fpsControl.segmentCount != rates.count {
            fpsControl.segmentCount = rates.count
            for (index, rate) in rates.enumerated() { fpsControl.setLabel(String(rate), forSegment: index) }
        }
        fpsControl.selectedSegment = rates.firstIndex(of: settings.framesPerSecond) ?? rates.firstIndex(of: 30) ?? 0
        // GIF delays are counted in hundredths of a second; 60 fps isn't possible.
        for (index, rate) in rates.enumerated() { fpsControl.setEnabled(!gif || rate <= VideoExportSettings.gifMaxFramesPerSecond, forSegment: index) }
        qualityControl.selectedSegment = [VideoQuality.high, .standard, .small].firstIndex(of: settings.quality) ?? 1
        codecControl.selectedSegment = settings.codec == .hevc ? 1 : 0
        // HDR is HEVC.
        let keepsHDR = info?.isHDR == true && settings.keepsHDR
        codecControl.setEnabled(!keepsHDR, forSegment: 0)
        hdrBox.state = keepsHDR ? .on : .off
        hdrRows.forEach { $0.isHidden = gif || info?.isHDR != true }
        lossyRows.forEach { $0.isHidden = gif }
        soundRows.forEach { $0.isHidden = gif }
        for (button, preset) in zip(presetButtons, VideoExportPreset.all) {
            guard let info else { button.isChosen = false; button.byteSize = ""; continue }
            let made = preset.settings(for: info, current: settings, frameRate: suggestedFrameRate)
            button.isChosen = made == settings
            button.byteSize = Format.bytes(VideoExport.estimatedByteCount(info: info, edit: edit, settings: made))
        }

        resolutionPopup.removeAllItems()
        let canvas = info.map { VideoSceneLayout.canvasSize(source: edit.shownSize(of: $0.pixelSize), look: edit.look ?? VideoLook()) }
        let resolutions = canvas.map { VideoExport.resolutions(for: $0) } ?? [.original]
        for resolution in resolutions {
            let size = canvas.map { VideoExport.outputSize(source: $0, resolution: resolution, format: settings.format, codec: settings.codec) }
            let name = resolution.shortSide.map { "\($0)p" } ?? L("Original")
            resolutionPopup.addItem(withTitle: size.map { name + " · " + Format.pixels($0) } ?? name)
            resolutionPopup.lastItem?.representedObject = resolution.rawValue
        }
        resolutionPopup.selectItem(at: resolutions.firstIndex(of: settings.resolution) ?? 0)

        // Recorded frames shown more often look the same; zooms and a drawn pointer are worked out for every frame.
        let sourceFPS = info == nil ? 0 : Int(recordedFrameRate.rounded())
        if movesBetweenFrames {
            fpsNote.stringValue = !gif && settings.framesPerSecond < 60 ? L("Zooms, the pointer and sped-up parts look smoother at 60 fps.") : ""
        } else {
            fpsNote.stringValue = sourceFPS > 0 && settings.framesPerSecond > sourceFPS
                ? L("The recording has %d fps, so %d fps won't be smoother.", sourceFPS, settings.framesPerSecond) : ""
        }
        fpsNote.isHidden = fpsNote.stringValue.isEmpty

        microphoneBox.state = (info?.hasMicrophone ?? false) && !edit.mutesMicrophone ? .on : .off
        systemBox.state = (info?.hasSystemAudio ?? false) && !edit.mutesSystemAudio ? .on : .off

        let kept = edit.keptDuration(of: info?.duration ?? 0)
        let gifTooLong = gif && kept > RecordingOptions.gifMaxDuration + 0.005
        gifNote.isHidden = !gifTooLong
        if let info, let canvas {
            estimateValue.stringValue = L("About %@", Format.bytes(VideoExport.estimatedByteCount(info: info, edit: edit, settings: settings)))
            let size = VideoExport.outputSize(source: canvas, resolution: settings.resolution, format: settings.format, codec: settings.codec)
            let fps = gif ? min(settings.framesPerSecond, VideoExportSettings.gifMaxFramesPerSecond) : settings.framesPerSecond
            estimateDetail.stringValue = [VideoEditorFormat.clock(kept, digits: 1), Format.pixels(size), L("%d fps", fps),
                                          gif ? "GIF" : keepsHDR ? "HEVC HDR" : (settings.codec == .hevc ? "HEVC" : "H.264")].joined(separator: " · ")
        } else {
            estimateValue.stringValue = "–"
            estimateDetail.stringValue = ""
        }
        let exporting = exportTask != nil
        let canExport = info != nil && !exporting && !gifTooLong
        for button in [exportButton, copyButton, saveNewButton, headerExportButton, headerCopyButton, headerShareButton] { button.isEnabled = canExport }
        let editable = info != nil && !exporting
        for control in [formatControl, fpsControl, qualityControl, codecControl, resolutionPopup, hdrBox] as [NSControl] { control.isEnabled = editable }
        for button in presetButtons { button.isEnabled = editable }
        microphoneBox.isEnabled = editable && info?.hasMicrophone == true
        systemBox.isEnabled = editable && info?.hasSystemAudio == true
        let options = edit.captions ?? VideoCaptionOptions()
        captionRows.forEach { $0.isHidden = captions?.lines.isEmpty != false }
        burnCaptionsBox.state = options.drawsInExports ? .on : .off
        burnCaptionsBox.isEnabled = editable && options.shows
        captionFilesBox.state = options.writesFiles ? .on : .off
        captionFilesBox.isEnabled = editable
        captionFilesBox.isHidden = gif
        exportCaptionsButton.isEnabled = editable
    }

    // MARK: Preview

    /// 60 fps when zooms, a drawn pointer, rings or speed-ups move between the recording's frames, else the recording's
    /// rate: what exports start at and the preview plays at.
    var suggestedFrameRate: Int { VideoExportSettings.frameRate(recorded: recordedFrameRate, moves: movesBetweenFrames) }

    /// The rate the recording was made at. A file of a still screen holds fewer frames than that (ScreenCaptureKit
    /// sends only changes), so its own rate reads low; the events know the rate chosen.
    private var recordedFrameRate: Double {
        if let rate = events?.framesPerSecond, VideoExportSettings.frameRates.contains(rate) { return Double(rate) }
        return info?.framesPerSecond ?? 30
    }

    private var movesBetweenFrames: Bool { renderer.movesBetweenFrames || !edit.speeds.isEmpty }

    private func followEditFrameRate() {
        guard frameRateFollowsEdit, info != nil, exportSettings.format == .video else { return }
        exportSettings.framesPerSecond = suggestedFrameRate
    }

    /// The frame rates the export offers: 120 for a recording made at 120.
    private var offeredFrameRates: [Int] { VideoExportSettings.frameRates(recorded: info == nil ? 30 : recordedFrameRate) }

    /// The preview is always in standard range: an HDR recording is brought into it, as its export is by default.
    private func makeRenderer() -> VideoSceneRenderer {
        VideoSceneRenderer(edit: edit, sourceSize: info?.pixelSize ?? CGSize(width: 16, height: 9), duration: info?.duration ?? 0, events: events,
                           paths: pointerPaths, range: VideoColorRange(source: info?.isHDR == true))
    }

    /// The preview's frames: the canvas, at most `previewLongSide` long, both sides even.
    private var previewCanvas: CGSize {
        guard info != nil else { return CGSize(width: 16, height: 9) }
        let canvas = renderer.canvasSize
        let scale = min(1, Self.previewLongSide / max(1, max(canvas.width, canvas.height)))
        return CGSize(width: max(2, (canvas.width * scale / 2).rounded() * 2), height: max(2, (canvas.height * scale / 2).rounded() * 2))
    }

    /// A new player item for the kept parts, at the same moment of the recording.
    private func rebuildPlayerItem() {
        guard let videoTrack else { return }
        let clicks = edit.clickSounds ? events?.clicks.map(\.t) ?? [] : []
        guard let edited = try? VideoEditComposition(videoTrack: videoTrack, audioTracks: playedAudioTracks, timeMap: timeMap,
                                                     clicks: clickSound.flatMap { clicks.isEmpty ? nil : ($0, clicks) },
                                                     camera: cameraMedia.map { ($0.track, $0.range) }) else { return }
        editComposition = edited
        let item = AVPlayerItem(asset: edited.composition)
        playerCanvas = nil
        sceneSource = nil
        applySceneToPlayer(item)
        player.replaceCurrentItem(with: item)
        updateAudioMix()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            self?.playbackEnded()
        }
        let output = timeMap.outputTime(at: currentTime)
        player.seek(to: CMTime(seconds: output, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Gives the player the scene to draw with, or none for a plain recording. The compositor is set up again only when
    /// the frames' size, rate or plainness changes; otherwise the new renderer is swapped in.
    private func applySceneToPlayer(_ item: AVPlayerItem? = nil) {
        guard let item = item ?? player.currentItem, let editComposition else { return }
        if renderer.isPlain {
            if playerCanvas != nil || item.videoComposition != nil { item.videoComposition = nil }
            playerCanvas = nil
            sceneSource = nil
            stage.canvasSize = info?.pixelSize ?? stage.canvasSize
            return
        }
        let canvas = previewCanvas
        stage.canvasSize = canvas
        let frameRate = suggestedFrameRate
        if let sceneSource, playerCanvas == canvas, playerFrameRate == frameRate {
            sceneSource.renderer = renderer
            return
        }
        let source = VideoSceneSource(renderer: renderer, timeMap: timeMap, orientation: orientation, samples: Self.previewSamples)
        sceneSource = source
        playerCanvas = canvas
        playerFrameRate = frameRate
        item.videoComposition = editComposition.videoComposition(scene: source, renderSize: canvas, framesPerSecond: frameRate)
    }

    /// The look, zooms or pointer changed: draw with them from now on.
    private func sceneChanged() {
        renderer = makeRenderer()
        applySceneToPlayer()
        renderPoster()
    }

    /// The paused frame, drawn as an image so it also shows in window snapshots.
    private func showPoster(at time: TimeInterval) {
        guard let posterGenerator else { return }
        if let frame = posterFrame, abs(frame.time - time) < 0.0001 { renderPoster(); return }
        posterGenerator.cancelAllCGImageGeneration()
        posterGenerator.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 6000)) { [weak self] image, _, _ in
            guard let image else { return }
            let picture = VideoPadPicture.make(image)
            DispatchQueue.main.async {
                guard let self, !self.isPlaying, abs(self.currentTime - time) < 0.0001 else { return }
                guard let frames = self.cameraFrames else { self.showPosterFrame(time, image, picture: picture, camera: nil); return }
                // With the camera's picture at that moment.
                Task { @MainActor [weak self] in
                    let camera = await frames.frame(at: time)
                    guard let self, !self.isPlaying, abs(self.currentTime - time) < 0.0001 else { return }
                    self.showPosterFrame(time, image, picture: picture, camera: camera)
                }
            }
        }
    }

    private func showPosterFrame(_ time: TimeInterval, _ image: CGImage, picture: CGImage, camera: CGImage?) {
        posterFrame = (time, image, picture, camera)
        renderPoster()
        if tab == .zoom { refreshZoomPane() }
        if tab == .mask { refreshMaskPane() }
        if tab == .look { refreshCropPad() }
    }

    /// Draws the paused frame with the current look and zooms off the main thread; changes made meanwhile draw once more after.
    private func renderPoster() {
        guard let frame = posterFrame, !isPlaying else { return }
        let renderer = self.renderer
        if renderer.isPlain {
            posterView.image = NSImage(cgImage: frame.image, size: NSSize(width: frame.image.width, height: frame.image.height))
            posterShown = (frame.time, renderer)
            posterView.isHidden = false
            posterDirty = false
            return
        }
        guard !posterRendering else { posterDirty = true; return }
        posterRendering = true
        posterDirty = false
        let canvas = previewCanvas
        // Blurred as the export is.
        let shutter = 1 / Double(max(1, exportSettings.framesPerSecond))
        Self.posterQueue.async { [weak self] in
            let drawn = renderer.image(for: CIImage(cgImage: frame.image), camera: frame.camera.map { CIImage(cgImage: $0) }, at: frame.time, canvas: canvas,
                                       shutter: shutter)
            let image = VideoSceneCompositor.render(drawn, size: canvas)
            DispatchQueue.main.async {
                guard let self else { return }
                self.posterRendering = false
                // A drawing for an older look still shows while the next one draws, unless the frame is plain again.
                if let image, !self.isPlaying, self.posterFrame?.time == frame.time, !self.renderer.isPlain {
                    self.posterView.image = NSImage(cgImage: image, size: canvas)
                    self.posterShown = (frame.time, renderer)
                    self.posterView.isHidden = false
                }
                if self.posterDirty || self.renderer !== renderer || self.posterFrame?.time != frame.time { self.renderPoster() }
            }
        }
    }

    // MARK: Playback

    var isPlaying: Bool { player.rate != 0 }

    private func togglePlayback() {
        guard info != nil else { return }
        if isPlaying {
            player.pause()
            showPoster(at: currentTime)
        } else {
            let first = timeMap.parts.first?.lowerBound ?? 0, last = timeMap.parts.last?.upperBound ?? 0
            if currentTime < first || currentTime >= last - 0.02 { currentTime = first }
            let output = timeMap.outputTime(at: currentTime)
            playStart = output
            player.seek(to: CMTime(seconds: output, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero)
            player.playImmediately(atRate: playbackSpeed)
        }
        refreshTransport()
    }

    private func playerTimeChanged(_ seconds: TimeInterval) {
        guard isPlaying, seconds.isFinite else { return }
        // The paused frame stays until the player moves on from it, so starting doesn't flash an older frame.
        if !posterView.isHidden, seconds > playStart + 0.001 { posterView.isHidden = true }
        currentTime = timeMap.sourceTime(at: seconds)
        timeline.playhead = currentTime
        timeline.reveal(currentTime, paging: true)
        followCaptions()
        refreshTransport()
    }

    private func playbackEnded() {
        player.pause()
        currentTime = timeMap.parts.last?.upperBound ?? currentTime
        timeline.playhead = currentTime
        followCaptions()
        showPoster(at: currentTime)
        refreshTransport()
    }

    /// Moves the playhead (paused) to `time` within the recording. A moment that is cut or trimmed away still shows.
    func seek(to time: TimeInterval) {
        let duration = info?.duration ?? 0
        currentTime = min(max(0, time.isFinite ? time : 0), duration)
        let output = timeMap.outputTime(at: currentTime)
        let tolerance = CMTime(seconds: 0.5 / max(1, info?.framesPerSecond ?? 30), preferredTimescale: 6000)
        player.seek(to: CMTime(seconds: output, preferredTimescale: 6000), toleranceBefore: tolerance, toleranceAfter: tolerance)
        timeline.playhead = currentTime
        followCaptions()
        if !isPlaying { showPoster(at: currentTime) }
        refreshTransport()
    }

    private func scrub(to time: TimeInterval) {
        if isPlaying { player.pause() }
        seek(to: time)
    }

    private func speedChanged() {
        let index = max(0, speedPopup.indexOfSelectedItem)
        playbackSpeed = Self.speeds[min(index, Self.speeds.count - 1)]
        player.defaultRate = playbackSpeed
        if isPlaying { player.rate = playbackSpeed }
        speedPopup.setAccessibilityValue(Self.speedTitle(playbackSpeed))
    }

    private static func speedTitle(_ speed: Float) -> String {
        (speed == speed.rounded() ? String(Int(speed)) : String(format: "%.1f", speed)) + "×"
    }

    /// Steps the playhead by `seconds` (a frame, or a second with ⇧).
    func step(by seconds: TimeInterval) {
        if isPlaying { player.pause() }
        seek(to: currentTime + seconds)
        timeline.reveal(currentTime)
    }

    // MARK: Trim

    func setStartAtPlayhead() {
        guard let info else { return }
        let end = edit.keptRange(duration: info.duration).upperBound
        // At or past the end the end moves too, so the clip keeps running to the recording's end.
        if currentTime >= end - 0.01 { edit.end = nil }
        edit.start = currentTime
        commitEdit()
    }

    func setEndAtPlayhead() {
        guard info != nil else { return }
        if currentTime <= edit.start + 0.01 { edit.start = 0 }
        edit.end = currentTime
        commitEdit()
    }

    func resetTrim() {
        edit.start = 0
        edit.end = nil
        commitEdit()
    }

    /// Setting the start and end at the playhead, and resetting them, from the transport's Trim button.
    func makeTrimMenu() -> NSMenu {
        let menu = MainUI.ActionMenu()
        menu.autoenablesItems = false
        let start = menu.add(L("Set Start"), identifier: "video.trim.start") { [weak self] in self?.setStartAtPlayhead() }
        let end = menu.add(L("Set End"), identifier: "video.trim.end") { [weak self] in self?.setEndAtPlayhead() }
        // Shown as the keys that do the same outside the menu.
        for (item, key) in [(start, "i"), (end, "o")] {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = []
        }
        menu.addItem(.separator())
        let reset = menu.add(L("Reset Trim"), symbol: "arrow.uturn.backward", identifier: "video.trim.reset") { [weak self] in self?.resetTrim() }
        reset.isEnabled = edit.start > 0 || edit.end != nil
        return menu
    }

    private func showTrimMenu() {
        guard info != nil else { return }
        makeTrimMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: trimButton.bounds.height + 4), in: trimButton)
    }

    private func trimChanged(start: TimeInterval, end: TimeInterval, finished: Bool) {
        guard let info else { return }
        let movedStart = abs(start - edit.keptRange(duration: info.duration).lowerBound) > 0.0001
        edit.start = start
        edit.end = end
        if finished { commitEdit() } else { edit = edit.clamped(duration: info.duration); refreshTimeline(); refreshExportPanel() }
        // The preview follows the handle being dragged.
        scrub(to: movedStart ? start : max(start, end - (timeline.frameStep)))
    }

    func toggleMute(_ role: RecordingAudioRole) { setMuted(role, !edit.mutes(role)) }

    func setMuted(_ role: RecordingAudioRole, _ muted: Bool) {
        if role == .microphone { edit.mutesMicrophone = muted } else { edit.mutesSystemAudio = muted }
        updateAudioMix()
        commitEdit()
    }

    private func updateAudioMix() {
        guard let item = player.currentItem, let editComposition else { return }
        item.audioMix = editComposition.audioMix { [edit, voiceLoudness] in edit.volume(of: $0, voice: voiceLoudness) }
    }

    // MARK: Sound

    /// The recording's sound tracks as they play: the microphone without its noise while the edit reduces noise.
    private var playedAudioTracks: [(track: AVAssetTrack, role: RecordingAudioRole)] {
        guard edit.reducesNoise, let denoised = denoisedVoice else { return audioTracks }
        return audioTracks.map { $0.role == .microphone ? (denoised.track, $0.role) : $0 }
    }

    /// How loud a track plays, 0 to 2; the drag goes on while `continuous`.
    func setVolume(_ role: RecordingAudioRole, _ volume: Double, continuous: Bool = false) {
        let volume = min(max(volume, VideoVoice.volumes.lowerBound), VideoVoice.volumes.upperBound)
        if role == .microphone { edit.microphoneVolume = volume } else { edit.systemVolume = volume }
        updateAudioMix()
        if continuous { refreshSoundPane() } else { commitEdit() }
    }

    func setEvensOutVoice(_ on: Bool) {
        guard on != edit.evensOutVoice else { return }
        edit.evensOutVoice = on
        // Off at once; on at once too when the voice was measured before.
        updateAudioMix()
        commitEdit()
        prepareVoice()
    }

    func setReducesNoise(_ on: Bool) {
        guard on != edit.reducesNoise else { return }
        edit.reducesNoise = on
        commitEdit()
        prepareVoice()
    }

    /// Makes what the edit's sound needs, in the background: the microphone without its noise, then its loudness. The
    /// preview plays the microphone as recorded until the copy is there.
    private func prepareVoice() {
        voiceTask?.cancel()
        guard info?.hasMicrophone == true else { return }
        let source = videoURL, reduces = edit.reducesNoise, evens = edit.evensOutVoice
        if !reduces { noiseState = .idle }
        if !evens { voiceState = .idle }
        // Back to the microphone as recorded.
        if !reduces, denoisedVoice != nil {
            denoisedVoice = nil
            voiceLoudness = nil
            // Measured again, as recorded: what was said of the copy no longer holds.
            if evens { voiceState = .measuring }
            rebuildPlayerItem()
        }
        let progress: @MainActor @Sendable (Double) -> Void = { [weak self] done in
            guard let self, case .reducing = self.noiseState else { return }
            self.noiseState = .reducing(done)
            self.refreshSoundPane()
        }
        voiceTask = Task { @MainActor [weak self] in
            if reduces, self?.denoisedVoice == nil {
                self?.noiseState = .reducing(0)
                self?.refreshSoundPane()
                do {
                    _ = try await VideoVoice.denoisedCopy(source: source, progress: progress)
                    let copy = try await VideoVoice.microphone(of: source, denoised: true)
                    guard let self, !Task.isCancelled else { return }
                    self.denoisedVoice = copy
                    self.voiceLoudness = nil
                    self.noiseState = .idle
                    self.rebuildPlayerItem()
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.noiseState = .failed(L("The noise couldn't be reduced: %@", error.localizedDescription))
                    self.refreshSoundPane()
                    return
                }
            }
            guard evens, !Task.isCancelled else { self?.refreshSoundPane(); return }
            if self?.voiceLoudness == nil {
                let denoised = reduces && self?.denoisedVoice != nil
                self?.voiceState = .measuring
                self?.refreshSoundPane()
                do {
                    let measured = try await VideoVoice.loudness(source: source, denoised: denoised)
                    guard let self, !Task.isCancelled else { return }
                    self.voiceLoudness = measured
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.voiceState = .failed(L("Your voice couldn't be measured: %@", error.localizedDescription))
                    self.refreshSoundPane()
                    return
                }
            }
            guard let self else { return }
            self.voiceState = self.voiceLoudness?.integrated == nil ? .silent : .evened(self.voiceLoudness.map(VideoVoice.gain(for:)) ?? 0)
            self.updateAudioMix()
            self.refreshSoundPane()
        }
    }

    /// Plays NeatShot's click sound at each recorded click, in the preview and exports.
    func setClickSounds(_ on: Bool) {
        guard on != edit.clickSounds else { return }
        edit.clickSounds = on
        commitEdit()
    }

    // MARK: Zooms

    private var selectedZoom: VideoZoom? { selectedZoomID.flatMap { id in edit.zooms?.first { $0.id == id } } }

    /// Chooses a zoom (nil: none) and shows its settings.
    func selectZoom(_ id: UUID?) {
        selectedZoomID = id.flatMap { id in edit.zooms?.contains { $0.id == id } == true ? id : nil }
        timeline.selectedZoom = selectedZoomID
        if selectedZoomID != nil, selectedCutID != nil { selectedCutID = nil; timeline.selectedCut = nil }
        if selectedZoomID != nil, selectedSpeedID != nil { selectedSpeedID = nil; timeline.selectedSpeed = nil; refreshSpeedPane() }
        if selectedZoomID != nil { selectPointerHide(nil); selectMask(nil) }
        if let zoom = selectedZoom {
            show(.zoom)
            // Show the zoom at its closest, unless the playhead is already in it.
            if !(zoom.start...zoom.end).contains(currentTime) { seek(to: min(zoom.end, zoom.start + zoom.ramp(edit.zoomMotion))) }
        }
        refreshZoomPane()
    }

    /// Adds a zoom centered on `time` in the free time around it and chooses it.
    func addZoom(around time: TimeInterval) {
        let others = edit.zooms ?? []
        // Inside a zoom there's no room for another: that one is chosen instead.
        if let inside = others.first(where: { $0.start <= time && time <= $0.end }) { selectZoom(inside.id); return }
        guard let info, let start = timeline.ghostStart(at: time) else { return }
        let after = others.filter { $0.start >= time }.map(\.start).min() ?? info.duration
        let end = min(after, start + VideoZoom.defaultLength)
        guard end - start >= VideoZoom.minimumLength - 0.0001 else { return }
        let follows = (events?.cursor.count ?? 0) > 1
        let zoom = VideoZoom(start: start, end: end, focus: follows ? nil : CGPoint(x: 0.5, y: 0.5))
        edit.zooms = VideoZoom.normalized(others + [zoom], duration: info.duration)
        commitEdit()
        selectZoom(zoom.id)
    }

    func addZoomAtPlayhead() { addZoom(around: currentTime) }

    /// The zooms while one is dragged on the timeline; saved when the drag ends.
    func setZooms(_ zooms: [VideoZoom], finished: Bool) {
        guard let info else { return }
        edit.zooms = VideoZoom.normalized(zooms, duration: info.duration)
        if finished { commitEdit() } else { timeline.zooms = edit.zooms ?? []; sceneChanged() }
        refreshZoomPane()
    }

    func setZoomScale(_ scale: Double, continuous: Bool = false) {
        changeSelectedZoom(save: !continuous) { $0.scale = scale }
    }

    /// Aims the chosen zoom at a point of the recording (fractions, origin top left), or at the pointer for nil.
    func setZoomFocus(_ focus: CGPoint?, continuous: Bool = false) {
        changeSelectedZoom(save: !continuous) { $0.focus = focus }
    }

    /// Moves the chosen zoom in and out as `motion`, or as all the others for nil.
    func setZoomMotion(_ motion: VideoZoomMotion?) {
        guard let id = selectedZoomID, var zooms = edit.zooms?.sorted(by: { $0.start < $1.start }),
              let index = zooms.firstIndex(where: { $0.id == id }), zooms[index].motion != motion else { return }
        zooms[index] = retimed(zooms, index) { $0.moving(motion, default: edit.zoomMotion, firstClick: $1, earliest: $2) }
        edit.zooms = zooms
        commitEdit()
        refreshZoomPane()
    }

    /// How zooms without their own motion move in and out.
    func setAllZoomMotion(_ motion: VideoZoomMotion) {
        guard motion != edit.zoomMotion else { return }
        if var zooms = edit.zooms?.sorted(by: { $0.start < $1.start }) {
            for index in zooms.indices where zooms[index].motion == nil {
                zooms[index] = retimed(zooms, index) { $0.moving(nil, default: motion, firstClick: $1, earliest: $2) }
            }
            edit.zooms = zooms
        }
        edit.zoomMotion = motion
        commitEdit()
        refreshZoomPane()
    }

    /// The zoom at `index` changed by `move`, given the first recorded click it zooms on and where the zoom before it ends.
    private func retimed(_ zooms: [VideoZoom], _ index: Int, _ move: (VideoZoom, TimeInterval?, TimeInterval) -> VideoZoom) -> VideoZoom {
        let zoom = zooms[index]
        let firstClick = events?.clicks.map(\.t).filter { $0 > zoom.start && $0 < zoom.end }.min()
        return move(zoom, firstClick, index > 0 ? zooms[index - 1].end : 0)
    }

    private func changeSelectedZoom(save: Bool, _ change: (inout VideoZoom) -> Void) {
        guard let id = selectedZoomID, let index = edit.zooms?.firstIndex(where: { $0.id == id }) else { return }
        change(&edit.zooms![index])
        if save { commitEdit() } else { timeline.zooms = edit.zooms ?? []; sceneChanged() }
        refreshZoomPane()
    }

    func deleteSelectedZoom() {
        guard let id = selectedZoomID else { return }
        edit.zooms?.removeAll { $0.id == id }
        selectedZoomID = nil
        commitEdit()
        refreshZoomPane()
    }

    /// Makes the zooms from the recorded clicks again: automatic zooms are replaced; zooms made by hand stay.
    func makeAutomaticZooms() {
        guard let info, let events else { return }
        let manual = (edit.zooms ?? []).filter { !$0.isAutomatic }
        let made = VideoZoom.automatic(from: events, duration: info.duration, motion: edit.zoomMotion).filter { zoom in
            !manual.contains { $0.start < zoom.end && zoom.start < $0.end }
        }
        edit.zooms = VideoZoom.normalized(manual + made, duration: info.duration)
        selectedZoomID = nil
        commitEdit()
        refreshZoomPane()
    }

    func removeAllZooms() {
        edit.zooms = []
        selectedZoomID = nil
        commitEdit()
        refreshZoomPane()
    }

    // MARK: Cuts

    /// Chooses a cut (nil: none). Only one zoom, speed-up or cut is chosen at a time.
    func selectCut(_ id: UUID?) {
        selectedCutID = id.flatMap { id in edit.cuts.contains { $0.id == id } ? id : nil }
        timeline.selectedCut = selectedCutID
        if selectedCutID != nil, selectedZoomID != nil {
            selectedZoomID = nil
            timeline.selectedZoom = nil
            refreshZoomPane()
        }
        if selectedCutID != nil, selectedSpeedID != nil { selectedSpeedID = nil; timeline.selectedSpeed = nil; refreshSpeedPane() }
        if selectedCutID != nil { selectPointerHide(nil); selectMask(nil) }
    }

    /// Cuts `cutLength` from `time`, less where the next cut or the recording's end comes first, and chooses it;
    /// inside a cut, that cut is chosen instead.
    func addCut(at time: TimeInterval) {
        guard let info else { return }
        if let inside = edit.cuts.first(where: { $0.start <= time && time < $0.end }) { selectCut(inside.id); return }
        let next = edit.cuts.filter { $0.start > time }.map(\.start).min() ?? info.duration
        let end = min(next, time + Self.cutLength, info.duration)
        guard end - time >= VideoCut.minimumLength else { return }
        let cut = VideoCut(start: time, end: end)
        edit.cuts.append(cut)
        commitEdit()
        selectCut(cut.id)
    }

    func addCutAtPlayhead() { addCut(at: currentTime) }

    /// The cuts while one is dragged on the timeline; the player follows when the drag ends.
    func setCuts(_ cuts: [VideoCut], finished: Bool) {
        guard info != nil else { return }
        edit.cuts = cuts
        // Cuts that come to touch merge once the drag ends, not during it, or the one dragged would be gone.
        if finished { commitEdit() } else { refreshTimeline(); refreshExportPanel() }
    }

    /// Restores the chosen cut's part.
    func deleteSelectedCut() {
        guard let id = selectedCutID else { return }
        edit.cuts.removeAll { $0.id == id }
        selectedCutID = nil
        commitEdit()
    }

    /// Deletes the chosen zoom, speed-up, mask or hidden part, or restores the chosen cut.
    func deleteSelection() {
        if selectedZoomID != nil { deleteSelectedZoom() } else if selectedSpeedID != nil { deleteSelectedSpeed() }
        else if selectedMaskID != nil { deleteSelectedMask() }
        else if selectedPointerHideID != nil { deleteSelectedPointerHide() } else { deleteSelectedCut() }
    }

    // MARK: Hidden pointer

    /// Chooses a part with the pointer hidden (nil: none).
    func selectPointerHide(_ id: UUID?) {
        selectedPointerHideID = id.flatMap { id in edit.pointerHides.contains { $0.id == id } ? id : nil }
        timeline.selectedPointerHide = selectedPointerHideID
        guard selectedPointerHideID != nil else { return }
        if selectedZoomID != nil { selectZoom(nil) }
        if selectedSpeedID != nil { selectSpeed(nil) }
        if selectedCutID != nil { selectCut(nil) }
        selectMask(nil)
    }

    /// Hides the pointer for `VideoPointerHide.defaultLength` centered on `time` in the free time around it, and
    /// chooses that part; inside one, that one is chosen instead.
    func addPointerHide(around time: TimeInterval) {
        guard let info, canHidePointer else { return }
        if let inside = edit.pointerHides.first(where: { $0.start <= time && time <= $0.end }) { selectPointerHide(inside.id); return }
        guard let start = timeline.hideGhostStart(at: time) else { return }
        let after = edit.pointerHides.filter { $0.start >= time }.map(\.start).min() ?? info.duration
        let end = min(after, start + VideoPointerHide.defaultLength)
        guard end - start >= VideoPointerHide.minimumLength - 0.0001 else { return }
        let hide = VideoPointerHide(start: start, end: end)
        edit.pointerHides = VideoPointerHide.normalized(edit.pointerHides + [hide], duration: info.duration)
        commitEdit()
        selectPointerHide(hide.id)
    }

    /// The hidden parts while one is dragged on the timeline.
    func setPointerHides(_ hides: [VideoPointerHide], finished: Bool) {
        guard let info else { return }
        edit.pointerHides = VideoPointerHide.normalized(hides, duration: info.duration)
        if finished { commitEdit() } else { timeline.pointerHides = edit.pointerHides; sceneChanged() }
    }

    func deleteSelectedPointerHide() {
        guard let id = selectedPointerHideID else { return }
        edit.pointerHides.removeAll { $0.id == id }
        selectedPointerHideID = nil
        commitEdit()
    }

    // MARK: Masks

    private var selectedMask: VideoMask? { selectedMaskID.flatMap { id in edit.masks.first { $0.id == id } } }

    /// Chooses a mask (nil: none) and shows it in the Mask tab, with the playhead in it.
    func selectMask(_ id: UUID?) {
        selectedMaskID = id.flatMap { id in edit.masks.contains { $0.id == id } ? id : nil }
        timeline.selectedMask = selectedMaskID
        if let mask = selectedMask {
            if selectedZoomID != nil { selectZoom(nil) }
            if selectedSpeedID != nil { selectSpeed(nil) }
            if selectedCutID != nil { selectCut(nil) }
            if selectedPointerHideID != nil { selectPointerHide(nil) }
            show(.mask)
            // Past a highlight's fade, so the preview shows it as it'll be.
            if !(mask.start..<mask.end).contains(currentTime) { seek(to: mask.start + min(0.5, (mask.end - mask.start) / 2)) }
        }
        refreshMaskPane()
    }

    /// Adds a mask `VideoMask.defaultLength` long centered on `time` and chooses it. Masks may overlap, so there's
    /// always room.
    func addMask(around time: TimeInterval) {
        guard let info, info.duration >= VideoMask.minimumLength else { return }
        let start = timeline.maskGhostStart(at: time)
        insertMask(VideoMask(start: start, end: min(info.duration, start + VideoMask.defaultLength)))
    }

    /// Adds a mask from the playhead, `VideoMask.defaultLength` long or to the end, and chooses it.
    func addMaskAtPlayhead() {
        guard let info, info.duration >= VideoMask.minimumLength else { return }
        let start = min(max(0, currentTime), info.duration - VideoMask.minimumLength)
        insertMask(VideoMask(start: start, end: min(info.duration, start + VideoMask.defaultLength)))
    }

    private func insertMask(_ mask: VideoMask) {
        guard let info else { return }
        edit.masks = VideoMask.normalized(edit.masks + [mask], duration: info.duration)
        commitEdit()
        selectMask(mask.id)
    }

    /// The masks while one is dragged on the timeline.
    func setMasks(_ masks: [VideoMask], finished: Bool) {
        guard let info else { return }
        edit.masks = VideoMask.normalized(masks, duration: info.duration)
        if finished { commitEdit() } else { timeline.masks = edit.masks; sceneChanged(); refreshMaskPane() }
    }

    /// Changes the chosen mask; while a slider or its area is dragged, only the preview follows, and letting go is one
    /// step to undo.
    private func changeMask(continuous: Bool = false, _ body: (inout VideoMask) -> Void) {
        guard let info, let index = edit.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        body(&edit.masks[index])
        edit.masks = VideoMask.normalized(edit.masks, duration: info.duration)
        if continuous { sceneChanged() } else { commitEdit() }
    }

    func setMaskKind(_ kind: VideoMask.Kind) { changeMask { $0.kind = kind } }

    func setMaskAmount(_ amount: Double, continuous: Bool) {
        changeMask(continuous: continuous) { $0.amount = amount.isFinite ? min(max(amount, 0), 1) : $0.amount }
    }

    func setMaskArea(_ area: CGRect, continuous: Bool) { changeMask(continuous: continuous) { $0.rect = VideoMask.area(area) } }

    func deleteSelectedMask() {
        guard let id = selectedMaskID else { return }
        edit.masks.removeAll { $0.id == id }
        selectedMaskID = nil
        commitEdit()
    }

    func removeAllMasks() {
        guard !edit.masks.isEmpty else { return }
        edit.masks = []
        selectedMaskID = nil
        commitEdit()
    }

    private func refreshMaskPane() {
        maskPane.refresh(selected: selectedMask, count: edit.masks.count, frame: posterFrame?.picture, source: info?.pixelSize ?? CGSize(width: 16, height: 9))
    }

    // MARK: Crop

    /// Keeps part of the recording (nil: all of it). While its edges are dragged only the Look tab's picture follows;
    /// the preview changes once they're let go, as one step to undo.
    func setCrop(_ crop: CGRect?, continuous: Bool) {
        guard !continuous else { return }
        let crop = VideoCrop.normalized(crop)
        guard crop != edit.crop else { refreshCropPad(); return }
        edit.crop = crop
        commitEdit()
    }

    // MARK: Speed-ups

    private var selectedSpeed: VideoSpeed? { selectedSpeedID.flatMap { id in edit.speeds.first { $0.id == id } } }

    /// Chooses a speed-up (nil: none) and shows its rate.
    func selectSpeed(_ id: UUID?) {
        selectedSpeedID = id.flatMap { id in edit.speeds.contains { $0.id == id } ? id : nil }
        timeline.selectedSpeed = selectedSpeedID
        if selectedSpeedID != nil, selectedZoomID != nil { selectedZoomID = nil; timeline.selectedZoom = nil; refreshZoomPane() }
        if selectedSpeedID != nil, selectedCutID != nil { selectedCutID = nil; timeline.selectedCut = nil }
        if selectedSpeedID != nil { selectPointerHide(nil); selectMask(nil) }
        if let speed = selectedSpeed {
            show(.speed)
            // Space then plays it from its start, unless the playhead is already in it.
            if !(speed.start...speed.end).contains(currentTime) { seek(to: speed.start) }
        }
        refreshSpeedPane()
    }

    /// Adds a speed-up centered on `time` in the free time around it and chooses it; inside a speed-up, that one is
    /// chosen instead.
    func addSpeed(around time: TimeInterval) {
        guard let info else { return }
        if let inside = edit.speeds.first(where: { $0.start <= time && time <= $0.end }) { selectSpeed(inside.id); return }
        guard let start = timeline.speedGhostStart(at: time) else { return }
        let after = edit.speeds.filter { $0.start >= time }.map(\.start).min() ?? info.duration
        let end = min(after, start + VideoSpeed.defaultLength)
        guard end - start >= VideoSpeed.minimumLength - 0.0001 else { return }
        insertSpeed(VideoSpeed(start: start, end: end))
    }

    /// Speeds up `VideoSpeed.defaultLength` from the playhead, less where the next speed-up or the recording's end
    /// comes first; with too little room there, centered on the playhead instead.
    func addSpeedAtPlayhead() {
        guard let info else { return }
        let time = currentTime
        if let inside = edit.speeds.first(where: { $0.start <= time && time < $0.end }) { selectSpeed(inside.id); return }
        let next = edit.speeds.filter { $0.start > time }.map(\.start).min() ?? info.duration
        let end = min(next, time + VideoSpeed.defaultLength)
        if end - time >= VideoSpeed.minimumLength { insertSpeed(VideoSpeed(start: time, end: end)) } else { addSpeed(around: time) }
    }

    private func insertSpeed(_ speed: VideoSpeed) {
        guard let info else { return }
        edit.speeds = VideoSpeed.normalized(edit.speeds + [speed], duration: info.duration)
        commitEdit()
        selectSpeed(speed.id)
    }

    /// The speed-ups while one is dragged on the timeline; the player follows when the drag ends.
    func setSpeeds(_ speeds: [VideoSpeed], finished: Bool) {
        guard let info else { return }
        edit.speeds = VideoSpeed.normalized(speeds, duration: info.duration)
        if finished { commitEdit() } else { refreshTimeline(); refreshExportPanel(); refreshSpeedPane() }
    }

    /// Plays a speed-up (the chosen one for nil) `rate` times faster than recorded.
    func setSpeedRate(_ rate: Double, of id: UUID? = nil) {
        guard let id = id ?? selectedSpeedID, let index = edit.speeds.firstIndex(where: { $0.id == id }) else { return }
        edit.speeds[index].rate = rate
        commitEdit()
    }

    func deleteSelectedSpeed() {
        guard let id = selectedSpeedID else { return }
        edit.speeds.removeAll { $0.id == id }
        selectedSpeedID = nil
        commitEdit()
    }

    func removeAllSpeeds() {
        edit.speeds = []
        selectedSpeedID = nil
        commitEdit()
    }

    // MARK: Look

    func setLook(_ look: VideoLook, continuous: Bool = false) {
        edit.look = look.isPlain ? nil : look
        if continuous { sceneChanged() } else { commitEdit() }
    }

    func setCursor(_ style: VideoCursorStyle?, continuous: Bool = false) {
        edit.cursor = style
        if continuous { sceneChanged() } else { commitEdit() }
    }

    /// How much moving zooms and the drawn pointer blur, 0 for none.
    func setMotionBlur(_ amount: Double, continuous: Bool = false) {
        edit.motionBlur = min(max(amount, 0), 1)
        if continuous { sceneChanged() } else { commitEdit() }
    }

    func setClickRings(_ style: VideoClickStyle?) {
        edit.clicks = style
        commitEdit()
    }

    /// The recorded keys drawn as `style`, or not at all.
    func setKeys(_ style: VideoKeysStyle?, continuous: Bool = false) {
        edit.keys = style
        if continuous { sceneChanged() } else { commitEdit() }
    }

    /// The camera's bubble, for a recording with the camera beside it.
    func setBubble(_ style: VideoBubble, continuous: Bool = false) {
        guard cameraMedia != nil else { return }
        edit.bubble = style.clamped(canvas: previewCanvas)
        if continuous { sceneChanged(); refreshLookPane() } else { commitEdit() }
    }

    /// The bubble dragged in the preview by `moved` (fractions of the canvas, origin top left) since the drag began;
    /// near a corner it settles in it.
    func dragBubble(by moved: CGVector, finished: Bool) {
        guard let start = draggedBubble ?? edit.bubble, start.shows else { return }
        draggedBubble = finished ? nil : start
        var style = start
        style.center = CGPoint(x: start.center.x + moved.dx, y: start.center.y + moved.dy)
        style = style.clamped(canvas: previewCanvas)
        let canvas = previewCanvas
        if let corner = VideoBubble.Corner.allCases.first(where: { corner in
            let placed = style.place(in: corner, canvas: canvas)
            return hypot((placed.x - style.center.x) * canvas.width, (placed.y - style.center.y) * canvas.height) < 0.03 * min(canvas.width, canvas.height)
        }) { style.center = style.place(in: corner, canvas: canvas) }
        if finished, style == edit.bubble, edit == savedEdit { return }
        setBubble(style, continuous: !finished)
    }

    /// Where the bubble is in the preview now, in the canvas's pixels; nil when none shows.
    var bubbleRectForTesting: CGRect? { renderer.bubbleRect(at: currentTime, canvas: previewCanvas) }
    var previewCanvasForTesting: CGSize { previewCanvas }

    /// 2× speed-ups for the recorded typing not sped up yet.
    var typingSpeeds: [VideoSpeed] {
        guard let info, let typing = events?.typing, !typing.isEmpty else { return [] }
        return VideoSpeed.typing(typing, edit: edit, duration: info.duration)
    }

    /// Speeds up all the typing not sped up yet.
    func speedUpTyping() {
        let added = typingSpeeds
        guard !added.isEmpty, let info else { return }
        edit.speeds = VideoSpeed.normalized(edit.speeds + added, duration: info.duration)
        commitEdit()
    }

    /// Leaves the key card whose first key is at `start` out of the video, or puts it back.
    func toggleKey(at start: TimeInterval) {
        if let index = edit.hiddenKeys.firstIndex(where: { abs($0 - start) < 0.0005 }) { edit.hiddenKeys.remove(at: index) }
        else { edit.hiddenKeys.append(start) }
        commitEdit()
    }

    private func saveLookAsDefault() {
        // A device frame is a phone recording's own; other recordings have no phone to frame.
        var look = edit.look
        look?.device = nil
        settings.defaultVideoLook = look
        Toast.show(look?.isPlain != false ? L("New recordings open without a background") : L("New recordings open with this look"))
    }

    /// Saves the edit with the recording and updates the window. Each saved change is a step ⌘Z takes back.
    private func commitEdit(undoable: Bool = true, persists: Bool = true) {
        let previous = timeMap, hadClickSounds = savedEdit.clickSounds
        if let info {
            edit = edit.clamped(duration: info.duration)
            timeMap = VideoTimeMap(edit: edit, duration: info.duration)
        }
        if undoable, edit != savedEdit {
            let before = savedEdit
            history.registerUndo(withTarget: self) { $0.restore(before) }
        }
        savedEdit = edit
        if persists { persist() }
        renderer = makeRenderer()
        if timeMap != previous || edit.clickSounds != hadClickSounds { rebuildPlayerItem() } else { applySceneToPlayer() }
        if selectedZoom == nil { selectedZoomID = nil }
        if let id = selectedCutID, !edit.cuts.contains(where: { $0.id == id }) { selectedCutID = nil }
        if selectedSpeed == nil { selectedSpeedID = nil }
        if let id = selectedPointerHideID, !edit.pointerHides.contains(where: { $0.id == id }) { selectedPointerHideID = nil }
        if selectedMask == nil { selectedMaskID = nil }
        renderPoster()
        refreshTimeline()
        refreshLookPane()
        refreshSpeedPane()
        refreshMaskPane()
        refreshSoundPane()
        refreshCaptions()
        refreshExportPanel()
    }

    /// Puts back an edit from the undo history, and the one it replaces on the redo side.
    private func restore(_ earlier: VideoEdit) {
        let current = savedEdit
        history.registerUndo(withTarget: self) { $0.restore(current) }
        let voice = (edit.reducesNoise, edit.evensOutVoice)
        edit = earlier
        commitEdit(undoable: false)
        updateAudioMix()
        refreshZoomPane()
        if voice != (edit.reducesNoise, edit.evensOutVoice) { prepareVoice() }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { history }

    private func persist() {
        do {
            try RecordingServices.library.setVideoEdit(edit, for: entryID)
        } catch {
            if !reportedSaveError { reportedSaveError = true; CaptureUI.show(error) }
        }
    }

    // MARK: Captions

    /// What makes captions; checks hand in their own.
    static var captionMaker = VideoCaptionMaker.onDevice
    /// Asks before captions changed by hand are made again, and answers true to go ahead; checks answer themselves.
    static var confirmReplacingCaptions: (NSWindow?, @escaping (Bool) -> Void) -> Void = { window, answer in
        let alert = NSAlert()
        alert.messageText = L("Make the captions again?")
        alert.informativeText = L("The changes you made to their words are replaced by what's heard.")
        alert.addButton(withTitle: L("Make Again"))
        alert.addButton(withTitle: L("Cancel"))
        guard let window else { answer(alert.runModal() == .alertFirstButtonReturn); return }
        alert.beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn) }
    }
    /// Opens System Settings; tests look instead.
    static var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static let speechSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")!

    /// History keeps captions beside its recordings; a library that can't has no captions to show.
    private var captionLibrary: RecordingCaptionLibrary? { RecordingServices.library as? RecordingCaptionLibrary }

    /// The captions over the preview, which follow the cuts and speed-ups, and in the Sound tab.
    private func refreshCaptions() {
        let options = edit.captions ?? VideoCaptionOptions()
        if overlayMadeFor?.version != captionsVersion || overlayMadeFor?.timeMap != timeMap {
            overlayMadeFor = (captionsVersion, timeMap)
            captionOverlay.captions = captions.flatMap { $0.lines.isEmpty ? nil : CaptionRenderer(captions: $0, timeMap: timeMap) }
        }
        captionOverlay.style = options.style
        captionOverlay.isHidden = captionOverlay.captions == nil || !options.shows
        captionOverlay.time = currentTime
        refreshCaptionsPane()
    }

    /// Puts the captions section in the Sound tab while it shows, making it the first time, and takes it out otherwise.
    private func placeCaptionsPane() {
        guard tab == .sound, captionLibrary != nil else { captionsPane?.removeFromSuperview(); return }
        let pane = captionsPane ?? makeCaptionsPane()
        captionsPane = pane
        if pane.superview == nil { soundPane.addSection(pane) }
    }

    private func makeCaptionsPane() -> VideoCaptionsPane {
        let pane = VideoCaptionsPane()
        pane.onMake = { [weak self] in self?.makeCaptions() }
        pane.onCancel = { [weak self] in self?.cancelCaptions() }
        pane.onLanguage = { [weak self] language in self?.setCaptionLanguage(language) }
        pane.onOpenSettings = { Self.openSettings(Self.speechSettingsURL) }
        pane.onShow = { [weak self] on in self?.setCaptionsShown(on) }
        pane.onStyle = { [weak self] style, continuous in self?.setCaptionStyle(style, continuous: continuous) }
        pane.onSelectLine = { [weak self] index in self?.goToCaption(index) }
        pane.onText = { [weak self] index, text in self?.setCaptionText(text, ofLine: index) }
        pane.onRemoveLine = { [weak self] index in self?.removeCaption(at: index) }
        pane.onRemoveAll = { [weak self] in self?.removeAllCaptions() }
        RecUI.identify(pane, "video.captions")
        return pane
    }

    private func refreshCaptionsPane() {
        guard tab == .sound, let captionsPane else { return }
        let lines = captions?.lines ?? []
        captionsPane.refresh(state: captionState)
        captionsPane.refresh(captions: captions, options: edit.captions ?? VideoCaptionOptions(),
                             cut: lines.map { RecordingCaptions.lines([$0], for: timeMap).isEmpty })
        captionsPane.showCurrentLine(captions?.lineIndex(at: currentTime))
    }

    /// The caption at the playhead, over the preview and in the list.
    private func followCaptions() {
        guard captions != nil else { return }
        captionOverlay.time = currentTime
        if tab == .sound { captionsPane?.showCurrentLine(captions?.lineIndex(at: currentTime)) }
    }

    /// Asks once, when the Sound tab first shows, which languages captions can be made in and whether they can be
    /// made in the one chosen: the captions' own, else the user's.
    private func checkCaptions() {
        guard !checkedCaptions, captionLibrary != nil, let info, captionTask == nil else { return }
        checkedCaptions = true
        guard info.hasMicrophone else {
            captionState = .noMicrophone
            refreshCaptionsPane()
            return
        }
        let maker = Self.captionMaker
        captionCheck += 1
        let check = captionCheck
        loadTasks.append(Task { @MainActor [weak self] in
            let languages = await maker.languages()
                .sorted { VideoCaptionsPane.name($0).localizedStandardCompare(VideoCaptionsPane.name($1)) == .orderedAscending }
            guard let self, !Task.isCancelled, check == self.captionCheck else { return }
            let preferred = Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
            self.captionLanguage = self.captions.flatMap { CaptionTranscriber.closest(to: Locale(identifier: $0.language), in: languages) }
                ?? CaptionTranscriber.closest(to: preferred, in: languages) ?? languages.first
            self.captionsPane?.setLanguages(languages, chosen: self.captionLanguage)
            guard let language = self.captionLanguage else {
                self.captionState = .ready(.unavailable)
                self.refreshCaptionsPane()
                return
            }
            self.checkAvailability(of: language)
        })
    }

    private func checkAvailability(of language: Locale) {
        let maker = Self.captionMaker
        captionCheck += 1
        let check = captionCheck
        captionState = .checking
        refreshCaptionsPane()
        loadTasks.append(Task { @MainActor [weak self] in
            let availability = await maker.availability(language)
            guard let self, !Task.isCancelled, check == self.captionCheck, self.captionTask == nil else { return }
            self.captionState = .ready(availability)
            self.refreshCaptionsPane()
        })
    }

    private func setCaptionLanguage(_ language: Locale) {
        guard captionTask == nil else { return }
        captionLanguage = language
        checkAvailability(of: language)
    }

    /// Hears the recording's microphone on this Mac and keeps what's said as its captions, after asking when the ones
    /// it has were changed by hand.
    private func makeCaptions() {
        guard captionTask == nil, captionLibrary != nil, info != nil else { return }
        guard captions?.edited == true else { startMakingCaptions(); return }
        Self.confirmReplacingCaptions(window) { [weak self] goesAhead in if goesAhead { self?.startMakingCaptions() } }
    }

    private func startMakingCaptions() {
        guard captionTask == nil, let info, !isClosed else { return }
        let language = captionLanguage ?? Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
        let downloads = captionState == .ready(.needsModel)
        // Answers to earlier questions no longer count.
        captionCheck += 1
        captionState = .making(0, downloading: downloads)
        refreshCaptionsPane()
        let maker = Self.captionMaker, url = videoURL, duration = info.duration
        let report: @MainActor @Sendable (Double) -> Void = { [weak self] done in self?.captionProgress(done) }
        captionTask = Task { @MainActor [weak self] in
            do {
                // Reported on any thread; an older report coming late is left out.
                let made = try await maker.transcribe(url, language, duration) { done in Task { @MainActor in report(done) } }
                guard let self, !Task.isCancelled else { return }
                self.captionTask = nil
                self.captionsMade(made)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.captionTask = nil
                self.captionState = .failed(error.localizedDescription)
                self.refreshCaptionsPane()
            }
        }
    }

    private func captionProgress(_ done: Double) {
        guard captionTask != nil, case .making(let shown, let downloading) = captionState, done > shown else { return }
        captionState = .making(done, downloading: downloading && done <= 0.05)
        if tab == .sound { captionsPane?.refresh(state: captionState) }
    }

    /// Stops making captions; the ones there were stay.
    private func cancelCaptions() {
        guard let task = captionTask else { return }
        task.cancel()
        captionTask = nil
        if let captionLanguage { checkAvailability(of: captionLanguage) } else { captionState = .checking; refreshCaptionsPane() }
    }

    private func captionsMade(_ made: RecordingCaptions) {
        guard !made.lines.isEmpty else {
            captionState = .failed(L("No speech was heard in this recording."))
            refreshCaptionsPane()
            return
        }
        captionState = .ready(.ready)
        setCaptions(made)
        // Made to be seen.
        if edit.captions?.shows != true {
            var options = edit.captions ?? VideoCaptionOptions()
            options.shows = true
            edit.captions = options
            commitEdit()
        }
        if tab == .sound { captionsPane?.revealLines() }
    }

    /// Keeps `new` beside the recording (none for nil) and shows it; ⌘Z puts back what it replaced.
    private func setCaptions(_ new: RecordingCaptions?) {
        guard let library = captionLibrary, new != captions else { return }
        let old = captions
        do {
            try library.setCaptions(new, for: entryID)
        } catch {
            CaptureUI.show(error)
            return
        }
        captions = new
        captionsVersion += 1
        history.registerUndo(withTarget: self) { $0.setCaptions(old) }
        refreshCaptions()
        refreshTimeline()
        refreshExportPanel()
    }

    /// A caption dragged on the timeline: the preview follows while it moves, and it's saved, as one step to undo,
    /// when it's let go.
    private func setCaptionTimes(_ index: Int, start: TimeInterval, end: TimeInterval, finished: Bool) {
        guard var changed = captions else { return }
        changed.setTimes(start: start, end: end, ofLine: index)
        if finished {
            if changed == captions { refreshCaptions() } else { setCaptions(changed) }
            return
        }
        captionOverlay.captions = CaptionRenderer(captions: changed, timeMap: timeMap)
        // Drawn from the saved captions again at the next refresh.
        overlayMadeFor = nil
    }

    /// Changes a caption's words in the Sound tab's list, double-clicked on the timeline.
    private func editCaption(_ index: Int) {
        goToCaption(index)
        show(.sound)
        captionsPane?.revealLines()
        captionsPane?.editLine(index)
    }

    /// Goes to a line, just after it has faded in, so its words show.
    private func goToCaption(_ index: Int) {
        guard let lines = captions?.lines, lines.indices.contains(index) else { return }
        let line = lines[index]
        jump(to: line.start + min(CaptionRenderer.fade, (line.end - line.start) / 4))
    }

    private func setCaptionText(_ text: String, ofLine index: Int) {
        guard var changed = captions else { return }
        changed.setText(text, ofLine: index)
        setCaptions(changed)
    }

    private func removeCaption(at index: Int) {
        guard var changed = captions else { return }
        changed.removeLine(at: index)
        setCaptions(changed)
    }

    private func removeAllCaptions() {
        setCaptions(nil)
        guard edit.captions != nil else { return }
        edit.captions = nil
        commitEdit()
    }

    private func setCaptionsShown(_ on: Bool) {
        var options = edit.captions ?? VideoCaptionOptions()
        options.shows = on
        edit.captions = options
        commitEdit()
    }

    /// While a slider is dragged only the preview's captions change; the edit is saved when it's let go.
    private func setCaptionStyle(_ style: CaptionStyle, continuous: Bool) {
        var options = edit.captions ?? VideoCaptionOptions()
        options.style = style
        edit.captions = options
        if continuous { captionOverlay.style = style } else { commitEdit() }
    }

    /// The captions as a subtitle file, timed for the edited video; nil without any.
    func captionsFile(_ format: CaptionFormat) -> String? {
        guard let captions, !captions.lines.isEmpty else { return nil }
        return captions.file(format, timeMap: timeMap)
    }

    /// Writes `captions`, timed for the video `timeMap` makes, as SRT and WebVTT files named like `video`, beside it.
    @discardableResult
    static func writeCaptionFiles(_ captions: RecordingCaptions, timeMap: VideoTimeMap, beside video: URL) -> [URL] {
        var written: [URL] = []
        for format in CaptionFormat.allCases {
            let url = video.deletingPathExtension().appendingPathExtension(format.fileExtension)
            do {
                try captions.file(format, timeMap: timeMap).write(to: url, atomically: true, encoding: .utf8)
                written.append(url)
            } catch {
                CaptureUI.show(error)
                break
            }
        }
        return written
    }

    /// Export Captions…: the captions, timed for the edited video, as an SRT or WebVTT file.
    private func chooseCaptionsDestination() {
        guard let window, captionsFile(.srt) != nil else { return }
        let panel = NSSavePanel()
        let folder = AppSettings.shared.recordingFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        panel.directoryURL = folder
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let formats = CaptionFormat.allCases, name = exportName
        let choose: (CaptionFormat) -> Void = { [weak panel] format in
            panel?.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
            panel?.nameFieldStringValue = name + "." + format.fileExtension
        }
        let popup = NSPopUpButton()
        popup.addItems(withTitles: formats.map { $0 == .srt ? "SubRip (.srt)" : "WebVTT (.vtt)" })
        popup.setAccessibilityLabel(L("Format"))
        ClosureTarget.shared.register(popup) { [weak popup] in choose(formats[max(0, popup?.indexOfSelectedItem ?? 0)]) }
        let accessory = NSStackView.horizontal([makeLabel(L("Format:"), size: 13), popup], spacing: 8)
        accessory.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = accessory
        choose(.srt)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let format: CaptionFormat = url.pathExtension.lowercased() == CaptionFormat.webVTT.fileExtension ? .webVTT : .srt
            do {
                try (self.captionsFile(format) ?? "").write(to: url, atomically: true, encoding: .utf8)
                Toast.show(L("Captions exported"), detail: url.lastPathComponent)
            } catch {
                CaptureUI.show(error)
            }
        }
    }

    #if DEBUG
    var captionsPaneForTesting: VideoCaptionsPane? { captionsPane }
    var captionOverlayForTesting: VideoCaptionOverlay { captionOverlay }
    var captionStateForTesting: VideoCaptionsPane.State { captionState }
    var isMakingCaptionsForTesting: Bool { captionTask != nil }
    var captionLanguageForTesting: String? { captionLanguage?.identifier }
    /// The Export tab's Burn Into Video and SRT and WebVTT boxes, and whether they show.
    var captionExportForTesting: (burns: NSButton, files: NSButton, shown: Bool) {
        (burnCaptionsBox, captionFilesBox, captionRows.allSatisfy { !$0.isHidden })
    }
    #endif

    // MARK: Export settings

    private func setFormat(_ format: RecordingFormat) {
        exportSettings.format = format
        if format == .gif {
            exportSettings.framesPerSecond = min(exportSettings.framesPerSecond, VideoExportSettings.gifMaxFramesPerSecond)
        }
        followEditFrameRate()
        refreshExportPanel()
    }

    private func setFrameRate(_ fps: Int) {
        frameRateFollowsEdit = false
        exportSettings.framesPerSecond = exportSettings.format == .gif ? min(fps, VideoExportSettings.gifMaxFramesPerSecond) : fps
        refreshExportPanel()
    }

    private func resolutionChanged() {
        if let raw = resolutionPopup.selectedItem?.representedObject as? String, let resolution = VideoResolution(rawValue: raw) {
            exportSettings.resolution = resolution
        }
        refreshExportPanel()
    }

    /// Exports an HDR recording in HDR, which is HEVC.
    private func setKeepsHDR(_ on: Bool) {
        exportSettings.keepsHDR = on
        if on { exportSettings.codec = .hevc }
        refreshExportPanel()
    }

    private func choosePreset(_ preset: VideoExportPreset) {
        guard let info else { return }
        exportSettings = preset.settings(for: info, current: exportSettings, frameRate: suggestedFrameRate)
        frameRateFollowsEdit = exportSettings.format == .video
        refreshExportPanel()
    }

    #if DEBUG
    func setExportSettingsForTesting(_ settings: VideoExportSettings) { exportSettings = settings; frameRateFollowsEdit = false; refreshExportPanel() }
    #endif

    // MARK: Keys

    /// Space plays, I and O set the start and end, ← → step a frame (⇧ a second), ↑ ↓ go to the previous and next
    /// edge of the trim, a zoom, a speed-up, a mask or a cut, Home and End to the start and end, Z adds a zoom, S a
    /// speed-up, M a mask, X a cut, ⌫ deletes the chosen zoom, speed-up, mask or cut and Esc lets it go; = and − zoom
    /// the timeline.
    func handleKey(_ event: NSEvent) -> Bool {
        guard info != nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 49: togglePlayback(); return true
        case 123: step(by: shift ? -1 : -timeline.frameStep); return true
        case 124: step(by: shift ? 1 : timeline.frameStep); return true
        case 126: jumpToEdge(forward: false); return true
        case 125: jumpToEdge(forward: true); return true
        case 115: jump(to: edit.start); return true
        case 119: jump(to: edit.end ?? info?.duration ?? 0); return true
        case 51, 117:
            guard hasSelection else { return false }
            deleteSelection(); return true
        case 53:
            guard hasSelection else { return false }
            selectZoom(nil); selectSpeed(nil); selectCut(nil); selectPointerHide(nil); selectMask(nil); return true
        default: break
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "i": setStartAtPlayhead(); return true
        case "o": setEndAtPlayhead(); return true
        case "z": addZoomAtPlayhead(); return true
        case "s": addSpeedAtPlayhead(); return true
        case "m": addMaskAtPlayhead(); return true
        case "x": addCutAtPlayhead(); return true
        case "=", "+": zoomTimeline(by: 2); return true
        case "-": zoomTimeline(by: 0.5); return true
        case "'": return jumpToMarker(forward: true)
        case ";": return jumpToMarker(forward: false)
        default: return false
        }
    }

    /// To the next or the previous moment flagged while recording; false when there's none that way.
    private func jumpToMarker(forward: Bool) -> Bool {
        let markers = timeline.markers
        guard let target = forward ? markers.first(where: { $0 > currentTime + 0.001 }) : markers.last(where: { $0 < currentTime - 0.001 }) else { return false }
        jump(to: target)
        return true
    }

    /// Whether a zoom, speed-up, cut, mask or hidden part is chosen.
    private var hasSelection: Bool {
        selectedZoomID != nil || selectedSpeedID != nil || selectedCutID != nil || selectedPointerHideID != nil || selectedMaskID != nil
    }

    /// The edges of the trim, the zooms, the speed-ups, the masks and the cuts, in order.
    private var edges: [TimeInterval] {
        var times = [edit.start, edit.end ?? info?.duration ?? 0]
        for zoom in edit.zooms ?? [] { times += [zoom.start, zoom.end] }
        for speed in edit.speeds { times += [speed.start, speed.end] }
        for hide in edit.pointerHides { times += [hide.start, hide.end] }
        for mask in edit.masks { times += [mask.start, mask.end] }
        for cut in edit.cuts { times += [cut.start, cut.end] }
        return Array(Set(times)).sorted()
    }

    private func jumpToEdge(forward: Bool) {
        let target = forward ? edges.first { $0 > currentTime + 0.001 } : edges.last { $0 < currentTime - 0.001 }
        if let target { jump(to: target) }
    }

    private func jump(to time: TimeInterval) {
        if isPlaying { player.pause() }
        seek(to: time)
        timeline.reveal(currentTime)
    }

    // MARK: Title

    func controlTextDidEndEditing(_ obj: Notification) {
        let name = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { titleField.stringValue = title; return }
        guard name != title else { return }
        do {
            try (RecordingServices.library as? CaptureStore)?.rename(entryID, to: name)
            title = name
            window?.title = name
        } catch {
            titleField.stringValue = title
            CaptureUI.show(error)
        }
        window?.makeFirstResponder(timeline)
    }

    // MARK: Export

    private var exportName: String { FileNaming.name(template: "{title}", title: title) }

    private func chooseExportDestination() {
        guard let window, exportTask == nil else { return }
        let panel = NSSavePanel()
        let folder = AppSettings.shared.recordingFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        panel.directoryURL = folder
        panel.nameFieldStringValue = exportName + "." + exportSettings.fileExtension
        panel.allowedContentTypes = [exportSettings.format == .gif ? .gif : .mpeg4Movie]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            // The save panel's sheet goes first, then the export's takes its place.
            DispatchQueue.main.async { self.export(to: url, reveals: true, captionFiles: true) { _ in } }
        }
    }

    /// Opens Finder at an exported file; tests look instead.
    static var revealInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    /// Exports the kept part with the panel's settings to `url` under a sheet titled `title`, then calls `done` on
    /// success. `reveals`: the sheet shows at once and stays to show the file made, with Show in Finder and Copy;
    /// otherwise it shows only if the export takes a moment, and goes when it ends.
    /// Exports into `url` under a sheet, then calls `done`; `failed` hears of a failure or cancel instead (the editor
    /// shows the error itself), or of an export already running. With `captionFiles`, a video gets SRT and WebVTT
    /// files beside it when the edit asks for them (`VideoCaptionOptions.writesFiles`).
    func export(to url: URL, title: String = L("Exporting…"), reveals: Bool = false, captionFiles: Bool = false, done: @escaping (URL) -> Void,
                failed: ((Error) -> Void)? = nil) {
        guard exportTask == nil else { failed?(VideoExportError.cancelled); return }
        closeExportSheet()
        let sheet = VideoExportSheet(title: title, fileName: url.lastPathComponent)
        sheet.onCancel = { [weak self] in
            // Once the export has ended there's nothing left to stop, only the sheet to close.
            if let task = self?.exportTask { task.cancel() } else { self?.closeExportSheet() }
        }
        exportSheet = sheet
        let settings = exportSettings, edit = edit, timeMap = timeMap
        let sidecars = captionFiles && settings.format == .video && edit.captions?.writesFiles == true ? captions.flatMap { $0.lines.isEmpty ? nil : $0 } : nil
        exportTask = VideoExport.export(from: videoURL, edit: edit, events: events, settings: settings, to: url, progress: { [weak sheet] value in
            sheet?.setProgress(value)
        }, completion: { [weak self] result in
            if case .success(let url) = result, let sidecars { Self.writeCaptionFiles(sidecars, timeMap: timeMap, beside: url) }
            guard let self else {
                switch result {
                case .success(let url): done(url)
                case .failure(let error): failed?(error)
                }
                return
            }
            self.exportTask = nil
            self.refreshExportPanel()
            switch result {
            case .success(let url):
                if reveals, !self.isClosed, self.exportSheet === sheet { self.showExported(url, settings: settings, edit: edit, in: sheet) } else { self.closeExportSheet() }
                done(url)
            case .failure(VideoExportError.cancelled):
                self.closeExportSheet()
                failed?(VideoExportError.cancelled)
            case .failure(let error):
                self.closeExportSheet()
                CaptureUI.show(error)
                failed?(error)
            }
            if self.isClosed, Self.editors[self.entryID] === self { Self.editors[self.entryID] = nil }
        })
        if reveals {
            present(sheet)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak sheet] in sheet.map { self?.present($0) } }
        }
        refreshExportPanel()
    }

    /// Shows the export's sheet unless the export is already over; after any other sheet (the save panel) has gone,
    /// so it is never left queued behind one.
    private func present(_ sheet: VideoExportSheet) {
        guard exportSheet === sheet, !isClosed, let window, sheet.sheetParent == nil else { return }
        guard window.attachedSheet == nil, window.sheets.isEmpty else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak sheet] in sheet.map { self?.present($0) } }
            return
        }
        window.beginSheet(sheet)
    }

    /// The finished sheet: the file's size, length, picture size and codec, to show in Finder or copy.
    private func showExported(_ url: URL, settings: VideoExportSettings, edit: VideoEdit, in sheet: VideoExportSheet) {
        guard let info else { closeExportSheet(); return }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let size = VideoExport.outputSize(source: edit.shownSize(of: info.pixelSize), look: edit.look, resolution: settings.resolution, format: settings.format,
                                          codec: settings.codec)
        let gif = settings.format == .gif
        let seconds = gif ? min(edit.keptDuration(of: info.duration), RecordingOptions.gifMaxDuration) : edit.keptDuration(of: info.duration)
        sheet.showFinished(title: L("Exported"), detail: [Format.bytes(bytes), VideoEditorFormat.clock(seconds, digits: 1), Format.pixels(size),
                                                          gif ? "GIF" : (settings.codec == .hevc ? "HEVC" : "H.264")].joined(separator: " · "))
        sheet.onReveal = { Self.revealInFinder(url) }
        sheet.onCopy = { Self.putOnPasteboard(url, temporary: false) }
        sheet.onDone = { [weak self] in self?.closeExportSheet() }
    }

    private func closeExportSheet() {
        guard let sheet = exportSheet else { return }
        exportSheet = nil
        if let parent = sheet.sheetParent { parent.endSheet(sheet) } else if window?.sheets.contains(sheet) == true { window?.endSheet(sheet) }
    }

    /// Puts a video file on the pasteboard; a temporary one that can't go there is deleted.
    private static func putOnPasteboard(_ url: URL, temporary: Bool, clipboard: ClipboardRequest = ClipboardRequest()) {
        do {
            try clipboard.perform {
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.writeObjects([url as NSURL]) else { throw CaptureError.imageUnavailable }
            }
            Toast.show(L("Copied"), detail: url.lastPathComponent)
        } catch {
            if temporary { try? FileManager.default.removeItem(at: url) }
            CaptureUI.show(error)
        }
    }

    /// Shares what the export settings make. Sharing asks first, then has the export run into a temporary file, which
    /// it then owns.
    func share(from button: NSView) {
        guard exportTask == nil, info != nil else { return }
        let item = ShareItem.exported(title: title, captureID: entryID) { [weak self] finish in
            guard let self else { return finish(.failure(VideoExportError.cancelled)) }
            self.export(to: VideoExport.temporaryURL(name: self.exportName, extension: self.exportSettings.fileExtension), title: L("Preparing to Share…"),
                        done: { finish(.success($0)) }, failed: { finish(.failure($0)) })
        }
        Self.presentShare([item], button)
    }

    /// Shows the system share popover; tests replace it.
    static var presentShare: ([ShareItem], NSView) -> Void = { items, button in ShareHost.showPicker(items, from: button) }

    func copyToClipboard() {
        guard exportTask == nil, info != nil else { return }
        let clipboard = ClipboardRequest()
        // Nothing to change: the recording itself goes on the pasteboard.
        if edit.isIdentity, exportSettings.format == .video, exportSettings.resolution == .original,
           Int(recordedFrameRate.rounded()) == exportSettings.framesPerSecond, exportSettings.quality == .standard,
           info?.isHDR != true || exportSettings.keepsHDR {
            Self.putOnPasteboard(videoURL, temporary: false, clipboard: clipboard)
            return
        }
        export(to: VideoExport.temporaryURL(name: exportName, extension: exportSettings.fileExtension), title: L("Preparing to Copy…")) { url in
            Self.putOnPasteboard(url, temporary: true, clipboard: clipboard)
        }
    }

    /// Copies the frame at the playhead as the export draws it, at the export's size: the look, zooms, camera and
    /// burned-in captions (⌘C, or the preview's menu). A newer copy replaces one still being drawn.
    func copyFrame() {
        guard info != nil else { return }
        let clipboard = ClipboardRequest()
        let settings = exportSettings, edit = edit, events = events, source = videoURL, moment = currentTime
        let compression = self.settings.imageCompression
        frameCopy?.cancel()
        frameCopy = Task { [weak self] in
            do {
                let image = try await VideoExport.frame(source: source, edit: edit, events: events, at: moment, resolution: settings.resolution,
                                                        codec: settings.codec, framesPerSecond: settings.framesPerSecond)
                let png = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CaptureError.imageUnavailable }
                    return png
                }.value
                try Task.checkCancellation()
                try clipboard.perform {
                    let board = NSPasteboard.general
                    board.clearContents()
                    guard board.setData(png, forType: .png) else { throw CaptureError.imageUnavailable }
                    ImageCompressor.compressClipboard(png, with: compression)
                }
                Toast.showCopied(Format.pixels(NSSize(width: image.width, height: image.height)))
            } catch is CancellationError {
            } catch { CaptureUI.show(error) }
            self?.frameCopied?()
        }
    }

    /// Edit ▸ Copy (⌘C): the frame at the playhead, when no text field has the focus.
    @objc func copy(_ sender: Any?) { copyFrame() }

    func saveAsNewRecording() {
        guard let info, exportTask == nil else { return }
        let settings = exportSettings
        let edit = edit
        let name = title
        let size = VideoExport.outputSize(source: edit.shownSize(of: info.pixelSize), look: edit.look, resolution: settings.resolution, format: settings.format,
                                          codec: settings.codec)
        export(to: VideoExport.temporaryURL(name: exportName, extension: settings.fileExtension), title: L("Saving as a New Recording…")) { url in
            let duration = settings.format == .gif ? min(edit.keptDuration(of: info.duration), RecordingOptions.gifMaxDuration) : edit.keptDuration(of: info.duration)
            let result = RecordingResult(fileURL: url, duration: duration, pixelSize: size,
                                         hasMicrophone: settings.format == .video && info.hasMicrophone && !edit.mutesMicrophone,
                                         hasSystemAudio: settings.format == .video && info.hasSystemAudio && !edit.mutesSystemAudio,
                                         stopReason: .user)
            do {
                _ = try RecordingServices.library.addRecording(result, title: name, sourceApp: nil)
                Toast.show(L("Saved as a new recording"), symbol: "film")
            } catch {
                try? FileManager.default.removeItem(at: url)
                CaptureUI.show(error)
            }
        }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        isClosed = true
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        posterGenerator?.cancelAllCGImageGeneration()
        frameCopy?.cancel()
        loadTasks.forEach { $0.cancel() }
        detailTask?.cancel()
        voiceTask?.cancel()
        captionTask?.cancel()
        captionTask = nil
        lookPane.releaseColorPanel()
        closeExportSheet()
        history.removeAllActions()
        player.replaceCurrentItem(with: nil)
        // A running export finishes (and reports) before the editor goes away.
        if exportTask == nil, Self.editors[entryID] === self { Self.editors[entryID] = nil }
    }
}

/// The recording's name in the header: a long one loses its middle, so its start and end both show, and scrolls
/// while it is edited.
private final class VideoTitleCell: NSTextFieldCell {
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        scrollsWhileEditing(true)
        super.edit(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        scrollsWhileEditing(true)
        super.select(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }

    override func endEditing(_ textObj: NSText) {
        super.endEditing(textObj)
        scrollsWhileEditing(false)
    }

    private func scrollsWhileEditing(_ editing: Bool) {
        isScrollable = editing
        lineBreakMode = editing ? .byClipping : .byTruncatingMiddle
    }
}

// MARK: - Export presets

/// Ready-made export settings, offered above the detailed ones.
struct VideoExportPreset {
    let name: String
    let detail: String
    private let make: (VideoFileInfo, VideoExportSettings, Int) -> VideoExportSettings

    /// The settings for a recording (a resolution it doesn't reach falls back to the original). Videos are made at
    /// `frameRate`, the edit's suggested one.
    func settings(for info: VideoFileInfo, current: VideoExportSettings, frameRate: Int) -> VideoExportSettings {
        make(info, current, frameRate)
    }

    /// Named in the current language.
    static var all: [VideoExportPreset] { [
        VideoExportPreset(name: L("Best"), detail: L("Original size, high quality")) { _, _, frameRate in
            var settings = VideoExportSettings()
            settings.quality = .high
            settings.framesPerSecond = frameRate
            return settings
        },
        // High meets YouTube's upload bit rates (`VideoExport.bitRate`).
        VideoExportPreset(name: "1080p", detail: L("1080p, high quality, for uploading")) { info, _, frameRate in
            var settings = VideoExportSettings()
            settings.resolution = VideoExport.resolutions(for: info.pixelSize).contains(.hd1080) ? .hd1080 : .original
            settings.quality = .high
            settings.framesPerSecond = frameRate
            return settings
        },
        VideoExportPreset(name: L("Small"), detail: L("720p HEVC, for messages and email")) { info, _, frameRate in
            var settings = VideoExportSettings()
            settings.resolution = VideoExport.resolutions(for: info.pixelSize).contains(.hd720) ? .hd720 : .original
            settings.quality = .small
            settings.codec = .hevc
            settings.framesPerSecond = frameRate
            return settings
        },
        VideoExportPreset(name: "GIF", detail: L("An animated GIF at 15 fps")) { _, current, _ in
            var settings = VideoExportSettings()
            settings.format = .gif
            settings.framesPerSecond = 15
            settings.quality = current.quality
            settings.codec = current.codec
            return settings
        }
    ] }
}

extension AppSettings {
    /// The look recordings get when the editor first opens them; nil for none.
    var defaultVideoLook: VideoLook? {
        get { defaults.data(forKey: "ENShot.DefaultVideoLook").flatMap { try? JSONDecoder().decode(VideoLook.self, from: $0) } }
        set {
            if let newValue, !newValue.isPlain { defaults.set(try? JSONEncoder().encode(newValue), forKey: "ENShot.DefaultVideoLook") }
            else { defaults.removeObject(forKey: "ENShot.DefaultVideoLook") }
        }
    }
}

// MARK: - Stage

/// The player's picture and nothing else: an `AVPlayerLayer` backs the view (the editor has its own controls).
private final class VideoPlayerSurface: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = VideoEditorStyle.stage.cgColor
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer { playerLayer }
}

/// The dark stage behind the preview. The player and the paused frame fill the canvas fitted into it.
private final class VideoEditorStage: NSView {
    /// The shape of the frames shown.
    var canvasSize = CGSize(width: 16, height: 9) { didSet { if canvasSize != oldValue { needsLayout = true; needsDisplay = true } } }
    /// A click on the picture: plays or pauses.
    var onClick: (() -> Void)?
    /// Where the camera's bubble is, in the canvas's pixels (origin bottom left); nil when it can't be dragged.
    var bubbleRect: (() -> CGRect?)?
    /// The bubble dragged by this much of the canvas (fractions, origin top left) since the drag began, and whether
    /// the drag is over.
    var onDragBubble: ((CGVector, Bool) -> Void)?
    /// The picture's menu, on a right click or a control click.
    var menuItems: (() -> NSMenu?)?
    private var dragStart: NSPoint?
    private var shown: [NSView] = []

    /// The picture's views only show frames: clicks on them are the stage's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let local = superview.map({ convert(point, from: $0) }), canvasRect.contains(local) else { return super.hitTest(point) }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canvasRect.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        return menuItems?()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let rect = bubbleRect?(), canvasSize.width > 0, canvasSize.height > 0 else { return }
        let canvas = canvasRect
        let shown = NSRect(x: canvas.minX + rect.minX / canvasSize.width * canvas.width, y: canvas.minY + rect.minY / canvasSize.height * canvas.height,
                           width: rect.width / canvasSize.width * canvas.width, height: rect.height / canvasSize.height * canvas.height)
        guard shown.contains(point) else { return }
        dragStart = point
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        onDragBubble?(moved(from: start, event), false)
    }

    override func mouseUp(with event: NSEvent) {
        if let start = dragStart {
            dragStart = nil
            NSCursor.pop()
            onDragBubble?(moved(from: start, event), true)
            return
        }
        guard event.clickCount == 1, canvasRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    private func moved(from start: NSPoint, _ event: NSEvent) -> CGVector {
        let point = convert(event.locationInWindow, from: nil), canvas = canvasRect
        return CGVector(dx: (point.x - start.x) / max(1, canvas.width), dy: -(point.y - start.y) / max(1, canvas.height))
    }

    func show(_ views: [NSView]) {
        shown = views
        for view in views {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = true
        }
    }

    /// The canvas fitted into the stage, on whole points.
    var canvasRect: NSRect {
        let room = bounds.insetBy(dx: 28, dy: 24)
        let scale = min(room.width / max(1, canvasSize.width), room.height / max(1, canvasSize.height))
        let size = NSSize(width: (canvasSize.width * scale).rounded(), height: (canvasSize.height * scale).rounded())
        return NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height).integral
    }

    override func layout() {
        super.layout()
        let rect = canvasRect
        for view in shown { view.frame = rect }
    }

    override func draw(_ dirtyRect: NSRect) {
        VideoEditorStyle.stage.setFill()
        bounds.fill()
        NSColor(white: 1, alpha: 0.06).setStroke()
        let outline = NSBezierPath(rect: canvasRect.insetBy(dx: -0.5, dy: -0.5))
        outline.lineWidth = 1
        outline.stroke()
    }
}
