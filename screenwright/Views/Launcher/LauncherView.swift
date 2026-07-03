import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ScreenCaptureKit
import AVFoundation

struct LauncherView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    @State private var captureError: String? = nil
    @State private var showError = false
    @State private var hasMultipleScreens = NSScreen.screens.count > 1

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 16) {
            // Screenshot section
            VStack(spacing: 8) {
                highlightedTitle("Screenshot", color: .yellow)
                segmentedRow([
                    ("rectangle.dashed", "Area", { handleAction(.imageArea) }),
                    hasMultipleScreens
                        ? ("display.2", "Screens", { handleAction(.imageScreenPicker) })
                        : ("rectangle.inset.filled", "Full", { handleAction(.imageFullscreen) }),
                    ("macwindow", "Window", { handleAction(.imageWindow) }),
                    ("photo.on.rectangle", "Pick", { handleAction(.imagePick) }),
                ])
            }

            // Video section
            VStack(spacing: 8) {
                highlightedTitle("Video", color: .orange)
                segmentedRow([
                    ("rectangle.dashed.badge.record", "Area", { handleAction(.videoArea) }),
                    hasMultipleScreens
                        ? ("display.2", "Screens", { handleAction(.videoScreenPicker) })
                        : ("rectangle.inset.filled.badge.record", "Full", { handleAction(.videoFullscreen) }),
                    ("macwindow.badge.plus", "Window", { handleAction(.videoWindow) }),
                    ("film.stack", "Pick", { handleAction(.videoPick) }),
                ])
            }

            // Tools section — Draw occupies the first quarter, matching the
            // 4-cell grid of the rows above.
            VStack(spacing: 8) {
                highlightedTitle("Tools", color: .green)
                HStack(spacing: 0) {
                    Button { handleAction(.drawMode) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "pencil.tip.crop.circle")
                                .font(.system(size: 28))
                                .symbolRenderingMode(.monochrome)
                                .frame(height: 32)
                            Text("Draw").font(.system(size: 13))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 80)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().frame(height: 48)
                    Button { handleAction(.cloudShare) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up.on.square")
                                .font(.system(size: 28))
                                .symbolRenderingMode(.monochrome)
                                .frame(height: 32)
                            Text("Share").font(.system(size: 13))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 80)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    ForEach(0..<2, id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 80)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
            }

            // Settings + Close
            HStack {
                Button { openSettings() } label: {
                    Label("Settings", systemImage: "gearshape")
                        .font(.system(size: 14))
                }
                .buttonStyle(.glass)

                Spacer()

                Button { hideLauncherWindow() } label: {
                    Label("Close", systemImage: "xmark")
                        .font(.system(size: 14))
                }
                .buttonStyle(.glass)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onKeyPress(.escape) {
            hideLauncherWindow()
            return .handled
        }
        .onAppear { hasMultipleScreens = NSScreen.screens.count > 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            hasMultipleScreens = NSScreen.screens.count > 1
        }
        .alert("Capture Failed", isPresented: $showError) {
            Button("OK") {}
        } message: {
            Text(captureError ?? "An unknown error occurred.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAnnotation)) { notification in
            if let id = notification.object as? UUID {
                openEditorOnActiveSpace(matching: "annotation") {
                    openWindow(id: "annotation", value: id)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openVideoEditor)) { notification in
            if let id = notification.object as? UUID {
                openEditorOnActiveSpace(matching: "videoEditor") {
                    openWindow(id: "videoEditor", value: id)
                }
            }
        }
    }

    private func handleDroppedFile(_ url: URL) {
        let ext = url.pathExtension.lowercased()

        if FileExtensions.image.contains(ext) {
            guard let nsImage = NSImage(contentsOf: url),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let project = ScreenshotProject(image: cgImage)
            appState.addScreenshotProject(project)
            openWindow(id: "annotation", value: project.id)
        } else if FileExtensions.video.contains(ext) {
            Task {
                let asset = AVURLAsset(url: url)
                if let dur = try? await asset.load(.duration) {
                    let project = VideoProject(fileURL: url, duration: CMTimeGetSeconds(dur))
                    appState.addVideoProject(project)
                    openWindow(id: "videoEditor", value: project.id)
                }
            }
        }
    }

    private func hideLauncherWindow() {
        NotificationCenter.default.post(name: .dismissMenuBarPopover, object: nil)
        NSApp.windows
            .filter { $0.identifier?.rawValue.contains("launcher") == true }
            .forEach { $0.orderOut(nil) }
    }

    /// True when the app runs as a menu-bar utility (no dock icon). In this mode
    /// the launcher *is* the popover, so the WindowGroup launcher window must stay
    /// hidden — re-showing it would drag the user to its origin desktop.
    private var isMenuBarMode: Bool {
        let showInDock = UserDefaults.standard.object(forKey: "displayModeDock") as? Bool ?? false
        let showInMenu = UserDefaults.standard.object(forKey: "displayModeMenu") as? Bool ?? true
        return !showInDock && showInMenu
    }

    /// Re-shows the launcher window after a capture flow. `bringToFront: false`
    /// is used when an editor is opening — the launcher drops behind it so focus
    /// stays on the editor. Either way `.moveToActiveSpace` keeps the window on
    /// the user's current desktop instead of switching Spaces to reach it.
    private func showLauncherWindow(bringToFront: Bool = true) {
        // In menu-bar mode the launcher is the popover; touching the hidden
        // WindowGroup window would yank the user back to its origin desktop.
        if isMenuBarMode { return }
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("launcher") == true }) else { return }
        window.collectionBehavior.insert(.moveToActiveSpace)
        if bringToFront {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderBack(nil)
        }
    }

    private func handleAction(_ action: LaunchAction) {
        // Exit any active area-selection overlay so its dark scrim doesn't
        // linger when switching to a different capture mode.
        AreaSelectionWindow.dismissActive()
        hideLauncherWindow()
        switch action {
        case .imageFullscreen:     captureFullscreen()
        case .imageScreenPicker:   openWindow(id: "screenPicker", value: CaptureType.image)
        case .imageWindow:         openWindow(id: "windowPicker", value: CaptureType.image)
        case .imagePick:           pickImageFile()
        case .imageArea:           openAreaSelectionForImage()
        case .videoFullscreen:     startVideoRecording(source: .fullscreen)
        case .videoScreenPicker:   openWindow(id: "screenPicker", value: CaptureType.video)
        case .videoArea:           openAreaSelectionForVideo()
        case .videoWindow:         openWindow(id: "windowPicker", value: CaptureType.video)
        case .videoPick:           pickVideoFile()
        case .drawMode:
            if NSScreen.screens.count > 1 {
                openWindow(id: "screenPicker", value: CaptureType.draw)
            } else {
                ScreenDrawController.shared.begin(on: NSScreen.main ?? NSScreen.screens[0])
            }
        case .cloudShare:
            openWindow(id: "cloudUpload")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Image capture

    private func captureFullscreen() {
        Task {
            // Small delay so the launcher window can hide/minimize before capture
            try? await Task.sleep(for: .milliseconds(200))
            do {
                let service = ScreenCaptureService()
                let image = try await service.captureFullscreen()
                let project = ScreenshotProject(image: image)
                appState.addScreenshotProject(project)
                openEditorOnActiveSpace(matching: "annotation") {
                    openWindow(id: "annotation", value: project.id)
                }
            } catch {
                showCaptureError(error)
            }
        }
    }

    private func openAreaSelectionForImage() {
        AreaSelectionWindow.show(
            onConfirm: { selection in
                Task {
                    do {
                        let service = ScreenCaptureService()
                        let image = try await service.captureArea(selection.rect, displayID: selection.displayID)
                        let project = ScreenshotProject(image: image)
                        self.appState.addScreenshotProject(project)
                        self.showLauncherWindow(bringToFront: false)
                        openEditorOnActiveSpace(matching: "annotation") {
                            self.openWindow(id: "annotation", value: project.id)
                        }
                    } catch {
                        self.showLauncherWindow()
                        self.showCaptureError(error)
                    }
                }
            },
            onCancel: { showLauncherWindow() }
        )
    }

    private func pickImageFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .bmp]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image to annotate"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let nsImage = NSImage(contentsOf: url),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return }
            let project = ScreenshotProject(image: cgImage)
            self.appState.addScreenshotProject(project)
            openEditorOnActiveSpace(matching: "annotation") {
                self.openWindow(id: "annotation", value: project.id)
            }
        }
    }

    // MARK: - Video recording

    @State private var recordingService = VideoRecordingService()
    @State private var hudController = RecordingHUDController()

    private func startVideoRecording(source: VideoSource) {
        var state = RecordingState()
        if case .area(let selection) = source { state.recordingRect = selection.rect }
        appState.recordingState = state

        hudController.show(
            appState: appState,
            onStop: { stopVideoRecording() },
            onPause: { togglePauseRecording() }
        )

        Task {
            do {
                recordingService.onFinished = { [self] url in
                    guard let url else { return }
                    Task {
                        let asset = AVURLAsset(url: url)
                        if let dur = try? await asset.load(.duration) {
                            let project = VideoProject(fileURL: url, duration: CMTimeGetSeconds(dur))
                            self.appState.addVideoProject(project)
                            openEditorOnActiveSpace(matching: "videoEditor") {
                                self.openWindow(id: "videoEditor", value: project.id)
                            }
                        }
                    }
                }
                recordingService.onError = { [self] error in
                    self.appState.recordingState = nil
                    self.hudController.hide()
                    self.showLauncherWindow()
                    self.showCaptureError(error)
                }

                switch source {
                case .fullscreen:          try await recordingService.startFullscreenRecording()
                case .window(let window):  try await recordingService.startWindowRecording(window)
                case .area(let selection):  try await recordingService.startAreaRecording(rect: selection.rect, displayID: selection.displayID)
                }
            } catch {
                appState.recordingState = nil
                hudController.hide()
                showLauncherWindow()
                showCaptureError(error)
            }
        }
    }

    private func stopVideoRecording() {
        appState.recordingState = nil
        hudController.hide()
        // The editor opens asynchronously via recordingService.onFinished; keep
        // the launcher behind so focus lands on the editor when it arrives.
        showLauncherWindow(bringToFront: false)
        Task { try? await recordingService.stopRecording() }
    }

    private func togglePauseRecording() {
        appState.recordingState?.isPaused.toggle()
    }

    private func openAreaSelectionForVideo() {
        AreaSelectionWindow.show(
            onConfirm: { selection in
                // Small delay so the overlay window is fully gone before recording starts
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    self.startVideoRecording(source: .area(selection))
                }
            },
            onCancel: { showLauncherWindow() }
        )
    }

    private func pickVideoFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a video to edit"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                let asset = AVURLAsset(url: url)
                if let dur = try? await asset.load(.duration) {
                    let project = VideoProject(fileURL: url, duration: CMTimeGetSeconds(dur))
                    self.appState.addVideoProject(project)
                    openEditorOnActiveSpace(matching: "videoEditor") {
                        self.openWindow(id: "videoEditor", value: project.id)
                    }
                }
            }
        }
    }

    // MARK: - Error display

    private func showCaptureError(_ error: Error) {
        captureError = error.localizedDescription
        showError = true
    }

    // MARK: - Launcher components

    @ViewBuilder
    private func highlightedTitle(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(color.opacity(0.35))
                    .rotationEffect(.degrees(-1.5))
            )
    }

    @ViewBuilder
    private func segmentedRow(_ items: [(icon: String, title: String, action: () -> Void)]) -> some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                if i > 0 {
                    Divider().frame(height: 48)
                }
                Button(action: items[i].action) {
                    VStack(spacing: 6) {
                        Image(systemName: items[i].icon)
                            .font(.system(size: 28))
                            .symbolRenderingMode(.monochrome)
                            .frame(height: 32)
                        Text(items[i].title)
                            .font(.system(size: 13))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 80)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
    }
}

// MARK: - Supporting enums

private enum VideoSource {
    case fullscreen
    case window(SCWindow)
    case area(AreaSelection)
}

enum LaunchAction {
    case imageArea, imageFullscreen, imageScreenPicker, imageWindow, imagePick
    case videoArea, videoFullscreen, videoScreenPicker, videoWindow, videoPick
    case drawMode, cloudShare
}
