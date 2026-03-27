import SwiftUI
import AVFoundation

struct TimelineView: View {
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    @Binding var currentTime: Double
    let duration: Double
    let thumbnails: [CGImage]
    let onSeek: (Double) -> Void

    @State private var dragMode: TimelineDragMode = .none
    @State private var dragInitialValue: Double = 0

    private enum TimelineDragMode {
        case none, playhead, trimLeft, trimRight
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            Canvas { context, size in
                let dur = max(duration, 0.001)

                // 1. Thumbnail strip
                if !thumbnails.isEmpty {
                    let tw = w / CGFloat(thumbnails.count)
                    for (i, thumb) in thumbnails.enumerated() {
                        let x = CGFloat(i) * tw
                        let thumbRect = CGRect(x: x, y: 0, width: tw, height: h)
                        context.draw(Image(decorative: thumb, scale: 1.0), in: thumbRect)
                    }
                } else {
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(.controlBackgroundColor)))
                }

                // 2. Rounded clip mask (draw filled rounded rect border later)
                let fullRect = CGRect(origin: .zero, size: size)

                // 3. Trimmed-out regions (darkened)
                if trimStart > 0 {
                    let leftW = CGFloat(trimStart / dur) * w
                    context.fill(Path(CGRect(x: 0, y: 0, width: leftW, height: h)), with: .color(.black.opacity(0.55)))
                }
                if trimEnd < duration {
                    let rightX = CGFloat(trimEnd / dur) * w
                    context.fill(Path(CGRect(x: rightX, y: 0, width: w - rightX, height: h)), with: .color(.black.opacity(0.55)))
                }

                // 4. Active region border
                let activeX = CGFloat(trimStart / dur) * w
                let activeW = CGFloat((trimEnd - trimStart) / dur) * w
                let activeRect = CGRect(x: activeX, y: 0, width: activeW, height: h)
                context.stroke(Path(roundedRect: activeRect, cornerRadius: 6), with: .color(.accentColor), lineWidth: 2)

                // 5. Trim handles
                for side in [0, 1] {
                    let tx = side == 0 ? activeX : activeX + activeW
                    let handleRect = CGRect(x: tx - 4, y: (h - 48) / 2, width: 8, height: 48)
                    context.fill(Path(roundedRect: handleRect, cornerRadius: 4), with: .color(.white))
                    // Grip lines
                    for j in 0..<3 {
                        let ly = handleRect.minY + 10 + CGFloat(j) * 13
                        let lineRect = CGRect(x: tx - 1, y: ly, width: 2, height: 10)
                        context.fill(Path(roundedRect: lineRect, cornerRadius: 1), with: .color(.gray.opacity(0.5)))
                    }
                }

                // 6. Playhead
                let phX = CGFloat(currentTime / dur) * w
                // Triangle knob
                var tri = Path()
                tri.move(to: CGPoint(x: phX, y: 8))
                tri.addLine(to: CGPoint(x: phX - 6, y: 0))
                tri.addLine(to: CGPoint(x: phX + 6, y: 0))
                tri.closeSubpath()
                context.fill(tri, with: .color(.accentColor))
                // Vertical line
                context.fill(Path(CGRect(x: phX - 1, y: 0, width: 2, height: h)), with: .color(.accentColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dur = max(duration, 0.001)
                        if dragMode == .none {
                            // Determine what was clicked
                            let x = value.startLocation.x
                            let trimLeftX = CGFloat(trimStart / dur) * w
                            let trimRightX = CGFloat(trimEnd / dur) * w
                            let phX = CGFloat(currentTime / dur) * w

                            if abs(x - trimLeftX) < 14 {
                                dragMode = .trimLeft; dragInitialValue = trimStart
                            } else if abs(x - trimRightX) < 14 {
                                dragMode = .trimRight; dragInitialValue = trimEnd
                            } else {
                                dragMode = .playhead
                            }
                        }

                        let t = Double(value.location.x / w) * dur
                        switch dragMode {
                        case .trimLeft:
                            trimStart = max(0, min(t, trimEnd - 0.5))
                        case .trimRight:
                            trimEnd = min(duration, max(t, trimStart + 0.5))
                        case .playhead:
                            let clamped = max(trimStart, min(trimEnd, t))
                            currentTime = clamped
                            onSeek(clamped)
                        case .none: break
                        }
                    }
                    .onEnded { _ in dragMode = .none }
            )
        }
        .frame(height: 56)
    }
}

// Keep these for any external usage
enum TrimSide { case left, right }

struct TrimHandleView: View {
    let side: TrimSide
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.white)
            .frame(width: 8, height: 48)
            .shadow(radius: 2)
    }
}

struct PlayheadView: View {
    let height: CGFloat
    var body: some View {
        VStack(spacing: 0) {
            Triangle().fill(Color.accentColor).frame(width: 12, height: 8)
            Rectangle().fill(Color.accentColor).frame(width: 2, height: height)
        }
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.closeSubpath()
        }
    }
}
