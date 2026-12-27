import Cocoa

// MCPChecks run the MCP helper and the command line in a child copy of this binary, which must never set up AppKit.
// NeatShotKit reaches telemetry, sharing, the main window and Soniox through these, also in the MCP helper and the CLI.
HostHooks.install()
if let status = ProcessMode.runIfRequested(CommandLine.arguments) { exit(status) }

// One line at a time, so a crash (not a failed check) still leaves the PASS lines before it in the log.
setvbuf(stdout, nil, _IOLBF, 0)

let app = NSApplication.shared
// Layout conflicts logged by any check are looked for at the end.
let checksStart = Date()
layoutConflictsStart = checksStart
app.setActivationPolicy(.accessory)
// Shortcuts that exist only for a while (a recording's pause key, the quick overlay's hover keys) are never registered
// with the system here: the mini is shared, and a check's ⌘C or Space would take someone's typing. Checks press them.
RecordingHotKeys.registersWithSystem = false
// Editors opened by any check never listen for spoken labels or touch Keychain or the network.
SpokenLabelController.services = quietSpokenLabelServices

// ENSHOT_TEST_ONLY=Overlay,VideoEditor runs only those suites (named without "run…Checks"), for a quick loop.
let onlySuites = ProcessInfo.processInfo.environment["ENSHOT_TEST_ONLY"].flatMap { value -> Set<String>? in
    let names = Set(value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    return names.isEmpty ? nil : names
}
func suite(_ name: String, _ run: () throws -> Void) rethrows {
    guard onlySuites?.contains(name) ?? true else { return }
    // AppKit image and window temporaries otherwise live through the entire command-line test run.
    try autoreleasepool(invoking: run)
    fflush(stdout)
}

try suite("Overlay", runOverlayChecks)
try suite("Core", runCoreChecks)
suite("Observability", runObservabilityChecks)
suite("RuntimeReport", runRuntimeReportChecks)
suite("AppWindows", runAppWindowChecks)
try suite("EditorInsertion", runEditorInsertionChecks)
try suite("VideoFraming", runVideoFramingChecks)
try suite("AppearancePreset", runAppearancePresetChecks)
try suite("ImageServices", runImageServicesChecks)
try suite("Editor", runEditorChecks)
try suite("Tool", runToolChecks)
try suite("CaptureFlow", runCaptureFlowChecks)
try suite("TutorialPerformance", runTutorialPerformanceChecks)
try suite("InterfacePerformance", runInterfacePerformanceChecks)
try suite("VideoPerformance", runVideoPerformanceChecks)
try suite("CaptureFlowPerformance", runCaptureFlowPerformanceChecks)
try suite("HistoryColdPerformance", runHistoryColdPerformanceChecks)
try suite("HistoryInteractionPerformance", runHistoryInteractionPerformanceChecks)
try suite("HistoryThumbnailPerformance", runHistoryThumbnailPerformanceChecks)
try suite("HistoryThumbnailLifecycle", runHistoryThumbnailLifecycleChecks)
try suite("HistoryThumbnailCache", runHistoryThumbnailCacheChecks)
try suite("ActionLatency", runActionLatencyChecks)
try suite("Recording", runRecordingChecks)
try suite("App", runAppChecks)
try suite("Onboarding", runOnboardingChecks)
try suite("Localization", runLocalizationChecks)
try suite("Pipeline", runPipelineChecks)
try suite("Recognition", runRecognitionChecks)
try suite("CaptureSource", runCaptureSourceChecks)
try suite("MainVisual", runMainVisualChecks)
try suite("ToolVisual", runToolVisualChecks)
try suite("Annotation", runAnnotationChecks)
try suite("Beautify", runBeautifyChecks)
try suite("Geometry", runGeometryChecks)
try suite("Palette", runPaletteChecks)
try suite("Font", runFontChecks)
try suite("Layout", runLayoutChecks)
try suite("RecordingEngine", runRecordingEngineChecks)
try suite("RecordingHUD", runRecordingHUDChecks)
try suite("RecordingLibrary", runRecordingLibraryChecks)
try suite("VideoEditor", runVideoEditorChecks)
if onlySuites?.contains("VideoMask") == true { try suite("VideoMask", videoMaskChecks) }
try suite("RecordingSettings", runRecordingSettingsChecks)
try suite("Resource", runResourceChecks)
try suite("Quit", runQuitChecks)
try suite("MCP", runMCPChecks)
if onlySuites?.contains("MCPVideoEditing") == true { try suite("MCPVideoEditing", runMCPVideoEditingChecks) }
if onlySuites?.contains("MCPRecognitionProbe") == true { suite("MCPRecognitionProbe", runMCPRecognitionProbeChecks) }
try suite("Phone", runPhoneChecks)
try suite("ImageCompression", runImageCompressionChecks)
try suite("WebP", runWebPChecks)
try suite("ShareLink", runShareLinkChecks)
try suite("ScrollHorizontal", runScrollHorizontalChecks)
try suite("OpenImage", runOpenImageChecks)
try suite("ScrollFollow", runScrollFollowChecks)
try suite("Captions", runCaptionChecks)
try suite("SpokenLabels", runSpokenLabelChecks)
try suite("EmbeddedCapture", runEmbeddedCaptureChecks)
try suite("RecognitionGuard", runRecognitionGuardChecks)
try suite("EditorPerformance", runEditorPerformanceChecks)
try suite("EditorLarge", runEditorLargeCaptureChecks)
try suite("Print", runPrintChecks)
try suite("RecognitionHelper", runRecognitionHelperChecks)
try suite("RecognitionLanguages", runRecognitionLanguageChecks)
// Text recognition in each language, timed and scored (G32); only with ENSHOT_TEST_ONLY=LanguageMeasurements.
if onlySuites?.contains("LanguageMeasurements") == true { try suite("LanguageMeasurements", runRecognitionLanguageMeasurements) }
if onlySuites?.contains("ScreenMeasurements") == true { try suite("ScreenMeasurements") { try runScreenRecognitionMeasurements(oldFirst: false) } }
if onlySuites?.contains("ScreenMeasurementsOld") == true { try suite("ScreenMeasurementsOld") { try runScreenRecognitionMeasurements(oldFirst: true) } }
// Launch marketing renders (build/tests/marketing); only with ENSHOT_TEST_ONLY=Marketing, never in the default run.
if onlySuites?.contains("Marketing") == true { try suite("Marketing", runMarketingChecks) }
try runLayoutConflictChecks(since: checksStart)
TestEnv.cleanUp()
print(onlySuites == nil ? "All screenshot regression checks passed." : "Selected suites passed: " + onlySuites!.sorted().joined(separator: ", "))
