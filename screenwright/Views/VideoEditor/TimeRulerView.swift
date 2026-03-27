import SwiftUI

struct TimeRulerView: View {
    let duration: Double

    var body: some View {
        Canvas { context, size in
            guard duration > 0 else { return }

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
                    context.draw(
                        Text(label)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary),
                        at: CGPoint(x: x, y: 14),
                        anchor: .center
                    )
                }
                t += interval
            }
        }
        .frame(height: 24)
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
