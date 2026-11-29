import AppKit
import SwiftUI

@MainActor
final class RecordingHUDController {
    private var panel: NSPanel?
    private var timerTask: Task<Void, Never>?
    private var overlayWindow: RecordingOverlayWindow?

    func show(appState: AppState, onStart: @escaping () -> Void, onRedraw: @escaping () -> Void, onStop: @escaping () -> Void, onPause: @escaping () -> Void) {
        // An area arms on the display it was drawn on — which, for a remembered
        // area, isn't necessarily the one holding the key window.
        let screen = NSScreen.screens.first { $0.displayID == appState.recordingState?.recordingDisplayID }
            ?? NSScreen.main ?? NSScreen.screens[0]
        overlayWindow = RecordingOverlayWindow.show(appState: appState, screen: screen)
        let panelWidth: CGFloat = 320
        let panelHeight: CGFloat = 48
        let x = screen.frame.midX - panelWidth / 2
        let y = screen.frame.maxY - 64 - panelHeight

        let panel = NSPanel(
            contentRect: CGRect(x: x, y: y, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel, .hudWindow],
            backing: .buffered,
            defer: false
        )
        // Sit above the recording overlay's scrim (.screenSaver - 1) so the toolbox
        // stays fully bright and readable while the rest of the screen is dimmed.
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let hostingView = NSHostingView(rootView: RecordingHUDBinding(appState: appState, onStart: onStart, onRedraw: onRedraw, onStop: onStop, onPause: onPause))
        panel.contentView = hostingView

        panel.orderFront(nil)
        self.panel = panel

        startTimer(appState: appState)
    }

    func hide() {
        timerTask?.cancel()
        timerTask = nil
        panel?.orderOut(nil)
        panel = nil
        overlayWindow?.dismiss()
        overlayWindow = nil
    }

    private func startTimer(appState: AppState) {
        timerTask?.cancel()
        timerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                if appState.recordingState?.phase == .recording {
                    appState.recordingState?.elapsedSeconds += 1
                }
            }
        }
    }
}

// Bridge view so HUD can read/write AppState
private struct RecordingHUDBinding: View {
    @State var appState: AppState
    let onStart: () -> Void
    let onRedraw: () -> Void
    let onStop: () -> Void
    let onPause: () -> Void

    var body: some View {
        if appState.recordingState != nil {
            RecordingHUDView(
                state: Binding(
                    get: { appState.recordingState ?? RecordingState() },
                    set: { appState.recordingState = $0 }
                ),
                onStart: onStart,
                onRedraw: onRedraw,
                onPause: onPause,
                onStop: onStop
            )
        }
    }
}
