import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct AnnotationCanvasView: View {
    @State private var viewModel: AnnotationViewModel
    @State private var showExportDialog = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var magnifyStartScale: CGFloat = 1.0
    @State private var pendingExport: ExportRequest?
    @State private var viewportSize: CGSize = .zero
    @State private var showClearConfirm = false
    @AppStorage("defaultExportFormat") private var defaultFormatRaw: String = "jpeg"
    @AppStorage("jpegQuality") private var storedQuality: Double = 0.85

    private var exportFormat: ExportFormat {
        ExportFormat(rawValue: defaultFormatRaw.uppercased()) ?? .jpeg
    }
    private var exportQuality: Double { storedQuality }

    init(project: ScreenshotProject) {
        _viewModel = State(initialValue: AnnotationViewModel(project: project))
    }

    var body: some View {
        VStack(spacing: 0) {
            AnnotationToolbarView(
                selectedTool: $viewModel.selectedTool,
                selectedColor: $viewModel.selectedColor,
                strokeWidth: $viewModel.strokeWidth,
                canUndo: viewModel.canUndo,
                canRedo: viewModel.canRedo,
                onUndo: viewModel.undo,
                onRedo: viewModel.redo,
                onClear: { showClearConfirm = true },
                onToolChange: { viewModel.commitText() }
            ) {
                HStack(spacing: 8) {
                    CloudShareButton {
                        try await shareImage(viewModel: viewModel, format: exportFormat, quality: exportQuality)
                    }
                    DraggableExportIcon(
                        label: "IMAGE",
                        formatTag: exportFormat.rawValue,
                        iconName: "photo",
                        suggestedName: "\(viewModel.project.suggestedFilename).\(exportFormat == .png ? "png" : "jpg")",
                        onClick: { showExportDialog = true },
                        fileProvider: {
                            exportImageToTempFile(viewModel: viewModel, format: exportFormat, quality: exportQuality)
                        },
                        eagerDrag: true
                    )
                }
            }

            Divider()

            GeometryReader { geo in
                let imgW = viewModel.project.imageSize.width * zoomScale
                let imgH = viewModel.project.imageSize.height * zoomScale
                let contentW = max(geo.size.width, imgW)
                let contentH = max(geo.size.height, imgH)
                let imageX = (contentW - imgW) / 2
                let imageY = (contentH - imgH) / 2
                let imageFrame = CGRect(x: imageX, y: imageY, width: imgW, height: imgH)

                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        Color(.underPageBackgroundColor)
                            .frame(width: contentW, height: contentH)

                        CheckerboardPattern()
                            .frame(width: imgW, height: imgH)
                            .offset(x: imageX, y: imageY)

                        Image(decorative: viewModel.project.image, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: imgW, height: imgH)
                            .offset(x: imageX, y: imageY)

                        Canvas { context, size in
                            viewModel.drawAnnotations(in: context, imageFrame: imageFrame)
                        }
                        .frame(width: contentW, height: contentH)
                        .drawingGroup()
                        .focusable()
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    viewModel.handleDragChanged(value, imageFrame: imageFrame)
                                }
                                .onEnded { value in
                                    if viewModel.isEditingText { viewModel.commitText() }
                                    viewModel.handleDragEnded(value, imageFrame: imageFrame)
                                }
                        )
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                cursorForHover(location: location, imageFrame: imageFrame).set()
                            case .ended:
                                if viewModel.hoveredAnnotationID != nil { viewModel.hoveredAnnotationID = nil }
                                if viewModel.hoveredResizeHandle != nil { viewModel.hoveredResizeHandle = nil }
                                NSCursor.arrow.set()
                            @unknown default: break
                            }
                        }
                        .onKeyPress(.delete) {
                            guard !viewModel.isEditingText else { return .ignored }
                            viewModel.deleteSelected(); return .handled
                        }
                        .onKeyPress(.init("\u{7F}")) {
                            guard !viewModel.isEditingText else { return .ignored }
                            viewModel.deleteSelected(); return .handled
                        }

                        if viewModel.isEditingText {
                            TextInputOverlay(
                                text: $viewModel.textEditContent,
                                textWidth: $viewModel.textEditWidth,
                                strokeWidth: $viewModel.strokeWidth,
                                position: $viewModel.textEditPosition,
                                color: viewModel.selectedColor,
                                fontSize: viewModel.textFontSize * zoomScale,
                                scale: zoomScale,
                                onCommit: { viewModel.commitText() },
                                onCancel: { viewModel.cancelTextEditing() }
                            )
                            .id(viewModel.textEditSessionID)
                        }
                    }
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            zoomScale = (magnifyStartScale * value.magnification).clamped(to: 0.1...8.0)
                        }
                        .onEnded { _ in magnifyStartScale = zoomScale }
                )
                .onAppear {
                    viewportSize = geo.size
                    fitZoom(in: geo.size)
                }
                .onChange(of: geo.size) { _, newSize in viewportSize = newSize }
            }

            GlassStatusBar(
                zoomScale: $zoomScale,
                imageSize: viewModel.project.imageSize,
                onFit: { fitZoom(in: viewportSize) },
                onActual: { zoomScale = 1.0; magnifyStartScale = 1.0 }
            )
        }
        .navigationTitle(viewModel.project.suggestedFilename)
        .sheet(isPresented: $showExportDialog) {
            ScreenshotExportDialog(viewModel: viewModel) { request in
                pendingExport = request
                showExportDialog = false
            }
        }
        .onChange(of: showExportDialog) { _, isShowing in
            if !isShowing, let req = pendingExport {
                pendingExport = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    performExport(req)
                }
            }
        }
        .alert("Clear All Annotations", isPresented: $showClearConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) { viewModel.clearAll() }
        } message: {
            Text("This will remove all annotations. This action can be undone.")
        }
    }

    private func cursorForHover(location: CGPoint, imageFrame: CGRect) -> NSCursor {
        switch viewModel.selectedTool {
        case .select: return viewModel.updateHover(at: location, imageFrame: imageFrame)
        case .text: return .iBeam
        default: return .crosshair
        }
    }

    private func fitZoom(in size: CGSize) {
        let imgW = viewModel.project.imageSize.width
        let imgH = viewModel.project.imageSize.height
        guard imgW > 0, imgH > 0, size.width > 0, size.height > 0 else { return }
        zoomScale = min((size.width - 48) / imgW, (size.height - 48) / imgH, 1.0)
        magnifyStartScale = zoomScale
    }

    private func performExport(_ req: ExportRequest) {
        guard let bitmap = viewModel.exportToBitmap() else { return }
        let ext = req.format == .png ? "png" : "jpg"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(viewModel.project.suggestedFilename).\(ext)"
        panel.allowedContentTypes = req.format == .png ? [.png] : [.jpeg]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data: Data?
        switch req.format {
        case .png: data = bitmap.representation(using: .png, properties: [:])
        case .jpeg: data = MozjpegEncoder.encode(bitmap, quality: Int(req.jpegQuality * 100))
        }
        if let d = data { try? d.write(to: url) }
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
    }
}

/// Writes the annotated image to a temp file for drag-and-drop export.
private func exportImageToTempFile(viewModel: AnnotationViewModel, format: ExportFormat, quality: Double) -> URL? {
    guard let bitmap = viewModel.exportToBitmap() else { return nil }
    let ext = format == .png ? "png" : "jpg"
    let filename = "\(viewModel.project.suggestedFilename).\(ext)"
    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
    let data: Data?
    switch format {
    case .png:  data = bitmap.representation(using: .png, properties: [:])
    case .jpeg: data = MozjpegEncoder.encode(bitmap, quality: Int(quality * 100))
    }
    guard let d = data else { return nil }
    try? d.write(to: tempURL)
    return tempURL
}

/// Bakes the annotated image and uploads it to Cloudinary, returning the shared URL.
private func shareImage(viewModel: AnnotationViewModel, format: ExportFormat, quality: Double) async throws -> URL {
    guard let bitmap = viewModel.exportToBitmap() else { throw CloudinaryError.encodingFailed }
    let data: Data?
    switch format {
    case .png:  data = bitmap.representation(using: .png, properties: [:])
    case .jpeg: data = MozjpegEncoder.encode(bitmap, quality: Int(quality * 100))
    }
    guard let d = data else { throw CloudinaryError.encodingFailed }
    let ext = format == .png ? "png" : "jpg"
    return try await CloudinaryManager.shared.share(
        imageData: d, filename: "\(viewModel.project.suggestedFilename).\(ext)"
    )
}

// MARK: - Export request

enum ExportFormat: String, CaseIterable {
    case png = "PNG"
    case jpeg = "JPEG"
}

struct ExportRequest {
    let format: ExportFormat
    let scale: Int
    let jpegQuality: Double
}

// MARK: - Text Input Overlay

struct TextInputOverlay: View {
    @Binding var text: String
    @Binding var textWidth: CGFloat
    @Binding var strokeWidth: CGFloat
    @Binding var position: CGPoint
    let color: Color
    let fontSize: CGFloat
    let scale: CGFloat
    let onCommit: () -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool
    @State private var dragStartWidth: CGFloat?
    @State private var dragStartPos: CGPoint?
    @State private var dragStartStroke: CGFloat?
    @State private var dragStartWidthForScale: CGFloat?
    @State private var dragStartPosForScale: CGPoint?
    @State private var editorSize: CGSize = .zero

    private var viewWidth: CGFloat { textWidth * scale }
    private let handleSize: CGFloat = 10
    private let handleHit: CGFloat = 24

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(color)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .focused($isFocused)
                .frame(width: viewWidth)
                .frame(minHeight: max(fontSize * 1.6, fontSize * CGFloat(max(1, text.filter { $0 == "\n" }.count + 1)) * 1.35 + 12), maxHeight: 800)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background {
                    GeometryReader { geo in
                        Color.clear.onAppear { editorSize = geo.size }
                            .onChange(of: geo.size) { _, s in editorSize = s }
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .shadow(color: .black.opacity(0.3), radius: 2, x: 1, y: 1)

            // Left handle — anchor on right edge
            handleDot(cursor: .resizeLeftRight)
                .offset(x: -handleHit / 2, y: editorSize.height / 2 - handleHit / 2)
                .gesture(leftDrag())

            // Right handle — anchor on left edge
            handleDot(cursor: .resizeLeftRight)
                .offset(x: editorSize.width - handleHit / 2, y: editorSize.height / 2 - handleHit / 2)
                .gesture(rightDrag())

            // Bottom-left handle — anchor on top-right
            handleDot(cursor: .resizeUpDown)
                .offset(x: -handleHit / 2, y: editorSize.height - handleHit / 2)
                .gesture(bottomLeftScaleDrag())

            // Bottom-right handle — anchor on top-left
            handleDot(cursor: .resizeUpDown)
                .offset(x: editorSize.width - handleHit / 2, y: editorSize.height - handleHit / 2)
                .gesture(bottomRightScaleDrag())
        }
        .offset(x: position.x, y: position.y)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeyPress(.escape) { onCommit(); return .handled }
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }

    private func handleDot(cursor: NSCursor) -> some View {
        Circle()
            .fill(Color.white)
            .stroke(Color.accentColor, lineWidth: 1.5)
            .frame(width: handleSize, height: handleSize)
            .frame(width: handleHit, height: handleHit)
            .contentShape(Rectangle())
            .onHover { isHovered in
                if isHovered { cursor.push() } else { NSCursor.pop() }
            }
    }

    // Left handle: grow/shrink width, shift position to keep right edge fixed
    private func leftDrag() -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if dragStartWidth == nil { dragStartWidth = textWidth; dragStartPos = position }
                let delta = v.translation.width / scale
                let newWidth = max(60, (dragStartWidth ?? 200) - delta)
                let widthDiff = (newWidth - (dragStartWidth ?? 200)) * scale
                textWidth = newWidth
                position.x = (dragStartPos ?? position).x - widthDiff
            }
            .onEnded { _ in dragStartWidth = nil; dragStartPos = nil }
    }

    // Right handle: grow/shrink width, left edge stays fixed
    private func rightDrag() -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if dragStartWidth == nil { dragStartWidth = textWidth }
                textWidth = max(60, (dragStartWidth ?? 200) + v.translation.width / scale)
            }
            .onEnded { _ in dragStartWidth = nil }
    }

    // Bottom-left: proportional scale, anchor top-right
    private func bottomLeftScaleDrag() -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if dragStartStroke == nil {
                    dragStartStroke = strokeWidth
                    dragStartWidthForScale = textWidth
                    dragStartPosForScale = position
                }
                let drag = v.translation.height / scale
                let ratio = max(0.3, 1 + drag / 150)
                strokeWidth = max(4, min(48, (dragStartStroke ?? 8) * ratio))
                let newWidth = max(60, (dragStartWidthForScale ?? 200) * ratio)
                let widthDiff = (newWidth - (dragStartWidthForScale ?? 200)) * scale
                textWidth = newWidth
                position.x = (dragStartPosForScale ?? position).x - widthDiff
            }
            .onEnded { _ in dragStartStroke = nil; dragStartWidthForScale = nil; dragStartPosForScale = nil }
    }

    // Bottom-right: proportional scale, anchor top-left (position stays)
    private func bottomRightScaleDrag() -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if dragStartStroke == nil {
                    dragStartStroke = strokeWidth
                    dragStartWidthForScale = textWidth
                }
                let drag = v.translation.height / scale
                let ratio = max(0.3, 1 + drag / 150)
                strokeWidth = max(4, min(48, (dragStartStroke ?? 8) * ratio))
                textWidth = max(60, (dragStartWidthForScale ?? 200) * ratio)
            }
            .onEnded { _ in dragStartStroke = nil; dragStartWidthForScale = nil }
    }
}

// MARK: - Toolbar

struct AnnotationToolbarView<ExportContent: View>: View {
    @Binding var selectedTool: AnnotationTool
    @Binding var selectedColor: Color
    @Binding var strokeWidth: CGFloat
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onClear: () -> Void
    let onToolChange: () -> Void
    var showCrop: Bool = false
    var hideBlur: Bool = false
    var floating: Bool = false  // true: hug content (floating pill); false: full-width docked bar
    var highlightSelectedTool: Bool = true  // false: don't mark a tool active (e.g. while drawing is paused)
    var isCropActive: Binding<Bool>? = nil
    var showRipples: Bool = false          // video editor only: recorded clicks exist
    var ripplesActive: Binding<Bool>? = nil
    @ViewBuilder let exportContent: () -> ExportContent

    @State private var showColorPopover = false
    @State private var showStrokePopover = false
    @Namespace private var toolNamespace

    var body: some View {
        HStack(spacing: 8) {
            controlGroup
            sectionDivider
            exportContent()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: floating ? nil : .infinity)
        .background(.bar)
    }

    /// Drawing tools + style + history controls, evenly spaced and grouped by dividers.
    @ViewBuilder
    private var controlGroup: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                toolButton(.select,    icon: "cursorarrow")
                sectionDivider
                toolButton(.arrow,     icon: "arrow.up.right")
                toolButton(.line,      icon: "line.diagonal")
                toolButton(.brush,     icon: "scribble.variable")
                toolButton(.rectangle, icon: "rectangle")
                toolButton(.ellipse,   icon: "circle")
                if !hideBlur { toolButton(.blur, icon: "checkerboard.rectangle") }
                toolButton(.text,      icon: "textformat")
                if showCrop, let cropBinding = isCropActive {
                    let isActive = cropBinding.wrappedValue
                    Button {
                        withAnimation(.smooth(duration: 0.2)) {
                            cropBinding.wrappedValue.toggle()
                        }
                    } label: {
                        Image(systemName: "crop").symbolRenderingMode(.monochrome).font(.system(size: 14))
                            .foregroundStyle(isActive ? .white : .primary)
                            .frame(width: 32, height: 32).contentShape(Circle())
                            .background { if isActive { Circle().fill(Color.accentColor) } }
                    }
                    .buttonStyle(.plain)
                    .glassEffect(isActive ? .clear.interactive() : .regular.interactive(), in: .circle)
                }
                if showRipples, let ripplesBinding = ripplesActive {
                    let isActive = ripplesBinding.wrappedValue
                    Button {
                        withAnimation(.smooth(duration: 0.2)) {
                            ripplesBinding.wrappedValue.toggle()
                        }
                    } label: {
                        Image(systemName: "cursorarrow.click").symbolRenderingMode(.monochrome).font(.system(size: 14))
                            .foregroundStyle(isActive ? .white : .primary)
                            .frame(width: 32, height: 32).contentShape(Circle())
                            .background { if isActive { Circle().fill(Color.accentColor) } }
                    }
                    .buttonStyle(.plain)
                    .glassEffect(isActive ? .clear.interactive() : .regular.interactive(), in: .circle)
                    .help("Show click ripples")
                }
            }
        }

        sectionDivider

        Button { showColorPopover.toggle() } label: {
            Circle().fill(selectedColor).frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .popover(isPresented: $showColorPopover) {
            ColorPaletteView(selectedColor: $selectedColor, showPopover: $showColorPopover)
        }

        Button { showStrokePopover.toggle() } label: {
            ZStack {
                Capsule().fill(Color.clear)
                    .frame(width: 56, height: 32)
                HStack(spacing: 3) {
                    Circle().fill(Color.primary)
                        .frame(width: min(max(strokeWidth, 3), 12), height: min(max(strokeWidth, 3), 12))
                    Text("\(Int(strokeWidth))").font(.system(size: 11, design: .monospaced))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .popover(isPresented: $showStrokePopover) {
            StrokeWidthSlider(strokeWidth: $strokeWidth, showPopover: $showStrokePopover)
        }

        sectionDivider

        Button(action: onUndo) {
            Image(systemName: "arrow.uturn.backward").font(.system(size: 14))
                .frame(width: 32, height: 32).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(!canUndo)
        .keyboardShortcut("z", modifiers: .command)

        Button(action: onRedo) {
            Image(systemName: "arrow.uturn.forward").font(.system(size: 14))
                .frame(width: 32, height: 32).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(!canRedo)
        .keyboardShortcut("z", modifiers: [.command, .shift])

        Button(action: onClear) {
            Image(systemName: "trash").font(.system(size: 14))
                .frame(width: 32, height: 32).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    private var sectionDivider: some View {
        Divider().frame(height: 24)
    }

    @ViewBuilder
    private func toolButton(_ tool: AnnotationTool, icon: String) -> some View {
        let isActive = highlightSelectedTool && selectedTool == tool
        Button {
            onToolChange()
            withAnimation(.smooth(duration: 0.2)) { selectedTool = tool }
        } label: {
            Image(systemName: icon).symbolRenderingMode(.monochrome).font(.system(size: 14))
                .foregroundStyle(isActive ? .white : .primary)
                .frame(width: 32, height: 32).contentShape(Circle())
                .background { if isActive { Circle().fill(Color.accentColor) } }
        }
        .buttonStyle(.plain)
        .glassEffect(isActive ? .clear.interactive() : .regular.interactive(), in: .circle)
        .glassEffectID(isActive ? "activeTool" : "tool-\(icon)", in: toolNamespace)
    }
}

// MARK: - Color Palette Popover

struct ColorPaletteView: View {
    @Binding var selectedColor: Color
    @Binding var showPopover: Bool
    private let colors: [Color] = [.red, .orange, .yellow, .green, .blue, .purple, .pink, .cyan, .white, .black]

    var body: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 5), spacing: 6) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                    Button { selectedColor = color; showPopover = false } label: {
                        Circle().fill(color).frame(width: 28, height: 28)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            ColorPicker("Custom color", selection: $selectedColor, supportsOpacity: false)
        }.padding(12)
    }
}

// MARK: - Stroke Width Popover

struct StrokeWidthSlider: View {
    @Binding var strokeWidth: CGFloat
    @Binding var showPopover: Bool

    var body: some View {
        Slider(value: $strokeWidth, in: 4...16, step: 1)
            .frame(width: 160)
            .padding(12)
    }
}

// MARK: - Checkerboard background

private struct CheckerboardPattern: View {
    var body: some View {
        Canvas { context, size in
            let ts: CGFloat = 8
            let cols = Int(ceil(size.width / ts)), rows = Int(ceil(size.height / ts))
            for col in 0..<cols {
                for row in 0..<rows {
                    let isDark = (col + row) % 2 == 0
                    let c = isDark ? Color(.controlBackgroundColor) : Color(.separatorColor).opacity(0.3)
                    context.fill(Path(CGRect(x: CGFloat(col) * ts, y: CGFloat(row) * ts, width: ts, height: ts)), with: .color(c))
                }
            }
        }
    }
}

// MARK: - Status bar

private struct GlassStatusBar: View {
    @Binding var zoomScale: CGFloat
    let imageSize: CGSize
    let onFit: () -> Void
    let onActual: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button { zoomScale = max(0.1, zoomScale - 0.25) } label: {
                        Image(systemName: "minus").frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)

                    Text("\(Int(zoomScale * 100))%").font(.system(.caption, design: .monospaced).weight(.medium)).frame(minWidth: 44)

                    Button { zoomScale = min(8.0, zoomScale + 0.25) } label: {
                        Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            .glassEffect(.regular, in: .capsule)

            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button(action: onFit) {
                        Text("Fit").frame(minWidth: 32).padding(.horizontal, 8).padding(.vertical, 4).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Button(action: onActual) {
                        Text("1:1").frame(minWidth: 32).padding(.horizontal, 8).padding(.vertical, 4).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }

            Spacer()

            Text("\(Int(imageSize.width)) × \(Int(imageSize.height))")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }
}

// MARK: - Export dialog (settings only — no NSSavePanel here)

private struct ScreenshotExportDialog: View {
    let viewModel: AnnotationViewModel
    let onExport: (ExportRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("defaultExportFormat") private var defaultFormat: String = "jpeg"
    @AppStorage("jpegQuality") private var storedQuality: Double = 0.85
    @State private var format: ExportFormat?
    @State private var scale: Int = 1
    @State private var jpegQuality: Double?

    @Namespace private var formatNamespace
    @Namespace private var scaleNamespace

    private var activeFormat: ExportFormat {
        format ?? (ExportFormat(rawValue: defaultFormat.uppercased()) ?? .jpeg)
    }
    private var activeQuality: Double { jpegQuality ?? storedQuality }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Export Screenshot").font(.system(size: 20, weight: .semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("Format").font(.system(size: 13, weight: .semibold))
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(ExportFormat.allCases, id: \.self) { fmt in
                            let active = activeFormat == fmt
                            Button { withAnimation(.smooth(duration: 0.2)) { format = fmt } } label: {
                                Text(fmt.rawValue).foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .background { if active { Capsule().fill(Color.accentColor) } }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(active ? .clear.interactive() : .regular.interactive(), in: .capsule)
                            .glassEffectID(active ? "selectedFmt" : "fmt-\(fmt.rawValue)", in: formatNamespace)
                        }
                    }
                }
            }

            if activeFormat == .jpeg {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Quality — \(Int(activeQuality * 100))%").font(.system(size: 13, weight: .semibold))
                        Text("mozjpeg").font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                            .foregroundStyle(.green)
                    }
                    Slider(value: Binding(get: { activeQuality }, set: { jpegQuality = $0 }), in: 0.1...1.0, step: 0.05)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Scale").font(.system(size: 13, weight: .semibold))
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach([1, 2, 3], id: \.self) { s in
                            let active = scale == s
                            Button { withAnimation(.smooth(duration: 0.2)) { scale = s } } label: {
                                Text("\(s)x").foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .background { if active { Capsule().fill(Color.accentColor) } }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(active ? .clear.interactive() : .regular.interactive(), in: .capsule)
                            .glassEffectID(active ? "selectedScale" : "scale-\(s)", in: scaleNamespace)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button("Export") {
                    onExport(ExportRequest(format: activeFormat, scale: scale, jpegQuality: activeQuality))
                }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 380)
    }
}

// MARK: - Comparable clamp

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
