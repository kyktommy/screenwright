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

struct RecordingState {
    var isRecording: Bool = true
    var isPaused: Bool = false
    var elapsedSeconds: Double = 0
    var outputURL: URL? = nil
    var recordingRect: CGRect? = nil  // nil = fullscreen, else the selected area in screen coords
}
