import SwiftUI

struct RecordingHUDView: View {
    @Binding var state: RecordingState
    let onPause: () -> Void
    let onStop: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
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
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
        .frame(width: 280, height: 48)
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
