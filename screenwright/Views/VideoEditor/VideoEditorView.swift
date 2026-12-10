import SwiftUI
import AVFoundation
import AVKit

@Observable
final class VideoEditorViewModel {
    var project: VideoProject
    let player: AVPlayer
    var currentTime: Double = 0
    var duration: Double = 0
    var isPlaying: Bool = false
    /// One slot per filmstrip frame, evenly spaced over the duration; nil until generated
    var thumbnails: [CGImage?] = []
    var showExportDialog = false
    var volume: Float = 1.0
    var videoSize: CGSize = .zero

    private var timeObserverToken: Any?
    private var loadTask: Task<Void, Never>?

    init(project: VideoProject) {
        self.project = project
        self.player = AVPlayer(url: project.fileURL)
        setupTimeObserver()
        loadTask = Task { [weak self] in
            await self?.loadAsset()
        }
    }

    deinit {
        loadTask?.cancel()
        player.pause()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
    }

    private func setupTimeObserver() {
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            let t = CMTimeGetSeconds(time)
            if t >= project.trimEnd && player.timeControlStatus == .playing {
                player.pause()
            }
            let playing = player.timeControlStatus == .playing
            // Suppress sub-frame time updates to reduce @Observable notifications.
            // 0.01s threshold matches the 10Hz observer interval granularity.
            if abs(currentTime - t) > 0.01 { currentTime = t }
            if isPlaying != playing { isPlaying = playing }
        }
    }

    private func loadAsset() async {
        let asset = AVURLAsset(url: project.fileURL)
        do {
            let dur = try await asset.load(.duration)
            guard !Task.isCancelled else { return }
            let totalSeconds = CMTimeGetSeconds(dur)
            duration = totalSeconds
            project.trimEnd = totalSeconds
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                let size = try? await track.load(.naturalSize)
                let transform = try? await track.load(.preferredTransform)
                guard !Task.isCancelled else { return }
                if let size, let transform {
                    let transformed = size.applying(transform)
                    videoSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
                } else if let size {
                    videoSize = size
                }
            }
            await loadThumbnails(asset: asset, duration: totalSeconds)
        } catch {}
    }

    private func loadThumbnails(asset: AVURLAsset, duration: Double) async {
        // Size the filmstrip for the screen it's shown on: pixel height = strip height × backing
        // scale (sharp, never upscaled), and one frame per tile across the widest display, so no
        // window size needs a regeneration.
        let (scale, screenWidth) = await MainActor.run {
            (NSScreen.screens.map(\.backingScaleFactor).max() ?? 2,
             NSScreen.screens.map(\.frame.width).max() ?? 1920)
        }
        let aspect = videoSize.height > 0 ? videoSize.width / videoSize.height : 16.0 / 9.0
        let tileWidth = max(TimelineView.stripHeight * aspect, 1)
        let count = min(max(Int((screenWidth / tileWidth).rounded(.up)), 2), 80)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let pixelHeight = TimelineView.stripHeight * scale
        generator.maximumSize = CGSize(width: (pixelHeight * aspect).rounded(.up), height: pixelHeight)
        // Speed: let the decoder snap to the nearest keyframe within half a tile's time span —
        // loose enough to skip most decoding, tight enough that a tile never shows its neighbour's frame.
        let spacing = duration / Double(count - 1)
        let tolerance = CMTime(seconds: spacing / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        // Publish each frame as it lands so the strip fills in instead of popping in at the end.
        thumbnails = Array(repeating: nil, count: count)
        for i in 0..<count {
            guard !Task.isCancelled else { generator.cancelAllCGImageGeneration(); return }
            let time = CMTime(seconds: spacing * Double(i), preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                thumbnails[i] = result.image
            }
        }
    }

    func togglePlayPause() {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            if currentTime >= project.trimEnd || currentTime < project.trimStart {
                seek(to: project.trimStart)
            }
            player.play()
        }
        // isPlaying is updated by the periodic observer — do not mutate it here
    }

    func seek(to time: Double) {
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time
    }

    func skipToStart() {
        seek(to: project.trimStart)
    }

    func skipToEnd() {
        seek(to: project.trimEnd)
    }

}

// MARK: - Main View

struct VideoEditorView: View {
    @State private var viewModel: VideoEditorViewModel
    @State private var annotationVM: VideoAnnotationViewModel
    @State private var showClearConfirm = false
    @State private var isCropActive = false
    @State private var isCropEditing = false
    @State private var isScrubbingPlayhead = false
    @Environment(\.openWindow) private var openWindow

    init(project: VideoProject) {
        let vm = VideoEditorViewModel(project: project)
        _viewModel = State(initialValue: vm)
        _annotationVM = State(initialValue: VideoAnnotationViewModel(videoSize: .zero))
    }

    var body: some View {
        GeometryReader { geo in
            VSplitView {
                // Top: toolbar + video + transport
                VStack(spacing: 0) {
                    // Annotation toolbar
                    AnnotationToolbarView(
                        selectedTool: $annotationVM.selectedTool,
                        selectedColor: $annotationVM.selectedColor,
                        strokeWidth: $annotationVM.strokeWidth,
                        canUndo: annotationVM.canUndo,
                        canRedo: annotationVM.canRedo,
                        onUndo: annotationVM.undo,
                        onRedo: annotationVM.redo,
                        onClear: { showClearConfirm = true },
                        onToolChange: { annotationVM.commitText() },
                        showCrop: true,
                        isCropActive: Binding(
                            get: { isCropActive },
                            set: { newValue in
                                isCropActive = newValue
                                isCropEditing = newValue
                            }
                        ),
                        showRipples: !viewModel.project.clickEvents.isEmpty,
                        ripplesActive: $viewModel.project.showClickRipples
                    ) {
                        HStack(spacing: 8) {
                            CloudShareButton {
                                try await shareVideo(project: viewModel.project)
                            }
                            DraggableExportIcon(
                                label: "VIDEO",
                                formatTag: "MP4",
                                iconName: "film",
                                suggestedName: "\(viewModel.project.exportFilename).mp4",
                                onClick: { viewModel.showExportDialog = true },
                                fileProvider: {
                                    exportVideoToTempFile(project: viewModel.project)
                                }
                            )
                        }
                    }

                    Divider()

                    // Player with annotation overlay
                    ZStack {
                        VideoPlayerView(player: viewModel.player)
                            .aspectRatio(viewModel.videoSize.width > 0 ? viewModel.videoSize.width / viewModel.videoSize.height : 16.0 / 9.0, contentMode: .fit)

                        // Annotation canvas (always visible)
                        GeometryReader { playerGeo in
                            let imageFrame = videoContentFrame(in: playerGeo.size)

                            ZStack(alignment: .topLeading) {
                                let _ = annotationVM.drawVersion
                                Canvas { context, size in
                                    annotationVM.drawAnnotations(in: context, imageFrame: imageFrame)
                                }
                                .frame(width: playerGeo.size.width, height: playerGeo.size.height)
                                .drawingGroup()

                                if annotationVM.isEditingText {
                                    TextInputOverlay(
                                        text: $annotationVM.textEditContent,
                                        textWidth: $annotationVM.textEditWidth,
                                        strokeWidth: $annotationVM.strokeWidth,
                                        position: $annotationVM.textEditPosition,
                                        color: annotationVM.selectedColor,
                                        fontSize: annotationVM.textFontSize * (playerGeo.size.width / max(1, viewModel.videoSize.width)),
                                        scale: playerGeo.size.width / max(1, viewModel.videoSize.width),
                                        onCommit: { annotationVM.commitText() },
                                        onCancel: { annotationVM.cancelTextEditing() }
                                    )
                                    .id(annotationVM.textEditSessionID)
                                }
                            }
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                    .onChanged { value in
                                        annotationVM.handleDragChanged(value, imageFrame: imageFrame)
                                    }
                                    .onEnded { value in
                                        if annotationVM.isEditingText { annotationVM.commitText() }
                                        annotationVM.handleDragEnded(value, imageFrame: imageFrame)
                                    }
                            )
                            .focusable()
                            .onKeyPress(.space) {
                                guard !annotationVM.isEditingText else { return .ignored }
                                viewModel.togglePlayPause(); return .handled
                            }
                            .onKeyPress("j") {
                                guard !annotationVM.isEditingText else { return .ignored }
                                viewModel.seek(to: max(viewModel.project.trimStart, viewModel.currentTime - 5)); return .handled
                            }
                            .onKeyPress("l") {
                                guard !annotationVM.isEditingText else { return .ignored }
                                viewModel.seek(to: min(viewModel.project.trimEnd, viewModel.currentTime + 5)); return .handled
                            }
                            .onKeyPress("k") {
                                guard !annotationVM.isEditingText else { return .ignored }
                                if viewModel.isPlaying { viewModel.togglePlayPause() }; return .handled
                            }
                            .onKeyPress(.delete) {
                                guard !annotationVM.isEditingText else { return .ignored }
                                annotationVM.deleteSelected(); return .handled
                            }
                            .onKeyPress(.init("\u{7F}")) {
                                guard !annotationVM.isEditingText else { return .ignored }
                                annotationVM.deleteSelected(); return .handled
                            }
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    cursorForHover(location: location, imageFrame: imageFrame).set()
                                case .ended:
                                    if annotationVM.hoveredAnnotationID != nil { annotationVM.hoveredAnnotationID = nil }
                                    if annotationVM.hoveredResizeHandle != nil { annotationVM.hoveredResizeHandle = nil }
                                    NSCursor.arrow.set()
                                @unknown default: break
                                }
                            }
                        }

                        // Click ripples (recorded clicks), shown when enabled
                        if viewModel.project.showClickRipples {
                            GeometryReader { playerGeo in
                                let imageFrame = videoContentFrame(in: playerGeo.size)
                                let now = viewModel.currentTime
                                Canvas { context, _ in
                                    for click in viewModel.project.clickEvents {
                                        let elapsed = now - click.time
                                        guard elapsed >= 0, elapsed <= ClickRippleStyle.duration else { continue }
                                        let p = elapsed / ClickRippleStyle.duration
                                        let center = CGPoint(
                                            x: imageFrame.minX + click.position.x * imageFrame.width,
                                            y: imageFrame.minY + click.position.y * imageFrame.height
                                        )
                                        let radius = 6 + (24 - 6) * p
                                        let opacity = 0.9 * (1 - p)
                                        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                                        let path = Path(ellipseIn: rect)
                                        context.fill(path, with: .color(ClickRippleStyle.color.opacity(opacity * 0.3)))
                                        context.stroke(path, with: .color(ClickRippleStyle.color.opacity(opacity)), lineWidth: 2)
                                    }
                                }
                                .frame(width: playerGeo.size.width, height: playerGeo.size.height)
                                .allowsHitTesting(false)
                            }
                        }

                        // Crop overlay (on top of annotations). Nil-safe binding: the
                        // rect can become nil mid-teardown when crop is toggled off,
                        // and a force-unwrapping Binding($…) would crash the animation.
                        if viewModel.project.cropRect != nil {
                            let cropRect = Binding(
                                get: { viewModel.project.cropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1) },
                                set: { viewModel.project.cropRect = $0 }
                            )
                            if isCropActive {
                                GeometryReader { playerGeo in
                                    let vf = videoContentFrame(in: playerGeo.size)
                                    let cropMode: CropDisplayMode = isCropEditing ? .editing : .preview
                                    CropOverlayView(cropRect: cropRect, videoFrame: vf, mode: cropMode)
                                }
                                .allowsHitTesting(isCropEditing)
                            } else if hasCropApplied {
                                GeometryReader { playerGeo in
                                    let vf = videoContentFrame(in: playerGeo.size)
                                    CropOverlayView(cropRect: cropRect, videoFrame: vf, mode: .indicator)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, idealHeight: geo.size.height * 0.75)
                    .padding(16)

                    // Transport controls
                    TransportControlsView(viewModel: viewModel)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
                .frame(minHeight: 400)

                // Bottom: timeline + annotation list (aligned 3-column layout)
                VStack(spacing: 0) {
                    Divider()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            // Time ruler
                            HStack(spacing: 0) {
                                Spacer().frame(width: 80)
                                TimeRulerView(
                                    duration: viewModel.duration,
                                    currentTime: viewModel.currentTime,
                                    onScrub: { t in
                                        let clamped = max(viewModel.project.trimStart, min(viewModel.project.trimEnd, t))
                                        viewModel.seek(to: clamped)
                                    },
                                    isScrubbing: isScrubbingPlayhead
                                )
                                Spacer().frame(width: 80)
                            }
                            .padding(.top, 8)

                            // Video timeline row
                            HStack(spacing: 0) {
                                HStack(spacing: 4) {
                                    Image(systemName: "film")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                    Text("Video")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 80, alignment: .leading)

                                TimelineView(
                                    trimStart: $viewModel.project.trimStart,
                                    trimEnd: $viewModel.project.trimEnd,
                                    currentTime: $viewModel.currentTime,
                                    isScrubbing: $isScrubbingPlayhead,
                                    duration: viewModel.duration,
                                    thumbnails: viewModel.thumbnails,
                                    onSeek: { viewModel.seek(to: $0) }
                                )

                                Spacer().frame(width: 80)
                            }

                            // Annotation timeline rows
                            AnnotationTimelineListView(
                                annotations: $annotationVM.annotations,
                                duration: viewModel.duration,
                                currentTime: viewModel.currentTime,
                                selectedAnnotationID: $annotationVM.selectedAnnotationID
                            )
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .frame(minHeight: 120)
            }
        }
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .navigationTitle(viewModel.project.suggestedFilename)
        .sheet(isPresented: $viewModel.showExportDialog) {
            VideoExportDialog(project: $viewModel.project)
        }
        .alert("Clear All Annotations", isPresented: $showClearConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) { annotationVM.clearAll() }
        } message: {
            Text("This will remove all annotations. This action can be undone.")
        }
        .onAppear {
            // Initial sync from project → annotation VM
            annotationVM.annotations = viewModel.project.annotations
            annotationVM.duration = viewModel.duration
            annotationVM.currentTime = viewModel.currentTime
            if viewModel.videoSize.width > 0 {
                annotationVM.videoSize = viewModel.videoSize
            }
            // Frame source for the Mosaic tool — samples the underlying video
            // (oriented to videoSize) so the redaction shows real pixelated
            // content on canvas, matching what export bakes in.
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: viewModel.project.fileURL))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            annotationVM.frameProvider = { time in
                let cm = CMTime(seconds: time, preferredTimescale: 600)
                return try? await generator.image(at: cm).image
            }
            annotationVM.regenerateAllMosaics()
        }
        .onChange(of: viewModel.currentTime) { _, newTime in
            annotationVM.currentTime = newTime
        }
        .onChange(of: viewModel.duration) { _, newDuration in
            annotationVM.duration = newDuration
        }
        .onChange(of: viewModel.videoSize) { _, newSize in
            if newSize.width > 0, newSize.height > 0 {
                annotationVM.videoSize = newSize
            }
        }
        // Sync annotation VM → project for export
        .onChange(of: annotationVM.drawVersion) { _, _ in
            viewModel.project.annotations = annotationVM.annotations
        }
        // Initialize crop rect when crop is toggled on; clear it when toggled
        // off at (near) full frame — dragging the edges back out removes the crop
        .onChange(of: isCropActive) { _, active in
            if active && viewModel.project.cropRect == nil {
                viewModel.project.cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            } else if !active, viewModel.project.cropRect?.isCropApplied == false {
                viewModel.project.cropRect = nil
            }
        }
        // When user selects an annotation tool, exit crop editing (keep scrim)
        .onChange(of: annotationVM.selectedTool) { _, _ in
            if isCropEditing { isCropEditing = false }
        }
    }

    private var hasCropApplied: Bool {
        viewModel.project.cropRect?.isCropApplied ?? false
    }

    private func videoContentFrame(in containerSize: CGSize) -> CGRect {
        let vs = viewModel.videoSize
        guard vs.width > 0 && vs.height > 0 else { return CGRect(origin: .zero, size: containerSize) }
        let videoAspect = vs.width / vs.height
        let containerAspect = containerSize.width / containerSize.height
        if videoAspect > containerAspect {
            let w = containerSize.width
            let h = w / videoAspect
            return CGRect(x: 0, y: (containerSize.height - h) / 2, width: w, height: h)
        } else {
            let h = containerSize.height
            let w = h * videoAspect
            return CGRect(x: (containerSize.width - w) / 2, y: 0, width: w, height: h)
        }
    }

    private func cursorForHover(location: CGPoint, imageFrame: CGRect) -> NSCursor {
        switch annotationVM.selectedTool {
        case .select: return annotationVM.updateHover(at: location, imageFrame: imageFrame)
        case .text: return .iBeam
        default: return .crosshair
        }
    }
}

// MARK: - Annotation Timeline List

struct AnnotationTimelineListView: View {
    @Binding var annotations: [Annotation]
    let duration: Double
    let currentTime: Double
    @Binding var selectedAnnotationID: UUID?

    private let rowPitch: CGFloat = 24 // 20px row + 4px gap

    @State private var draggingID: UUID?
    @State private var dragOffset: CGFloat = 0
    @State private var dragOriginalDisplayIndex: Int = 0
    @State private var proposedDisplayIndex: Int = 0

    /// Display order: reversed so top of list = last in array = frontmost on canvas
    private var displayOrder: [Annotation] {
        annotations.reversed()
    }

    /// Compute vertical shift for a non-dragged row to make room for the dragged item
    private func shiftForRow(displayIndex: Int) -> CGFloat {
        guard draggingID != nil else { return 0 }
        let orig = dragOriginalDisplayIndex
        let proposed = proposedDisplayIndex
        if orig < proposed {
            // Dragged down: rows in (orig, proposed] shift up
            if displayIndex > orig && displayIndex <= proposed { return -rowPitch }
        } else if orig > proposed {
            // Dragged up: rows in [proposed, orig) shift down
            if displayIndex >= proposed && displayIndex < orig { return rowPitch }
        }
        return 0
    }

    var body: some View {
        if !annotations.isEmpty {
            ZStack(alignment: .topLeading) {
                // Use UUID-keyed ForEach for stable view identity
                ForEach(Array(displayOrder.enumerated()), id: \.element.id) { displayIndex, annotation in
                    let isDragged = draggingID == annotation.id
                    let baseY = CGFloat(displayIndex) * rowPitch

                    AnnotationTimelineRow(
                        annotation: annotationBinding(for: annotation.id),
                        duration: duration,
                        isSelected: selectedAnnotationID == annotation.id,
                        isDragging: isDragged,
                        onSelect: { selectedAnnotationID = annotation.id },
                        onDelete: { withAnimation { annotations.removeAll { $0.id == annotation.id } } },
                        onReorderDragChanged: { translation in
                            if draggingID == nil {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    draggingID = annotation.id
                                }
                                dragOriginalDisplayIndex = displayIndex
                                proposedDisplayIndex = displayIndex
                                dragOffset = 0
                            }
                            dragOffset = translation
                            let slotDelta = Int(round(translation / rowPitch))
                            let newProposed = max(0, min(annotations.count - 1, dragOriginalDisplayIndex + slotDelta))
                            if newProposed != proposedDisplayIndex {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                    proposedDisplayIndex = newProposed
                                }
                            }
                        },
                        onReorderDragEnded: {
                            commitReorder()
                        }
                    )
                    .frame(height: rowPitch)
                    .offset(y: isDragged ? baseY + dragOffset : baseY + shiftForRow(displayIndex: displayIndex))
                    .scaleEffect(isDragged ? 0.9 : 1.0, anchor: .leading)
                    .shadow(color: .black.opacity(isDragged ? 0.2 : 0), radius: isDragged ? 6 : 0, y: isDragged ? 2 : 0)
                    .zIndex(isDragged ? 10 : 0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: draggingID)
                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: shiftForRow(displayIndex: displayIndex))
                }
            }
            .frame(height: CGFloat(annotations.count) * rowPitch, alignment: .topLeading)
            .padding(.bottom, 8)
        }
    }

    private func annotationBinding(for id: UUID) -> Binding<Annotation> {
        Binding(
            get: { annotations.first(where: { $0.id == id }) ?? annotations[0] },
            set: { newValue in
                if let idx = annotations.firstIndex(where: { $0.id == id }) {
                    annotations[idx] = newValue
                }
            }
        )
    }

    private func commitReorder() {
        let orig = dragOriginalDisplayIndex
        let proposed = proposedDisplayIndex
        if orig != proposed {
            // Convert display indices to array indices (display is reversed)
            let fromArray = annotations.count - 1 - orig
            let toArray = annotations.count - 1 - proposed
            let item = annotations.remove(at: fromArray)
            annotations.insert(item, at: toArray)
        }
        draggingID = nil
        dragOffset = 0
        proposedDisplayIndex = 0
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Annotation Timeline Row

private struct AnnotationTimelineRow: View {
    @Binding var annotation: Annotation
    let duration: Double
    let isSelected: Bool
    let isDragging: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    let onReorderDragChanged: (CGFloat) -> Void
    let onReorderDragEnded: () -> Void

    @State private var dragMode: RowDragMode = .none
    @State private var dragInitialStart: Double?
    @State private var dragInitialEnd: Double?

    private enum RowDragMode { case none, bar, leftEdge, rightEdge }

    private var typeIcon: String {
        switch annotation.type {
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .brush: "scribble.variable"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .blur: "eye.slash"
        case .text: "textformat"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left column: grip handle + type icon
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                Image(systemName: typeIcon)
                    .font(.system(size: 10))
                    .foregroundStyle(annotation.color)
            }
            .frame(width: 80, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in onReorderDragChanged(value.translation.height) }
                    .onEnded { _ in onReorderDragEnded() }
            )

            // Center column: time bar
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let dur = max(duration, 0.001)
                let ts = annotation.timeStart ?? 0
                let te = annotation.timeEnd ?? duration
                let startX = CGFloat(ts / dur) * w
                let barWidth = max(8, CGFloat((te - ts) / dur) * w)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.controlBackgroundColor).opacity(0.3))

                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.accentColor.opacity(isSelected ? 0.7 : 0.4))
                        .frame(width: barWidth, height: h)
                        .offset(x: startX)
                }
                .contentShape(Rectangle())
                .onTapGesture { onSelect() }
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            if dragMode == .none {
                                let x = value.startLocation.x
                                if abs(x - startX) < 10 {
                                    dragMode = .leftEdge
                                    dragInitialStart = ts; dragInitialEnd = te
                                } else if abs(x - (startX + barWidth)) < 10 {
                                    dragMode = .rightEdge
                                    dragInitialStart = ts; dragInitialEnd = te
                                } else if x >= startX && x <= startX + barWidth {
                                    dragMode = .bar
                                    dragInitialStart = ts; dragInitialEnd = te
                                }
                            }
                            let delta = Double(value.translation.width / w) * duration
                            switch dragMode {
                            case .bar:
                                let rangeDur = (dragInitialEnd ?? te) - (dragInitialStart ?? ts)
                                let newStart = max(0, min((dragInitialStart ?? ts) + delta, duration - rangeDur))
                                annotation.timeStart = newStart
                                annotation.timeEnd = newStart + rangeDur
                            case .leftEdge:
                                let newStart = max(0, (dragInitialStart ?? ts) + delta)
                                if newStart < (dragInitialEnd ?? te) - 0.5 { annotation.timeStart = newStart }
                            case .rightEdge:
                                let origTS = dragInitialStart ?? ts
                                annotation.timeEnd = min(duration, max(origTS + 0.5, (dragInitialEnd ?? te) + delta))
                            case .none: break
                            }
                        }
                        .onEnded { _ in
                            dragMode = .none; dragInitialStart = nil; dragInitialEnd = nil
                        }
                )
            }

            // Right column: delete button
            Button { onDelete() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 80)
        }
        .frame(height: 20)
        .opacity(isDragging ? 0.5 : 1)
    }
}

// MARK: - Transport Controls

private struct TransportControlsView: View {
    @Bindable var viewModel: VideoEditorViewModel

    var body: some View {
        HStack(spacing: 12) {
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button { viewModel.skipToStart() } label: {
                        Image(systemName: "backward.end.fill")
                            .frame(width: 32, height: 28)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Button { viewModel.togglePlayPause() } label: {
                        Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 36, height: 28)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Button { viewModel.skipToEnd() } label: {
                        Image(systemName: "forward.end.fill")
                            .frame(width: 32, height: 28)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }

            Text(formatTimecode(viewModel.currentTime) + " / " + formatTimecode(viewModel.duration))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer()

            // Volume
            HStack(spacing: 6) {
                Image(systemName: viewModel.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Slider(value: $viewModel.volume, in: 0...1)
                    .frame(width: 80)
                    .onChange(of: viewModel.volume) { _, v in
                        viewModel.player.volume = v
                    }
            }
        }
    }

}

/// Bakes the trimmed/cropped/annotated video and uploads it to Cloudinary, returning the shared URL.
private func shareVideo(project: VideoProject) async throws -> URL {
    let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(project.exportFilename).mp4")
    try? FileManager.default.removeItem(at: tempURL)
    try await ExportService().exportVideo(project: project, to: tempURL, format: .mp4, quality: .high)
    return try await CloudinaryManager.shared.share(videoURL: tempURL)
}

/// Exports trimmed/cropped/annotated video to a temp file for drag-and-drop.
/// Runs synchronously (blocks the drag provider thread) via a semaphore.
private func exportVideoToTempFile(project: VideoProject) -> URL? {
    let filename = "\(project.exportFilename).mp4"
    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
    // Remove stale temp file if it exists
    try? FileManager.default.removeItem(at: tempURL)

    let semaphore = DispatchSemaphore(value: 0)
    var success = false

    Task.detached {
        let service = ExportService()
        do {
            try await service.exportVideo(project: project, to: tempURL, format: .mp4, quality: .high)
            success = true
        } catch {
            success = false
        }
        semaphore.signal()
    }

    semaphore.wait()
    return success ? tempURL : nil
}

private func formatTimecode(_ seconds: Double) -> String {
    let total = Int(seconds)
    let m = total / 60
    let s = total % 60
    let cs = Int((seconds - Double(total)) * 100)
    return String(format: "%d:%02d.%02d", m, s, cs)
}

// MARK: - Video Export Dialog

private struct VideoExportDialog: View {
    @Binding var project: VideoProject
    @Environment(\.dismiss) private var dismiss

    @AppStorage("videoDefaultFormat") private var defaultFormat = "mp4"
    @AppStorage("videoDefaultQuality") private var defaultQuality = "medium"

    @State private var format: VideoExportFormat = .mp4
    @State private var quality: VideoExportQuality = .high
    @State private var filename: String = ""
    @State private var isExporting = false
    @State private var exportError: String? = nil

    @Namespace private var formatNamespace
    @Namespace private var qualityNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Export Video")
                .font(.system(size: 20, weight: .semibold))

            // Format picker
            VStack(alignment: .leading, spacing: 8) {
                Text("Format").font(.system(size: 13, weight: .semibold))
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(VideoExportFormat.allCases, id: \.self) { fmt in
                            let active = format == fmt
                            Button {
                                withAnimation(.smooth(duration: 0.2)) { format = fmt }
                            } label: {
                                Text(fmt.rawValue)
                                    .foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background { if active { Capsule().fill(Color.accentColor) } }
                            }
                            .buttonStyle(.plain)
                            .glassEffect(active ? .clear.interactive() : .regular.interactive(), in: .capsule)
                            .glassEffectID(active ? "selectedFmt" : "fmt-\(fmt.rawValue)", in: formatNamespace)
                        }
                    }
                }
            }

            // Quality picker
            VStack(alignment: .leading, spacing: 8) {
                Text("Quality").font(.system(size: 13, weight: .semibold))
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(VideoExportQuality.allCases, id: \.self) { q in
                            let active = quality == q
                            Button {
                                withAnimation(.smooth(duration: 0.2)) { quality = q }
                            } label: {
                                Text(q.rawValue)
                                    .foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background { if active { Capsule().fill(Color.accentColor) } }
                            }
                            .buttonStyle(.plain)
                            .glassEffect(active ? .clear.interactive() : .regular.interactive(), in: .capsule)
                            .glassEffectID(active ? "selectedQ" : "q-\(q.rawValue)", in: qualityNamespace)
                        }
                    }
                }
            }

            // Duration info
            let trimDuration = project.trimEnd - project.trimStart
            Text("Duration: \(formatTimecode(trimDuration))")
                .font(.callout)
                .foregroundStyle(.secondary)

            // Filename
            VStack(alignment: .leading, spacing: 8) {
                Text("Filename").font(.system(size: 13, weight: .semibold))
                TextField("Filename", text: $filename)
                    .textFieldStyle(.roundedBorder)
            }

            if let err = exportError {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.tint(.red), in: .capsule)
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)

                Button {
                    exportVideo()
                } label: {
                    if isExporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Export")
                    }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isExporting || filename.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear {
            filename = project.exportFilename
            format = defaultFormat == "mov" ? .mov : .mp4
            quality = VideoExportQuality.allCases.first { $0.rawValue.lowercased() == defaultQuality } ?? .high
        }
    }

    private func exportVideo() {
        let fileExt = format == .mov ? "mov" : "mp4"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename.hasSuffix(".\(fileExt)") ? filename : "\(filename).\(fileExt)"
        panel.allowedContentTypes = format == .mov ? [.quickTimeMovie] : [.mpeg4Movie]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            isExporting = true
            exportError = nil
            Task {
                let service = ExportService()
                do {
                    try await service.exportVideo(project: project, to: url, format: format, quality: quality)
                    isExporting = false
                    dismiss()
                    NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                } catch {
                    exportError = error.localizedDescription
                    isExporting = false
                }
            }
        }
    }

}

// MARK: - Crop Overlay
// All visuals rendered in a single Canvas pass for performance.
// One DragGesture on the full overlay handles move, corner resize, and edge resize
// by hit-testing the drag start location against handle zones.

private enum CropDisplayMode {
    case editing    // scrim + handles + grid + gestures
    case preview    // scrim + solid border + label (no handles, no gestures)
    case indicator  // dashed border + label only (no scrim)
}

private struct CropOverlayView: View {
    @Binding var cropRect: CGRect  // normalized 0-1 relative to video content
    let videoFrame: CGRect         // actual video content rect within the view
    var mode: CropDisplayMode = .editing

    @State private var dragStart: CGRect?
    @State private var dragMode: DragMode = .none

    private let handleSize: CGFloat = 10
    private let handleHit: CGFloat = 20  // hit-test radius
    private let minSize: CGFloat = 0.05

    private enum DragMode {
        case none, move
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
    }

    private var pr: CGRect {
        CGRect(x: videoFrame.minX + cropRect.minX * videoFrame.width,
               y: videoFrame.minY + cropRect.minY * videoFrame.height,
               width: cropRect.width * videoFrame.width,
               height: cropRect.height * videoFrame.height)
    }

    var body: some View {
        Canvas { context, size in
            let r = pr

            // Scrim: shown in editing + preview modes
            if mode == .editing || mode == .preview {
                var dimPath = Path(CGRect(origin: .zero, size: size))
                dimPath.addPath(Path(r))
                context.fill(dimPath, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
            }

            // Border
            switch mode {
            case .editing, .preview:
                context.stroke(Path(r), with: .color(.white), lineWidth: 1.5)
            case .indicator:
                context.stroke(Path(r), with: .color(.white.opacity(0.6)),
                               style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }

            // Handles + grid: editing mode only
            if mode == .editing {
                var grid = Path()
                grid.move(to: CGPoint(x: r.minX + r.width / 3, y: r.minY))
                grid.addLine(to: CGPoint(x: r.minX + r.width / 3, y: r.maxY))
                grid.move(to: CGPoint(x: r.minX + r.width * 2 / 3, y: r.minY))
                grid.addLine(to: CGPoint(x: r.minX + r.width * 2 / 3, y: r.maxY))
                grid.move(to: CGPoint(x: r.minX, y: r.minY + r.height / 3))
                grid.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height / 3))
                grid.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 2 / 3))
                grid.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 2 / 3))
                context.stroke(grid, with: .color(.white.opacity(0.3)), lineWidth: 0.5)

                let corners = [
                    CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
                ]
                let hs = handleSize
                for c in corners {
                    let dot = CGRect(x: c.x - hs / 2, y: c.y - hs / 2, width: hs, height: hs)
                    context.fill(Path(ellipseIn: dot), with: .color(.white))
                }

                let edgeHandles: [(CGPoint, CGSize)] = [
                    (CGPoint(x: r.midX, y: r.minY), CGSize(width: 24, height: 4)),
                    (CGPoint(x: r.midX, y: r.maxY), CGSize(width: 24, height: 4)),
                    (CGPoint(x: r.minX, y: r.midY), CGSize(width: 4, height: 24)),
                    (CGPoint(x: r.maxX, y: r.midY), CGSize(width: 4, height: 24)),
                ]
                for (center, sz) in edgeHandles {
                    let rect = CGRect(x: center.x - sz.width / 2, y: center.y - sz.height / 2, width: sz.width, height: sz.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white))
                }
            }

            // Dimension label
            let pct = "\(Int(cropRect.width * 100))% \u{00d7} \(Int(cropRect.height * 100))%"
            let text = Text(pct).font(.system(.caption, design: .monospaced).weight(.medium)).foregroundStyle(.white)
            context.draw(text, at: CGPoint(x: r.midX, y: r.maxY + 16))
        }
        .allowsHitTesting(false)
        .overlay {
            if mode != .editing { EmptyView() } else {
            // Single gesture layer for all drag interactions
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { v in
                            if dragStart == nil {
                                dragStart = cropRect
                                dragMode = hitTestMode(at: v.startLocation)
                            }
                            guard let start = dragStart else { return }
                            let dx = v.translation.width / videoFrame.width
                            let dy = v.translation.height / videoFrame.height
                            var r = start
                            switch dragMode {
                            case .none: break
                            case .move:
                                r.origin.x = max(0, min(start.minX + dx, 1 - start.width))
                                r.origin.y = max(0, min(start.minY + dy, 1 - start.height))
                            case .topLeft:
                                r.origin.x = min(start.maxX - minSize, start.minX + dx)
                                r.origin.y = min(start.maxY - minSize, start.minY + dy)
                                r.size.width = start.maxX - r.origin.x
                                r.size.height = start.maxY - r.origin.y
                            case .topRight:
                                r.size.width = max(minSize, start.width + dx)
                                r.origin.y = min(start.maxY - minSize, start.minY + dy)
                                r.size.height = start.maxY - r.origin.y
                            case .bottomLeft:
                                r.origin.x = min(start.maxX - minSize, start.minX + dx)
                                r.size.width = start.maxX - r.origin.x
                                r.size.height = max(minSize, start.height + dy)
                            case .bottomRight:
                                r.size.width = max(minSize, start.width + dx)
                                r.size.height = max(minSize, start.height + dy)
                            case .top:
                                r.origin.y = min(start.maxY - minSize, start.minY + dy)
                                r.size.height = start.maxY - r.origin.y
                            case .bottom:
                                r.size.height = max(minSize, start.height + dy)
                            case .left:
                                r.origin.x = min(start.maxX - minSize, start.minX + dx)
                                r.size.width = start.maxX - r.origin.x
                            case .right:
                                r.size.width = max(minSize, start.width + dx)
                            }
                            cropRect = r.clamped()
                        }
                        .onEnded { _ in dragStart = nil; dragMode = .none }
                )
            }
        }
    }

    private func hitTestMode(at point: CGPoint) -> DragMode {
        let r = pr
        let h = handleHit
        // Corners first (highest priority)
        if hypot(point.x - r.minX, point.y - r.minY) < h { return .topLeft }
        if hypot(point.x - r.maxX, point.y - r.minY) < h { return .topRight }
        if hypot(point.x - r.minX, point.y - r.maxY) < h { return .bottomLeft }
        if hypot(point.x - r.maxX, point.y - r.maxY) < h { return .bottomRight }
        // Edges
        if abs(point.y - r.minY) < h, point.x > r.minX + h, point.x < r.maxX - h { return .top }
        if abs(point.y - r.maxY) < h, point.x > r.minX + h, point.x < r.maxX - h { return .bottom }
        if abs(point.x - r.minX) < h, point.y > r.minY + h, point.y < r.maxY - h { return .left }
        if abs(point.x - r.maxX) < h, point.y > r.minY + h, point.y < r.maxY - h { return .right }
        // Inside = move
        if r.insetBy(dx: -h, dy: -h).contains(point) { return .move }
        return .none
    }
}

private extension CGRect {
    func clamped() -> CGRect {
        var r = self
        r.origin.x = max(0, r.origin.x)
        r.origin.y = max(0, r.origin.y)
        r.size.width = min(r.width, 1 - r.origin.x)
        r.size.height = min(r.height, 1 - r.origin.y)
        return r
    }
}
