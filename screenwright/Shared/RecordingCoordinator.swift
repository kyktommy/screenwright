import AppKit
import SwiftUI

/// Single owner of the active video-recording session.
///
/// The three capture entry points (launcher, screen picker, window picker) and the
/// menu-bar item all drive recording through this one object, so start/stop/countdown
/// live in exactly one place and the floating HUD + menu-bar control never disagree
/// about state. Only one recording runs at a time, so a shared instance is enough.
@MainActor
final class RecordingCoordinator {
    static let shared = RecordingCoordinator()

    /// Wired once at launch — the app's single `AppState`.
    var appState: AppState?

    private let service = VideoRecordingService()
    private let hud = RecordingHUDController()
    private var countdownTask: Task<Void, Never>?

    /// Kicks off the actual ScreenCaptureKit stream. Supplied by the entry point when
    /// arming, because the source (display / window / area) is view-specific.
    private var beginCapture: (() async throws -> Void)?
    /// Hands the finished file back to the entry point so it can open the editor its
    /// own way (it captures the SwiftUI `openWindow` environment).
    private var onFinished: ((URL) -> Void)?
    /// Sends the user back to drag-select a fresh area. Only area sessions supply it.
    private var onRedraw: (() -> Void)?

    /// Exposed so entry points can call the right `start*` variant inside their
    /// `begin` closure without owning a service of their own.
    var recordingService: VideoRecordingService { service }

    private init() {}

    // MARK: - Session lifecycle

    /// Arm a session: show the HUD + menu-bar control in their "ready" state with a
    /// Start button. Capture doesn't begin until the user presses Start.
    func arm(rect: CGRect?,
             displayID: CGDirectDisplayID? = nil,
             onRedraw: (() -> Void)? = nil,
             begin: @escaping () async throws -> Void,
             onFinished: @escaping (URL) -> Void) {
        guard let appState else { return }
        cancelCountdown()

        self.beginCapture = begin
        self.onFinished = onFinished
        self.onRedraw = onRedraw

        var state = RecordingState()
        state.phase = .armed
        state.recordingRect = rect
        state.recordingDisplayID = displayID
        appState.recordingState = state
        phaseDidChange()

        service.onFinished = { [weak self] url in
            guard let self else { return }
            self.teardown()
            if let url { self.onFinished?(url) }
        }
        service.onError = { [weak self] error in
            guard let self else { return }
            self.teardown()
            self.presentError(error)
        }

        hud.show(
            appState: appState,
            onStart: { [weak self] in self?.start() },
            onRedraw: { [weak self] in self?.redraw() },
            onStop: { [weak self] in self?.stop() },
            onPause: { [weak self] in self?.togglePause() }
        )
    }

    /// User pressed Start (HUD or menu bar): run 3 → 2 → 1 (unless disabled in
    /// Settings), then begin capture.
    func start() {
        guard let appState, appState.recordingState?.phase == .armed else { return }
        let countdownEnabled = UserDefaults.standard.object(forKey: "videoCountdownEnabled") as? Bool ?? true
        countdownTask = Task {
            for n in stride(from: 3, through: 1, by: -1) where countdownEnabled {
                appState.recordingState?.phase = .countdown(n)
                phaseDidChange()
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            do {
                try await beginCapture?()
                appState.recordingState?.phase = .recording
                phaseDidChange()
            } catch {
                teardown()
                presentError(error)
            }
        }
    }

    /// Armed only: drop this session and hand back to the entry point's drag-select.
    func redraw() {
        guard appState?.recordingState?.phase == .armed, let onRedraw else { return }
        teardown()
        onRedraw()
    }

    func stop() {
        teardown()
        Task { try? await service.stopRecording() }
    }

    func togglePause() {
        guard let appState else { return }
        switch appState.recordingState?.phase {
        case .recording: appState.recordingState?.phase = .paused
        case .paused:    appState.recordingState?.phase = .recording
        default:         break
        }
        phaseDidChange()
    }

    // MARK: - Teardown

    /// Clears all UI (countdown, HUD, menu-bar state). Does not stop the stream —
    /// callers that need the stream stopped call `stop()`.
    private func teardown() {
        cancelCountdown()
        appState?.recordingState = nil
        hud.hide()
        phaseDidChange()
    }

    /// Deterministic redraw signal for the menu-bar item. It used to observe the
    /// phase via `withObservationTracking`, but the re-arm chain could miss the
    /// final transition and leave a stuck Stop button after a recording ended.
    private func phaseDidChange() {
        NotificationCenter.default.post(name: .recordingPhaseChanged, object: nil)
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
    }

    private func presentError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Recording Failed"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }
}
