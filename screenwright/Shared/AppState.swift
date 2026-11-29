import SwiftUI
import Observation

@Observable
final class AppState {
    var mode: AppMode = .launcher
    var screenshotProjects: [UUID: ScreenshotProject] = [:]
    var videoProjects: [UUID: VideoProject] = [:]
    var recordingState: RecordingState? = nil

    func addScreenshotProject(_ project: ScreenshotProject) {
        screenshotProjects[project.id] = project
    }

    func screenshotProject(id: UUID) -> ScreenshotProject? {
        screenshotProjects[id]
    }

    func addVideoProject(_ project: VideoProject) {
        videoProjects[project.id] = project
    }

    func videoProject(id: UUID) -> VideoProject? {
        videoProjects[id]
    }
}

enum AppMode: Equatable {
    case launcher
    case windowPicker(CaptureType)
    case annotationCanvas(UUID)
    case recording
    case videoEditor(UUID)

    static func == (lhs: AppMode, rhs: AppMode) -> Bool {
        switch (lhs, rhs) {
        case (.launcher, .launcher): true
        case (.windowPicker(let a), .windowPicker(let b)): a == b
        case (.annotationCanvas(let a), .annotationCanvas(let b)): a == b
        case (.recording, .recording): true
        case (.videoEditor(let a), .videoEditor(let b)): a == b
        default: false
        }
    }
}

/// Lifecycle of a recording session. A session is *armed* the moment a source is
/// chosen; the user then presses Start (in the HUD or menu bar) to run the 3-2-1
/// countdown before capture actually begins.
enum RecordingPhase: Equatable {
    case armed              // source picked, waiting for Start
    case countdown(Int)     // 3 → 2 → 1 before capture
    case recording
    case paused
}

struct RecordingState {
    var phase: RecordingPhase = .armed
    var elapsedSeconds: Double = 0
    var outputURL: URL? = nil
    var recordingRect: CGRect? = nil  // nil = fullscreen, else the selected area in screen coords
    var recordingDisplayID: CGDirectDisplayID? = nil  // the display `recordingRect` lives on

    var isRecording: Bool { phase == .recording }
    var isPaused: Bool { phase == .paused }
    var isCounting: Bool { if case .countdown = phase { return true } else { return false } }
}
