import SwiftUI
import AppKit
import AVFoundation

struct WindowPickerView: View {
    let captureType: CaptureType

    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var windows: [WindowInfo] = []
    @State private var isLoading = true
    @State private var hoveredID: CGWindowID? = nil
    @State private var error: String? = nil

    // Video recording (used when captureType == .video)
    @State private var recordingService = VideoRecordingService()
    @State private var hudController = RecordingHUDController()

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(captureType == .video ? "Record a Window" : "Select a Window")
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
                ProgressView("Loading windows…")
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
                        ForEach(windows) { info in
                            WindowThumbnailTile(
                                info: info,
                                isHovered: hoveredID == info.windowID
                            ) {
                                selectWindow(info)
                            }
                            .onHover { hoveredID = $0 ? info.windowID : nil }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .task { await loadWindows() }
    }

    private func loadWindows() async {
        isLoading = true
        error = nil
        do {
            let service = ScreenCaptureService()
            windows = try await service.fetchOpenWindows()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private func selectWindow(_ info: WindowInfo) {
        if captureType == .video {
            startWindowRecording(info)
        } else {
            captureWindowScreenshot(info)
        }
    }

    private func captureWindowScreenshot(_ info: WindowInfo) {
        Task {
            do {
                let service = ScreenCaptureService()
                let image = try await service.captureWindow(info.scWindow)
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

    private func startWindowRecording(_ info: WindowInfo) {
        appState.recordingState = RecordingState()
        hudController.show(
            appState: appState,
            onStop: { stopWindowRecording() },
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
                try await recordingService.startWindowRecording(info.scWindow)
                dismiss()
            } catch {
                appState.recordingState = nil
                hudController.hide()
                self.error = error.localizedDescription
            }
        }
    }

    private func stopWindowRecording() {
        appState.recordingState = nil
        hudController.hide()
        Task { try? await recordingService.stopRecording() }
    }
}

private struct WindowThumbnailTile: View {
    let info: WindowInfo
    let isHovered: Bool
    let action: () -> Void

    @State private var thumbnail: CGImage? = nil

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(.controlBackgroundColor))
                        .frame(height: 120)

                    if let thumb = thumbnail {
                        Image(decorative: thumb, scale: 1.0)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 120)
                            .clipped()
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: 32))
                            .foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(spacing: 2) {
                    Text(info.appName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(info.title)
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
            thumbnail = try? await service.captureWindowThumbnail(info.scWindow)
        }
    }
}

