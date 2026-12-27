import Cocoa
import AVFoundation

/// Connects NeatShotKit (Packages/NeatShotKit, shared with Enconvo) to this app: telemetry, NeatShot Cloud sharing,
/// the main window, Settings and Soniox voice. First thing at launch, and in the checks.
enum HostHooks {
    static func install() {
        NeatShotHost.captureCompleted = { Observability.current.track(.captureCompleted, kind: $0.kind) }
        NeatShotHost.reportError = { _ = Observability.current.report($0) }
        NeatShotHost.perform = { AppActions.perform($0) }
        NeatShotHost.capture = { AppActions.capture($0) }
        NeatShotHost.showRecordingSettings = { SettingsWindowController.shared.show(.recording) }
        NeatShotHost.showHistory = { MainWindowController.shared.show(.library) }
        NeatShotHost.relaunch = { SettingsWindowController.relaunch() }
        ShareHost.makeMenuItems = { Sharing.menuItems(for: $0, anchor: $1, store: $2, settings: $3, prepare: $4, onClose: $5) }
        ShareHost.isLinkSharingAvailable = { Sharing.isLinkSharingEnabled }
        ShareHost.copyLinkAction = { Sharing.copyLink($0, store: $1, settings: $2) }
        ShareHost.picker = { Sharing.showPicker($0, relativeTo: $1, of: $2, store: $3, settings: $4, onClose: $5) }
        ShareHost.uploadProgress = { Sharing.uploadProgress(for: $0) }
        SpokenLabelController.services = .live
    }
}

extension SpokenLabelServices {
    static let live = SpokenLabelServices(
        microphoneStatus: { AVCaptureDevice.authorizationStatus(for: .audio) },
        requestMicrophone: { Permissions.requestAccess(.microphone, completion: $0) },
        makeMicrophone: { MicrophoneCapture() },
        cloud: SonioxKeyStore.shared,
        languages: { SonioxConfig.preferredLanguages },
        script: { SonioxConfig.inScript($0, traditional: SonioxConfig.writesTraditionalChinese) },
        local: LocalSpeech.shared)
}
