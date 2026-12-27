import Cocoa
import ApplicationServices
import AVFoundation

extension Notification.Name {
    /// Posted when a privacy permission is found to have changed.
    static let permissionsChanged = Notification.Name("ENShot.PermissionsChanged")
}

/// The privacy switches NeatShot uses. Each is separate in System Settings › Privacy & Security.
enum Permission: CaseIterable {
    case screenRecording
    /// Posting scroll events (automatic scrolling). Listed as Accessibility
    /// before macOS 27 and as Device Control and Data Access from macOS 27.
    case eventControl
    /// Recording your voice with a screen recording.
    case microphone
    /// The camera bubble in a screen recording.
    case camera
    /// Reading key presses to show them in a screen recording.
    case inputMonitoring
}

enum Permissions {
    /// Tests click through pages that ask for permissions; no system prompt may come up then.
    static var promptsDisabledForTesting = false

    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var eventControl: Bool { CGPreflightPostEventAccess() }
    static var microphone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var camera: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }
    static var inputMonitoring: Bool { CGPreflightListenEventAccess() }

    static func isGranted(_ permission: Permission) -> Bool {
        switch permission {
        case .screenRecording: return screenRecording
        case .eventControl: return eventControl
        case .microphone: return microphone
        case .camera: return camera
        case .inputMonitoring: return inputMonitoring
        }
    }

    /// Whether asking would show the system prompt. Once the microphone or camera was refused, only System Settings
    /// can turn it on.
    static func canAsk(_ permission: Permission) -> Bool {
        switch permission {
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        case .camera: return AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
        case .screenRecording, .eventControl, .inputMonitoring: return !isGranted(permission)
        }
    }

    /// Shows the system prompt the first time; afterwards returns the current state. The microphone and camera
    /// answer later: this returns false while their prompt is up, and `.permissionsChanged` follows the answer.
    @discardableResult
    static func request(_ permission: Permission) -> Bool {
        let granted: Bool
        switch permission {
        case _ where promptsDisabledForTesting: granted = isGranted(permission)
        case .screenRecording: granted = screenRecording || CGRequestScreenCaptureAccess()
        case .eventControl: granted = eventControl || CGRequestPostEventAccess()
        case .inputMonitoring: granted = inputMonitoring || CGRequestListenEventAccess()
        case .microphone, .camera:
            granted = isGranted(permission)
            if !granted { requestAccess(permission) { _ in } }
        }
        NotificationCenter.default.post(name: .permissionsChanged, object: nil)
        return granted
    }

    /// Asks when macOS still can, and calls back on the main thread with the answer (at once when there is nothing to ask).
    static func requestAccess(_ permission: Permission, completion: @escaping (Bool) -> Void) {
        let media: AVMediaType
        switch permission {
        case .microphone: media = .audio
        case .camera: media = .video
        case .screenRecording, .eventControl, .inputMonitoring:
            completion(request(permission))
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: media) == .notDetermined, !promptsDisabledForTesting else {
            completion(isGranted(permission))
            return
        }
        AVCaptureDevice.requestAccess(for: media) { granted in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .permissionsChanged, object: nil)
                completion(granted)
            }
        }
    }

    /// The System Settings page of the switch.
    static func settingsURL(_ permission: Permission) -> URL? {
        let anchor: String
        switch permission {
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .eventControl: anchor = "Privacy_Accessibility"
        case .microphone: anchor = "Privacy_Microphone"
        case .camera: anchor = "Privacy_Camera"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?" + anchor)
    }

    static func open(_ permission: Permission) {
        if let url = settingsURL(permission) { NSWorkspace.shared.open(url) }
    }

    /// The name of the event control switch on this version of macOS.
    static var eventControlName: String {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? L("Device Control and Data Access") : L("Accessibility")
    }

    static func name(_ permission: Permission) -> String {
        switch permission {
        case .screenRecording: return L("Screen Recording")
        case .eventControl: return eventControlName
        case .microphone: return L("Microphone")
        case .camera: return L("Camera")
        case .inputMonitoring: return L("Input Monitoring")
        }
    }

    /// What a recording does without the microphone or camera (board 24): record without it, or open System Settings
    /// and start again. `recordWithout` runs when the user picks the first.
    static func mediaAccessNotice(_ permission: Permission, recordWithout: @escaping () -> Void) -> Notice {
        let isCamera = permission == .camera
        return Notice(style: .permission,
                      title: isCamera ? L("Camera access needed") : L("Microphone access needed"),
                      message: isCamera
                        ? L("Without it, the recording has no camera bubble. Record without the camera now, or turn it on in System Settings and start again.")
                        : L("Without it, the recording won't have your voice. Record without the microphone now, or turn it on in System Settings and start again."),
                      actions: [NoticeAction(title: isCamera ? L("Record Without Camera") : L("Record Without Microphone"), handler: recordWithout),
                                NoticeAction(title: L("Open System Settings"), isPrimary: true, handler: { open(permission) })],
                      key: "permission." + (isCamera ? "camera" : "microphone"))
    }

    /// Shows `mediaAccessNotice`.
    static func showMediaAccessNotice(_ permission: Permission, recordWithout: @escaping () -> Void) {
        NoticeCenter.shared.show(mediaAccessNotice(permission, recordWithout: recordWithout))
    }

    private static var lastState: [Bool]?
    /// Re-reads every switch and posts `.permissionsChanged` when one changed.
    static func refresh() {
        let state = Permission.allCases.map(isGranted)
        if let lastState, lastState == state { return }
        lastState = state
        NotificationCenter.default.post(name: .permissionsChanged, object: nil)
    }
}
