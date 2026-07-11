import SwiftUI

struct TimeRulerView: View {
    let duration: Double
    var currentTime: Double? = nil
    var onScrub: ((Double) -> Void)? = nil
    /// External scrub in progress (playhead dragged in the timeline below)
    var isScrubbing: Bool = false

    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { context, _ in
                guard duration > 0 else { return }

                // Playhead line — the ruler doubles as a scrub strip
                // (the knob triangle is an overlay so the edges don't clip it)
                if let currentTime {
                    let phX = CGFloat(currentTime / duration) * size.width
                    context.fill(
                        Path(CGRect(x: phX - 1, y: 0, width: 2, height: size.height)),
                        with: .color(.accentColor)
                    )
                }

                let interval = tickInterval(for: duration)
                var t = 0.0
                while t <= duration {
                    let x = CGFloat(t / duration) * size.width
                    let isMajor = t.truncatingRemainder(dividingBy: interval * 5) < 0.001

                    let tickHeight: CGFloat = isMajor ? 8 : 4
                    let path = Path { p in
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addLine(to: CGPoint(x: x, y: tickHeight))
                    }
                    context.stroke(path, with: .color(.secondary.opacity(0.6)), lineWidth: 1)

                    if isMajor {
                        let label = formatTime(t)
                        // Clamp anchor so edge labels stay visible
                        let anchor: UnitPoint
                        if t == 0 {
                            anchor = .topLeading
                        } else if abs(t - duration) < 0.001 {
                            anchor = .topTrailing
                        } else {
                            anchor = .top
                        }
                        context.draw(
                            Text(label)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary),
                            at: CGPoint(x: x, y: 10),
                            anchor: anchor
                        )
                    }
                    t += interval
                }

            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, size.width > 0, let onScrub else { return }
                        isDragging = true
                        let t = Double(value.location.x / size.width) * duration
                        onScrub(max(0, min(duration, t)))
                    }
                    .onEnded { _ in isDragging = false }
            )
            // Knob + scrub tooltip live in an overlay (not Canvas drawing)
            // so they can overflow the ruler bounds without clipping
            .overlay {
                if let currentTime, duration > 0 {
                    Triangle()
                        .fill(Color.accentColor)
                        .frame(width: 12, height: 8)
                        .position(x: CGFloat(currentTime / duration) * size.width, y: size.height - 4)
                        .allowsHitTesting(false)
                }
                if isDragging || isScrubbing, let currentTime, duration > 0 {
                    Text(formatTime(currentTime))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.78)))
                        .fixedSize()
                        .position(x: CGFloat(currentTime / duration) * size.width, y: 13)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 32)
    }

    private func tickInterval(for duration: Double) -> Double {
        let intervals = [0.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0]
        let targetTicks = 20.0
        return intervals.first { duration / $0 <= targetTicks } ?? 60.0
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        let cs = Int((seconds - Double(total)) * 100)
        return String(format: "%d:%02d.%02d", m, s, cs)
    }
}
