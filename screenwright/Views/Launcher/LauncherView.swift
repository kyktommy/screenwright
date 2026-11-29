import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ScreenCaptureKit
import AVFoundation

struct LauncherView: View {
    /// Top inset for chromeless hosts (the menu-bar popover), standing in for
    /// the window's hidden-title-bar safe area — it keeps the ✕/⚙ row on its
    /// own strip above the content. The window leaves it 0 and uses the safe
    /// area itself.
    var topInset: CGFloat = 0

    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    @State private var captureError: String? = nil
    @State private var showError = false
    @State private var hasMultipleScreens = NSScreen.screens.count > 1
    @State private var devices: [AVCaptureDevice] = []

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ZStack(alignment: .top) {
            launcherContent
                .padding(.top, topInset)
            // Close and Settings sit in the top corners, title-bar style. Only
            // this layer ignores the top safe area, so the buttons ride in the
            // title-bar strip of the window (a no-op in the popover).
            HStack {
                titleBarButton("xmark", help: "Close") { hideLauncherWindow() }
                Spacer()
                titleBarButton("power", help: "Quit Screenwright") { quitApp() }
                titleBarButton("gearshape", help: "Settings") { openSettings() }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(edges: .top)
        }
        .frame(width: 520)
        .onKeyPress(.escape) {
            hideLauncherWindow()
            return .handled
        }
        .onAppear {
            hasMultipleScreens = NSScreen.screens.count > 1
            // Devices surface asynchronously after this — the notifications below
            // keep the Device dropdown current.
            DeviceCaptureService.enableScreenCaptureDevices()
            devices = DeviceCaptureService.connectedDevices()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
            devices = DeviceCaptureService.connectedDevices()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
            devices = DeviceCaptureService.connectedDevices()
        }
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

    /// The hidden title bar reserves a ~30pt top safe area. The content
    /// *respects* it — the strip is the top gap — so the window's ideal height
    /// equals the visible content and no dead space is left at the bottom.
    /// (Ignoring the safe area kept the reservation in the ideal height, which
    /// surfaced as an unfilled strip below the last row.)
    private var launcherContent: some View {
        VStack(spacing: 16) {
            // Screenshot section
            VStack(spacing: 12) {
                highlightedTitle("Screenshot", color: .yellow)
                segmentedRow([
                    ("rectangle.dashed", "Area", { handleAction(.imageArea) }),
                    hasMultipleScreens
                        ? ("display.2", "Screens", { handleAction(.imageScreenPicker) })
                        : ("rectangle.inset.filled", "Full", { handleAction(.imageFullscreen) }),
                    ("macwindow", "Window", { handleAction(.imageWindow) }),
                    ("app.dashed", "App", { handleAction(.imageApp) }),
                ])
            }

            // Video section
            VStack(spacing: 12) {
                highlightedTitle("Video", color: .orange)
                segmentedRow([
                    ("rectangle.dashed.badge.record", "Area", { handleAction(.videoArea) }),
                    hasMultipleScreens
                        ? ("display.2", "Screens", { handleAction(.videoScreenPicker) })
                        : ("rectangle.inset.filled.badge.record", "Full", { handleAction(.videoFullscreen) }),
                    ("macwindow", "Window", { handleAction(.videoWindow) }),
                    ("app.dashed", "App", { handleAction(.videoApp) }),
                ], recordBadge: true)
            }

            // Tools section — Device is a dropdown of connected iPhones/iPads,
            // so it rides in as the row's trailing cell.
            VStack(spacing: 12) {
                highlightedTitle("Tools", color: .green)
                segmentedRow([
                    ("pencil.tip.crop.circle", "Draw", { handleAction(.drawMode) }),
                    ("folder", "Import", { handleAction(.pickFile) }),
                    ("square.and.arrow.up.on.square", "Share", { handleAction(.cloudShare) }),
                ]) {
                    deviceMenu
                }
            }
        }
        .padding([.horizontal, .bottom], 20)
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

    private func quitApp() { quitScreenwright() }

    private func handleAction(_ action: LaunchAction) {
        // Exit any active area-selection overlay so its dark scrim doesn't
        // linger when switching to a different capture mode.
        AreaSelectionWindow.dismissActive()
        hideLauncherWindow()
        switch action {
        case .imageFullscreen:     captureFullscreen()
        case .imageScreenPicker:   openWindow(id: "screenPicker", value: CaptureType.image)
        case .imageWindow:         openWindow(id: "windowPicker", value: CaptureType.image)
        case .imageApp:            openWindow(id: "appPicker", value: CaptureType.image)
        case .imageArea:           openAreaSelectionForImage()
        case .videoFullscreen:     startVideoRecording(source: .fullscreen)
        case .videoScreenPicker:   openWindow(id: "screenPicker", value: CaptureType.video)
        case .videoArea:           openAreaSelectionForVideo()
        case .videoWindow:         openWindow(id: "windowPicker", value: CaptureType.video)
        case .videoApp:            openWindow(id: "appPicker", value: CaptureType.video)
        case .pickFile:            pickFile()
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
                        openEditorOnActiveSpace(matching: "annotation") {
                            self.openWindow(id: "annotation", value: project.id)
                        }
                    } catch {
                        showLauncherWindow()
                        self.showCaptureError(error)
                    }
                }
            },
            onCancel: { showLauncherWindow() }
        )
    }

    // MARK: - File pick

    /// One picker for both media kinds — the chosen file routes by extension
    /// through `openFile` (image → annotation canvas, video → video editor).
    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            .png, .jpeg, .heic, .tiff, .bmp, .gif, .webP,
            .movie, .mpeg4Movie, .quickTimeMovie,
        ]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image or video to edit"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            openFile(url, appState: appState)
        }
    }

    // MARK: - Video recording

    /// Arms a recording via the shared coordinator, which shows the HUD + menu-bar
    /// control in their "ready" state; capture begins after the user presses Start
    /// and the 3-2-1 countdown runs.
    private func startVideoRecording(source: VideoSource) {
        let area: AreaSelection? = { if case .area(let selection) = source { return selection } else { return nil } }()

        RecordingCoordinator.shared.arm(
            rect: area?.rect,
            displayID: area?.displayID,
            onRedraw: area == nil ? nil : { openAreaSelectionForVideo(redraw: true) },
            begin: {
                let service = RecordingCoordinator.shared.recordingService
                switch source {
                case .fullscreen:          try await service.startFullscreenRecording()
                case .window(let window):  try await service.startWindowRecording(window)
                case .area(let selection):
                    // The rect can be adjusted while armed — record (and remember) what's on screen now.
                    let rect = appState.recordingState?.recordingRect ?? selection.rect
                    AreaSelectionWindow.remember(AreaSelection(rect: rect, displayID: selection.displayID))
                    try await service.startAreaRecording(rect: rect, displayID: selection.displayID)
                }
            },
            onFinished: { url in
                let clicks = RecordingCoordinator.shared.recordingService.recordedClicks
                Task {
                    let asset = AVURLAsset(url: url)
                    if let dur = try? await asset.load(.duration) {
                        let project = VideoProject(fileURL: url, duration: CMTimeGetSeconds(dur), clickEvents: clicks)
                        appState.addVideoProject(project)
                        openEditorOnActiveSpace(matching: "videoEditor") {
                            openWindow(id: "videoEditor", value: project.id)
                        }
                    }
                }
            }
        )
    }

    /// A remembered area arms immediately — the armed stage's grips adjust it, so the
    /// selection overlay only appears to draw a fresh one (first use, or HUD Redraw).
    private func openAreaSelectionForVideo(redraw: Bool = false) {
        if !redraw, let last = AreaSelectionWindow.lastSelection() {
            startVideoRecording(source: .area(last))
            return
        }
        AreaSelectionWindow.show(
            restoreLast: false,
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

    // MARK: - Device capture

    private func openDevicePreview(_ device: AVCaptureDevice) {
        hideLauncherWindow()
        DevicePreviewController.shared.begin(
            device: device,
            onImage: { image in
                let project = ScreenshotProject(image: image)
                appState.addScreenshotProject(project)
                openEditorOnActiveSpace(matching: "annotation") {
                    openWindow(id: "annotation", value: project.id)
                }
            },
            onVideo: { url in
                Task {
                    let asset = AVURLAsset(url: url)
                    if let dur = try? await asset.load(.duration) {
                        let project = VideoProject(fileURL: url, duration: CMTimeGetSeconds(dur))
                        appState.addVideoProject(project)
                        openEditorOnActiveSpace(matching: "videoEditor") {
                            openWindow(id: "videoEditor", value: project.id)
                        }
                    }
                }
            }
        )
    }

    // MARK: - Error display

    private func showCaptureError(_ error: Error) {
        captureError = error.localizedDescription
        showError = true
    }

    // MARK: - Launcher components

    /// Plain secondary icon button for the launcher's top row (no glass — it
    /// stands in for the hidden title-bar buttons).
    @ViewBuilder
    private func titleBarButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverDarken(cornerRadius: 8)
        .help(help)
    }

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

    /// `emptyCells` appends dividerless clear cells so a partial row keeps the
    /// same cell width as the full 4-cell rows. `recordBadge` marks the Video
    /// row, which reuses the Screenshot icons: symbols with a genuine
    /// `.badge.record` variant use it, the rest get `RecordBadge`'s replica.
    /// `trailing` adds a custom last cell (e.g. a dropdown) after a divider.
    @ViewBuilder
    private func segmentedRow<Trailing: View>(
        _ items: [(icon: String, title: String, action: () -> Void)],
        emptyCells: Int = 0,
        recordBadge: Bool = false,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                if i > 0 {
                    Divider().frame(height: 48)
                }
                Button(action: items[i].action) {
                    cellLabel(icon: items[i].icon, title: items[i].title,
                              recordBadge: recordBadge && !items[i].icon.hasSuffix(".badge.record"))
                }
                .buttonStyle(.plain)
                .hoverDarken(cornerRadius: 10, inset: 4)
            }
            if Trailing.self != EmptyView.self {
                Divider().frame(height: 48)
                trailing()
            }
            ForEach(0..<emptyCells, id: \.self) { _ in
                Color.clear.frame(maxWidth: .infinity)
            }
        }
        // Height is fixed on the row, not the buttons, so every group is the
        // same height no matter what its cells contain.
        .frame(height: 80)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
    }

    private func cellLabel(icon: String, title: String, recordBadge: Bool = false) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .symbolRenderingMode(.monochrome)
                .modifier(RecordBadge(enabled: recordBadge))
                .frame(height: 32)
            Text(title)
                .font(.system(size: 13))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    /// Lists USB-connected iPhones/iPads; picking one opens its live preview,
    /// where the user takes screenshots or records.
    private var deviceMenu: some View {
        Menu {
            if devices.isEmpty {
                Text("No USB device")
            }
            ForEach(devices, id: \.uniqueID) { device in
                Button {
                    openDevicePreview(device)
                } label: {
                    Label(device.localizedName,
                          systemImage: device.localizedName.localizedCaseInsensitiveContains("iPad") ? "ipad" : "iphone")
                }
            }
        } label: {
            cellLabel(icon: "iphone", title: "Device")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .hoverDarken(cornerRadius: 10, inset: 4)
    }
}

// MARK: - Record badge

/// Replicates SF Symbols' `.badge.record` variant on symbols that lack one:
/// the base glyph is knocked out under the badge, then the record dot draws in
/// its place. Sizes/offsets are matched by eye to
/// `rectangle.dashed.badge.record` at the launcher's 28pt icon size.
private struct RecordBadge: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .mask(alignment: .bottomTrailing) {
                    Rectangle()
                        .overlay(alignment: .bottomTrailing) {
                            Circle()
                                .frame(width: 19, height: 19)
                                .offset(x: 9, y: 5)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "circle.inset.filled")
                        .font(.system(size: 15, weight: .heavy))
                        .offset(x: 7, y: 3)
                }
        } else {
            content
        }
    }
}

// MARK: - Hover highlight

/// 10% `primary` wash behind the button on hover (darkens in light mode,
/// lightens in dark). `inset` pulls the highlight in from the button edges so
/// it reads as a rounded pill inside segmented cells.
private struct HoverDarken: ViewModifier {
    let cornerRadius: CGFloat
    var inset: CGFloat = 0
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(.primary.opacity(hovering ? 0.2 : 0))
                    .padding(inset)
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.1), value: hovering)
    }
}

private extension View {
    func hoverDarken(cornerRadius: CGFloat, inset: CGFloat = 0) -> some View {
        modifier(HoverDarken(cornerRadius: cornerRadius, inset: inset))
    }
}

// MARK: - Supporting enums

private enum VideoSource {
    case fullscreen
    case window(SCWindow)
    case area(AreaSelection)
}

enum LaunchAction {
    case imageArea, imageFullscreen, imageScreenPicker, imageWindow, imageApp
    case videoArea, videoFullscreen, videoScreenPicker, videoWindow, videoApp
    case drawMode, cloudShare, pickFile
}

/// Menu-bar-only mode runs as an accessory app — no Dock icon, no Force Quit
/// entry — so every surface that can quit (launcher ⏻, status-item right-click,
/// permission overlay) funnels through here.
func quitScreenwright() {
    let editorsOpen = NSApp.windows.contains { window in
        guard window.isVisible, let id = window.identifier?.rawValue else { return false }
        return id.hasPrefix("annotation") || id.hasPrefix("videoEditor")
    }
    if editorsOpen {
        let alert = NSAlert()
        alert.messageText = "Quit Screenwright?"
        alert.informativeText = "Open editors will close and unsaved markup will be lost."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
    }
    NSApp.terminate(nil)
}
