import AppKit
import SwiftUI
import Observation

/// Shared state for a full-screen drawing session.
@Observable
final class ScreenDrawState {
    /// false = draw mode (dimmed backdrop, canvas captures the pointer, no toolbox)
    /// true  = normal mode (click-through to the desktop, toolbox shown on top)
    var isControlMode = false
}

// MARK: - Controller

/// Drives the full-screen draw overlay.
///
/// Flow:
/// - Enter → **draw mode**: canvas captures the pointer, a "Drawing Mode" label
///   shows on top, the toolbox is hidden (it can't be clicked while drawing).
/// - Press **Esc** → **normal mode**: canvas becomes click-through so the desktop
///   is usable, and the toolbox appears on top (now clickable).
/// - Press **Esc** again → exit everything. (The toolbox ✕ also exits, and its
///   pencil button returns to draw mode.)
@MainActor
final class ScreenDrawController {
    static let shared = ScreenDrawController()

    private var canvasWindow: ScreenDrawCanvasWindow?
    private var toolbarWindow: ScreenDrawToolbarPanel?
    private var viewModel: AnnotationViewModel?
    private var keyMonitor: Any?
    private var lastEscTime: TimeInterval = 0
    private let state = ScreenDrawState()

    private var isActive: Bool { canvasWindow != nil }

    /// Toggle the session on/off (the global shortcut entry point). When starting,
    /// it draws on the screen under the cursor — the launcher's "Draw" button uses
    /// the shared screen picker instead (see `ScreenPickerView`).
    func toggle() {
        if isActive { stop() } else { begin(on: Self.screenUnderCursor()) }
    }

    func begin(on screen: NSScreen) {
        guard !isActive else { return }
        state.isControlMode = false

        let project = ScreenshotProject(image: Self.transparentImage(size: screen.frame.size))
        let vm = AnnotationViewModel(project: project)
        vm.selectedTool = .arrow
        viewModel = vm

        // The canvas is transparent, so the Mosaic tool has no pixels to redact.
        // Capture the live desktop (our own windows are excluded by the capture
        // filter) and use it as the mosaic source, normalized to the screen's
        // point size so annotation (image-space) coordinates stay 1:1.
        let displayID = screen.displayID
        let pointSize = screen.frame.size
        Task { @MainActor in
            guard let shot = try? await ScreenCaptureService().captureDisplay(displayID),
                  let normalized = Self.normalizedImage(shot, size: pointSize) else { return }
            vm.project.image = normalized
        }

        // Menu-bar / notch height — keep UI clear of the top notch.
        let topInset = max(0, screen.frame.maxY - screen.visibleFrame.maxY)

        // Canvas overlay — key window in draw mode so it captures the pointer
        // and Esc; becomes click-through in normal mode.
        let canvas = ScreenDrawCanvasWindow(screen: screen)
        let canvasView = ScreenDrawCanvasView(viewModel: vm, state: state, topInset: topInset)
        canvas.contentView = FirstMouseHostingView(rootView: canvasView)
        canvas.makeKeyAndOrderFront(nil)
        canvasWindow = canvas

        // Floating toolbar — created hidden; shown only in normal mode, where it
        // is the key window so its buttons/popovers are reliably clickable.
        // Sized to fit its content (a content-hugging pill) and centered just
        // below the menu bar / notch via visibleFrame.
        let bar = ScreenDrawToolbarPanel(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        bar.level = .screenSaver + 1
        bar.backgroundColor = .clear
        bar.isOpaque = false
        bar.hasShadow = true
        bar.isFloatingPanel = true
        bar.isMovableByWindowBackground = true
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let toolbar = ScreenDrawToolbarView(
            viewModel: vm,
            onReturnToDraw: { [weak self] in self?.setControlMode(false) },
            onExit: { [weak self] in self?.stop() }
        )
        let host = FirstMouseHostingView(rootView: toolbar)
        bar.contentView = host
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        let barWidth = ceil(fit.width), barHeight = ceil(fit.height)
        bar.setFrame(
            CGRect(x: screen.frame.midX - barWidth / 2,
                   y: screen.visibleFrame.maxY - 8 - barHeight,
                   width: barWidth, height: barHeight),
            display: false
        )
        toolbarWindow = bar   // intentionally not ordered front yet (hidden in draw mode)

        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
    }

    func stop() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        canvasWindow?.orderOut(nil)
        toolbarWindow?.orderOut(nil)
        canvasWindow = nil
        toolbarWindow = nil
        viewModel = nil
        state.isControlMode = false
    }

    private static func screenUnderCursor() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Switch between draw mode (false) and normal/control mode (true).
    private func setControlMode(_ on: Bool) {
        guard let canvas = canvasWindow else { return }
        viewModel?.commitText()
        // Dismiss any active selection/hover so it doesn't linger across the switch.
        viewModel?.selectedAnnotationID = nil
        viewModel?.hoveredAnnotationID = nil
        viewModel?.hoveredResizeHandle = nil
        state.isControlMode = on
        canvas.ignoresMouseEvents = on
        if on {
            // Normal mode: desktop is usable, toolbox visible & interactive.
            // The canvas stops hover-tracking here, so restore the arrow cursor
            // explicitly (the desktop takes over again once the mouse moves).
            NSCursor.arrow.set()
            toolbarWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            // Draw mode: hide toolbox, canvas regains key for drawing + Esc.
            toolbarWindow?.orderOut(nil)
            canvas.makeKeyAndOrderFront(nil)
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isActive else { return event }
            let vm = self.viewModel
            switch event.keyCode {
            case 53: // Esc
                if vm?.isEditingText == true { vm?.commitText(); return nil }
                let now = event.timestamp
                if now - self.lastEscTime < 0.35 {
                    self.lastEscTime = 0
                    self.stop()                                     // fast double-Esc → exit
                } else {
                    self.lastEscTime = now
                    self.setControlMode(!self.state.isControlMode)  // single Esc → toggle draw ↔ normal
                }
                return nil
            case 51, 117: // delete / forward-delete
                if vm?.isEditingText == true { return event }
                vm?.deleteSelected(); return nil
            case 6 where event.modifierFlags.contains(.command): // cmd+z / cmd+shift+z
                if vm?.isEditingText == true { return event }     // let the text field handle its own undo
                if event.modifierFlags.contains(.shift) { vm?.redo() } else { vm?.undo() }
                return nil
            default:
                return event
            }
        }
    }

    /// Redraws a captured screenshot to an exact point-size bitmap so it matches
    /// the transparent placeholder's dimensions (keeps image-space == screen points).
    private static func normalizedImage(_ image: CGImage, size: CGSize) -> CGImage? {
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// A fully transparent image used only to give the view model a screen-sized
    /// coordinate space (drawings live in image space == view space at scale 1).
    private static func transparentImage(size: CGSize) -> CGImage {
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return ctx?.makeImage() ?? CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                           bytesPerRow: 4, space: cs,
                                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                           provider: CGDataProvider(data: Data(count: 4) as CFData)!,
                                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

// MARK: - Windows

/// Floating toolbar panel — non-activating so it never steals Space focus, and
/// the key window while shown so its buttons/popovers are reliably clickable.
final class ScreenDrawToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Borderless full-screen panel hosting the drawing canvas. Key window in draw
/// mode (captures pointer, Esc, text typing); click-through in normal mode.
final class ScreenDrawCanvasWindow: NSPanel {
    override var canBecomeKey: Bool { true }

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        level = .screenSaver
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
}

// MARK: - Canvas view

struct ScreenDrawCanvasView: View {
    @Bindable var viewModel: AnnotationViewModel
    var state: ScreenDrawState
    var topInset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let imageFrame = CGRect(origin: .zero, size: geo.size)
            ZStack(alignment: .topLeading) {
                // Backdrop: dim in draw mode, clear (and passive) in normal mode.
                Color.black
                    .opacity(state.isControlMode ? 0.0 : 0.1)
                    .animation(.easeInOut(duration: 0.2), value: state.isControlMode)
                    .allowsHitTesting(false)

                Canvas { context, size in
                    viewModel.drawAnnotations(in: context, imageFrame: imageFrame)
                }
                .drawingGroup()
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
                    // In interact mode the desktop owns the cursor — never apply
                    // a drawing cursor.
                    guard !state.isControlMode else { return }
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
                .allowsHitTesting(!state.isControlMode)

                if viewModel.isEditingText {
                    TextInputOverlay(
                        text: $viewModel.textEditContent,
                        textWidth: $viewModel.textEditWidth,
                        strokeWidth: $viewModel.strokeWidth,
                        position: $viewModel.textEditPosition,
                        color: viewModel.selectedColor,
                        fontSize: viewModel.textFontSize,
                        scale: 1.0,
                        onCommit: { viewModel.commitText() },
                        onCancel: { viewModel.cancelTextEditing() }
                    )
                    .id(viewModel.textEditSessionID)
                }

                // "Drawing Mode" label — shown on top in draw mode (no toolbox).
                // Surfaces the active tool + color since the toolbox is hidden.
                if !state.isControlMode {
                    VStack(spacing: 6) {
                        HStack(spacing: 10) {
                            Text("Drawing Mode").font(.system(size: 14, weight: .semibold))
                            Divider().frame(height: 16)
                            Circle().fill(viewModel.selectedColor)
                                .frame(width: 13, height: 13)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                            Image(systemName: toolLabel.icon).font(.system(size: 12, weight: .medium))
                            Text(toolLabel.name).font(.system(size: 12, weight: .medium))
                        }
                        Text("Esc: tools  ·  double-Esc: exit")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, topInset + 12)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }

                // Screen-edge border: accent in draw mode, green in normal mode.
                Rectangle()
                    .strokeBorder(
                        state.isControlMode ? Color.green : Color.accentColor,
                        lineWidth: 4
                    )
                    .animation(.easeInOut(duration: 0.2), value: state.isControlMode)
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private func cursorForHover(location: CGPoint, imageFrame: CGRect) -> NSCursor {
        switch viewModel.selectedTool {
        case .select: return viewModel.updateHover(at: location, imageFrame: imageFrame)
        case .text: return .iBeam
        default: return .crosshair
        }
    }

    /// Icon + name for the active tool, shown in the draw-mode label.
    private var toolLabel: (icon: String, name: String) {
        switch viewModel.selectedTool {
        case .select:    ("cursorarrow", "Select")
        case .arrow:     ("arrow.up.right", "Arrow")
        case .line:      ("line.diagonal", "Line")
        case .brush:     ("scribble.variable", "Brush")
        case .rectangle: ("rectangle", "Rectangle")
        case .ellipse:   ("circle", "Ellipse")
        case .blur:      ("checkerboard.rectangle", "Mosaic")
        case .text:      ("textformat", "Text")
        case .crop:      ("crop", "Crop")
        }
    }
}

// MARK: - Floating toolbar

struct ScreenDrawToolbarView: View {
    @Bindable var viewModel: AnnotationViewModel
    let onReturnToDraw: () -> Void
    let onExit: () -> Void

    var body: some View {
        AnnotationToolbarView(
            selectedTool: $viewModel.selectedTool,
            selectedColor: $viewModel.selectedColor,
            strokeWidth: $viewModel.strokeWidth,
            canUndo: viewModel.canUndo,
            canRedo: viewModel.canRedo,
            onUndo: viewModel.undo,
            onRedo: viewModel.redo,
            onClear: { viewModel.clearAll() },
            // Picking a tool (not color/exit) jumps straight back to draw mode.
            onToolChange: { viewModel.commitText(); onReturnToDraw() },
            floating: true,
            // Toolbar only appears while drawing is paused — don't mark a tool armed.
            highlightSelectedTool: false
        ) {
            HStack(spacing: 8) {
                Button(action: onReturnToDraw) {
                    Image(systemName: "pencil.tip.crop.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Switch to Draw mode")

                Button(action: onExit) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.red, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Exit drawing")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .padding(8)
    }
}
