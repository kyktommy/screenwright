import SwiftUI

struct TextOverlayListView: View {
    @Binding var overlays: [TextOverlay]
    let duration: Double
    let currentTime: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Text Overlays")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    let overlay = TextOverlay(
                        text: "Text",
                        startTime: max(0, min(currentTime, duration - 3)),
                        duration: 3,
                        position: CGPoint(x: 0.5, y: 0.8)
                    )
                    withAnimation { overlays.append(overlay) }
                } label: {
                    Label("Add Text", systemImage: "plus")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassEffect(.regular.interactive(), in: .capsule)
            }

            if overlays.isEmpty {
                Text("No text overlays")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                ForEach($overlays) { $overlay in
                    OverlayRowView(overlay: $overlay, duration: duration) {
                        withAnimation { overlays.removeAll { $0.id == overlay.id } }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Overlay Row

private struct OverlayRowView: View {
    @Binding var overlay: TextOverlay
    let duration: Double
    let onDelete: () -> Void

    // Snapshots captured at drag start to avoid cumulative drift
    @State private var dragBarInitialStart: Double? = nil
    @State private var dragLeftInitialStart: Double? = nil
    @State private var dragLeftInitialDuration: Double? = nil
    @State private var dragRightInitialDuration: Double? = nil

    var body: some View {
        HStack(spacing: 8) {
            TextField("Text", text: $overlay.text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)

            GeometryReader { geo in
                let w = geo.size.width
                let startX = CGFloat(overlay.startTime / max(duration, 0.001)) * w
                let barWidth = max(8, CGFloat(overlay.duration / max(duration, 0.001)) * w)

                ZStack(alignment: .leading) {
                    // Track background
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Time bar (drag to reposition)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.accentColor.opacity(0.6))
                        .frame(width: barWidth)
                        .offset(x: startX)
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    if dragBarInitialStart == nil {
                                        dragBarInitialStart = overlay.startTime
                                    }
                                    let delta = value.translation.width / w * duration
                                    let newStart = (dragBarInitialStart ?? 0) + delta
                                    overlay.startTime = max(0, min(newStart, duration - overlay.duration))
                                }
                                .onEnded { _ in dragBarInitialStart = nil }
                        )
                        .overlay(alignment: .leading) {
                            // Left edge — resize start
                            Rectangle()
                                .fill(Color.clear)
                                .frame(width: 8)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture()
                                        .onChanged { value in
                                            if dragLeftInitialStart == nil {
                                                dragLeftInitialStart = overlay.startTime
                                                dragLeftInitialDuration = overlay.duration
                                            }
                                            let delta = value.translation.width / w * duration
                                            let origStart = dragLeftInitialStart ?? overlay.startTime
                                            let origDur = dragLeftInitialDuration ?? overlay.duration
                                            let newStart = max(0, origStart + delta)
                                            let newDuration = max(0.5, origDur - delta)
                                            if newStart < origStart + origDur - 0.5 {
                                                overlay.startTime = newStart
                                                overlay.duration = newDuration
                                            }
                                        }
                                        .onEnded { _ in
                                            dragLeftInitialStart = nil
                                            dragLeftInitialDuration = nil
                                        }
                                )
                                .onHover { if $0 { NSCursor.resizeLeft.push() } else { NSCursor.pop() } }
                        }
                        .overlay(alignment: .trailing) {
                            // Right edge — resize duration
                            Rectangle()
                                .fill(Color.clear)
                                .frame(width: 8)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture()
                                        .onChanged { value in
                                            if dragRightInitialDuration == nil {
                                                dragRightInitialDuration = overlay.duration
                                            }
                                            let delta = value.translation.width / w * duration
                                            let origDur = dragRightInitialDuration ?? overlay.duration
                                            overlay.duration = max(0.5, min(origDur + delta, duration - overlay.startTime))
                                        }
                                        .onEnded { _ in dragRightInitialDuration = nil }
                                )
                                .onHover { if $0 { NSCursor.resizeRight.push() } else { NSCursor.pop() } }
                        }
                }
            }
            .frame(height: 24)

            Button {
                onDelete()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 6))
    }
}
