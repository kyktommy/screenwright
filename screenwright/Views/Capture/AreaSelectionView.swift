import SwiftUI

struct AreaSelectionView: View {
    let onConfirm: (CGRect) -> Void
    let onCancel: () -> Void

    @State private var selectionStart: CGPoint? = nil
    @State private var selectionEnd: CGPoint? = nil
    @State private var isDragging = false

    private var selectionRect: CGRect? {
        guard let start = selectionStart, let end = selectionEnd else { return nil }
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        return rect.width > 4 && rect.height > 4 ? rect : nil
    }

    private var hasValidSelection: Bool {
        guard let rect = selectionRect else { return false }
        return rect.width > 32 && rect.height > 32
    }

    var body: some View {
        ZStack {
            // Dark scrim (always visible)
            Color.black.opacity(0.45)

            // Transparent cutout inside selection
            if let rect = selectionRect {
                Rectangle()
                    .fill(.black)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .blendMode(.destinationOut)
                    .allowsHitTesting(false)

                // Selection border
                Rectangle()
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)

                // Dimension label below selection
                if rect.width > 80 {
                    Text("\(Int(rect.width)) × \(Int(rect.height))")
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .glassEffect(.regular, in: .capsule)
                        .position(x: rect.midX, y: rect.maxY + 28)
                        .allowsHitTesting(false)
                }
            }

            // Hint label
            VStack {
                Spacer()
                Text(isDragging ? "Release to capture" : "Drag to select  ·  Esc to cancel")
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .animation(.easeOut(duration: 0.15), value: isDragging)
                    .padding(.bottom, 40)
            }
            .allowsHitTesting(false)
        }
        .compositingGroup()
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .local)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        selectionStart = value.startLocation
                    }
                    selectionEnd = value.location
                }
                .onEnded { _ in
                    isDragging = false
                    if let rect = selectionRect, hasValidSelection {
                        onConfirm(rect)
                    }
                }
        )
        .onKeyPress(.escape) {
            onCancel()
            return .handled
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { inside in
            if inside { NSCursor.crosshair.push() } else { NSCursor.pop() }
        }
    }
}
