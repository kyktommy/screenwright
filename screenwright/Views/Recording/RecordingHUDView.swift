import SwiftUI

struct RecordingHUDView: View {
    @Binding var state: RecordingState
    let onStart: () -> Void
    let onRedraw: () -> Void
    let onPause: () -> Void
    let onStop: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                switch state.phase {
                case .armed:      armedControls
                case .countdown:  countdownControls
                case .recording, .paused: recordingControls
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
        .frame(width: 320, height: 48)
    }

    // MARK: - Armed (waiting for Start)

    @ViewBuilder
    private var armedControls: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)

        Text("Ready")
            .font(.system(size: 15).weight(.medium))
            .frame(minWidth: 60)

        // Start button
        Button {
            onStart()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "record.circle.fill")
                Text("Start")
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(Color.green, in: Capsule())
        }
        .buttonStyle(.plain)

        // Redraw — area sessions only: the grips adjust the area, this replaces it.
        if state.recordingRect != nil {
            Button {
                onRedraw()
            } label: {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .help("Draw a new area")
        }

        cancelButton
    }

    // MARK: - Countdown

    @ViewBuilder
    private var countdownControls: some View {
        if case .countdown(let n) = state.phase {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .opacity(0.5)

            Text("Starting")
                .font(.system(size: 15).weight(.medium))
                .frame(minWidth: 60)

            Text("\(n)")
                .font(.system(size: 20, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
                .contentTransition(.numericText(countsDown: true))
                .frame(width: 28, height: 28)
                .background(Color.red, in: Circle())
                .animation(.snappy, value: n)

            cancelButton
        }
    }

    // MARK: - Recording / Paused

    @ViewBuilder
    private var recordingControls: some View {
        Circle()
            .fill(state.isPaused ? Color.secondary : Color.red)
            .frame(width: 10, height: 10)
            .opacity(state.isPaused ? 0.5 : 1.0)
            .animation(
                state.isPaused ? .none : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
                value: state.isPaused
            )

        // Timer
        Text(formatTime(state.elapsedSeconds))
            .font(.system(size: 15, design: .monospaced).weight(.medium))
            .contentTransition(.numericText())
            .frame(minWidth: 60)

        // Pause/Resume button
        Button {
            onPause()
        } label: {
            Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)

        // Stop button
        Button {
            onStop()
        } label: {
            Image(systemName: "stop.fill")
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color.red, in: Circle())
        }
        .buttonStyle(.plain)
    }

    /// Bails out of an armed / counting-down session before capture begins.
    private var cancelButton: some View {
        Button {
            onStop()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
