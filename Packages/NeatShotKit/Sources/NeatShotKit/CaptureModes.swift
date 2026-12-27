import Cocoa

/// What the capture overlay does with the selection.
enum CaptureMode: String, CaseIterable {
    case area, window, fullscreen, scrolling, text, colorPicker

    var title: String {
        switch self {
        case .area: return L("Area")
        case .window: return L("Window")
        case .fullscreen: return L("Full Screen")
        case .scrolling: return L("Scrolling")
        case .text: return L("Text")
        case .colorPicker: return L("Color")
        }
    }

    var action: AppAction {
        switch self {
        case .area: return .captureArea
        case .window: return .captureWindow
        case .fullscreen: return .captureFullscreen
        case .scrolling: return .captureScrolling
        case .text: return .captureText
        case .colorPicker: return .pickColor
        }
    }
}

/// A one-off override of the after-capture settings (URL automation).
enum AfterCapture: String {
    case copy, save, pin, edit
}

/// Pages of the main window.
enum MainPage: Int, CaseIterable {
    case home, library, tutorials, pins
}

extension Notification.Name {
    /// Posted when recording or scrolling capture starts, progresses or ends.
    static let captureActivityChanged = Notification.Name("ENShot.CaptureActivityChanged")
}

/// Long-running capture work shown in the menu bar icon.
enum CaptureActivity: Equatable {
    case idle
    case recording(startedAt: Date, steps: Int, paused: Bool)
    /// A screen recording; its time is `RecordingCoordinator.shared.elapsed`.
    case screenRecording(paused: Bool)
    case scrolling(frames: Int)
}

final class ActivityMonitor {
    static let shared = ActivityMonitor()
    var current: CaptureActivity = .idle {
        didSet { if current != oldValue { NotificationCenter.default.post(name: .captureActivityChanged, object: self) } }
    }
}
