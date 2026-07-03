import SwiftUI
import AVFoundation

struct ScreenPickerView: View {
    let captureType: CaptureType

    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var displays: [DisplayInfo] = []
    @State private var isLoading = true
    @State private var hoveredID: CGDirectDisplayID? = nil
    @State private var error: String? = nil

    // Video recording (used when captureType == .video)
    @State private var recordingService = VideoRecordingService()
    @State private var hudController = RecordingHUDController()

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(headerTitle)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .glassButton()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            if isLoading {
                Spacer()
                ProgressView("Loading displays...")
                    .controlSize(.small)
                Spacer()
            } else if let err = error {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(displays) { info in
                            ScreenThumbnailTile(
                                info: info,
                                isHovered: hoveredID == info.id
                            ) {
                                selectDisplay(info)
                            }
                            .onHover { hoveredID = $0 ? info.id : nil }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 540, minHeight: 360)
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .task { await loadDisplays() }
    }

    private func loadDisplays() async {
        isLoading = true
        error = nil
        do {
            let service = ScreenCaptureService()
            displays = try await service.fetchDisplays()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private var headerTitle: String {
        switch captureType {
        case .video: "Record a Screen"
        case .draw:  "Draw on a Screen"
        case .image: "Capture a Screen"
        }
    }

    private func selectDisplay(_ info: DisplayInfo) {
        switch captureType {
        case .video: startDisplayRecording(info)
        case .draw:  startDraw(info)
        case .image: captureDisplayScreenshot(info)
        }
    }

    private func startDraw(_ info: DisplayInfo) {
        let screen = NSScreen.screens.first { $0.displayID == info.id }
        dismiss()
        // Start after the picker window closes so the canvas keeps key focus.
        DispatchQueue.main.async {
            if let screen { ScreenDrawController.shared.begin(on: screen) }
        }
    }

    private func captureDisplayScreenshot(_ info: DisplayInfo) {
        Task {
            do {
                let service = ScreenCaptureService()
                let image = try await service.captureDisplay(info.id)
                let project = ScreenshotProject(image: image)
                appState.addScreenshotProject(project)
                openEditorOnActiveSpace(matching: "annotation") {
                    openWindow(id: "annotation", value: project.id)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func startDisplayRecording(_ info: DisplayInfo) {
        appState.recordingState = RecordingState()
        hudController.show(
            appState: appState,
            onStop: { stopRecording() },
            onPause: { appState.recordingState?.isPaused.toggle() }
        )
        Task {
            do {
                recordingService.onFinished = { url in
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
                recordingService.onError = { err in
                    self.appState.recordingState = nil
                    self.hudController.hide()
                    self.error = err.localizedDescription
                }
                try await recordingService.startDisplayRecording(displayID: info.id)
                dismiss()
            } catch {
                appState.recordingState = nil
                hudController.hide()
                self.error = error.localizedDescription
            }
        }
    }

    private func stopRecording() {
        appState.recordingState = nil
        hudController.hide()
        Task { try? await recordingService.stopRecording() }
    }
}

private struct ScreenThumbnailTile: View {
    let info: DisplayInfo
    let isHovered: Bool
    let action: () -> Void

    @State private var thumbnail: CGImage? = nil

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(.controlBackgroundColor))
                        .frame(height: 140)

                    if let thumb = thumbnail {
                        Image(decorative: thumb, scale: 1.0)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 140)
                            .clipped()
                    } else {
                        Image(systemName: "display")
                            .font(.system(size: 36))
                            .foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(spacing: 2) {
                    Text(info.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text("\(info.width) x \(info.height)\(info.isMain ? " - Main" : "")")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassTileStyle())
        .scaleEffect(isHovered ? 1.02 : 1.0)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .task {
            let service = ScreenCaptureService()
            thumbnail = try? await service.captureDisplayThumbnail(info.scDisplay)
        }
    }
}
