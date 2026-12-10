import AppKit
import SwiftUI

// MARK: - Controller

/// Drives the full-screen draw overlay. One stage: the toolbox is always shown,
/// and the selected tool decides who owns the clicks.
///
/// - **Pointer** tool → canvas is click-through; the desktop/apps own the cursor.
/// - **Any other tool** (select, draw, text) → canvas captures the pointer.
/// - **Esc** → switch to Pointer. **Double-Esc** (or the toolbox ✕) → exit.
@MainActor
final class ScreenDrawController {
    static let shared = ScreenDrawController()

    private var canvasWindow: ScreenDrawCanvasWindow?
    private var toolbarWindow: ScreenDrawToolbarPanel?
    private var viewModel: AnnotationViewModel?
    private var keyMonitor: Any?
    private var lastEscTime: TimeInterval = 0

    private var isActive: Bool { canvasWindow != nil }

    /// Toggle the session on/off (the global shortcut entry point). When starting,
    /// it draws on the screen under the cursor — the launcher's "Draw" button uses
    /// the shared screen picker instead (see `ScreenPickerView`).
    func toggle() {
        if isActive { stop() } else { begin(on: Self.screenUnderCursor()) }
    }

    func begin(on screen: NSScreen) {
        guard !isActive else { return }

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

        // Canvas overlay — key window while a capturing tool is active (pointer,
        // Esc, text typing); click-through while the Pointer tool is active.
        let canvas = ScreenDrawCanvasWindow(screen: screen)
        let canvasView = ScreenDrawCanvasView(viewModel: vm)
        canvas.contentView = FirstMouseHostingView(rootView: canvasView)
        canvas.makeKeyAndOrderFront(nil)
        canvasWindow = canvas

        // Floating toolbar — always shown, one level above the canvas so it stays
        // clickable in every tool. Sized to fit its content (a content-hugging
        // pill) and centered just below the menu bar / notch via visibleFrame.
        let bar = ScreenDrawToolbarPanel(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        bar.backgroundColor = .clear
        bar.isOpaque = false
        bar.hasShadow = true
        bar.isFloatingPanel = true
        // After isFloatingPanel — that setter resets the level to .floating, which
        // put the bar *under* the canvas, so the canvas swallowed its clicks.
        bar.level = .screenSaver + 1
        bar.isMovableByWindowBackground = true
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let toolbar = ScreenDrawToolbarView(
            viewModel: vm,
            onToolChanged: { [weak self] tool in self?.applyTool(tool) },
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
        bar.orderFront(nil)   // shown, but the canvas stays key for drawing + Esc
        toolbarWindow = bar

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
    }

    private static func screenUnderCursor() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Pointer → click-through so the desktop owns the cursor; any other tool →
    /// the canvas captures the pointer and takes key (Esc, Delete, ⌘Z, text).
    private func applyTool(_ tool: AnnotationTool) {
        guard let canvas = canvasWindow else { return }
        let passthrough = tool == .pointer
        canvas.ignoresMouseEvents = passthrough
        if passthrough {
            viewModel?.commitText()
            // Dismiss selection/hover so they don't linger over the live desktop.
            viewModel?.selectedAnnotationID = nil
            viewModel?.hoveredAnnotationID = nil
            viewModel?.hoveredResizeHandle = nil
            // The canvas stops hover-tracking, so restore the arrow explicitly.
            NSCursor.arrow.set()
        } else {
            // Re-activate in case another app took focus while in Pointer, then
            // key the canvas itself (activate alone re-keys our last key window).
            NSApp.activate(ignoringOtherApps: true)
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
                    vm?.selectedTool = .pointer                     // single Esc → hand the cursor back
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

/// Borderless full-screen panel hosting the drawing canvas. Key window while a
/// capturing tool is active (pointer, Esc, text typing); click-through in Pointer.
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

    /// Pointer tool: the overlay is click-through and the desktop owns the cursor.
    private var isPassthrough: Bool { viewModel.selectedTool == .pointer }

    var body: some View {
        GeometryReader { geo in
            let imageFrame = CGRect(origin: .zero, size: geo.size)
            ZStack(alignment: .topLeading) {
                // Backdrop: dim while the canvas owns clicks, clear in Pointer.
                Color.black
                    .opacity(isPassthrough ? 0.0 : 0.1)
                    .animation(.easeInOut(duration: 0.2), value: isPassthrough)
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
                    // In Pointer the desktop owns the cursor — never apply a
                    // drawing cursor.
                    guard !isPassthrough else { return }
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
                .allowsHitTesting(!isPassthrough)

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

                // Screen-edge border: accent while the canvas owns clicks, green in Pointer.
                Rectangle()
                    .strokeBorder(
                        isPassthrough ? Color.green : Color.accentColor,
                        lineWidth: 4
                    )
                    .animation(.easeInOut(duration: 0.2), value: isPassthrough)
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
}

// MARK: - Floating toolbar

struct ScreenDrawToolbarView: View {
    @Bindable var viewModel: AnnotationViewModel
    let onToolChanged: (AnnotationTool) -> Void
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
            onToolChange: { viewModel.commitText() },
            floating: true,
            showPointer: true
        ) {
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
        // Every tool switch (toolbar click or Esc) routes through here, after the
        // new tool is set — `onToolChange` fires before the assignment.
        .onChange(of: viewModel.selectedTool) { _, tool in onToolChanged(tool) }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .padding(8)
    }
}
