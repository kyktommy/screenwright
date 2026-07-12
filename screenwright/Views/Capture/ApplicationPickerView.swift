import SwiftUI
import AppKit
import AVFoundation

struct ApplicationPickerView: View {
    let captureType: CaptureType

    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var apps: [AppCaptureInfo] = []
    @State private var isLoading = true
    @State private var hoveredID: pid_t? = nil
    @State private var error: String? = nil

    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(captureType == .video ? "Record an Application" : "Capture an Application")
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
                ProgressView("Loading applications…")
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
                        ForEach(apps) { info in
                            AppTile(
                                info: info,
                                isHovered: hoveredID == info.id
                            ) {
                                selectApp(info)
                            }
                            .onHover { hoveredID = $0 ? info.id : nil }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .task { await loadApps() }
    }

    private func loadApps() async {
        isLoading = true
        error = nil
        do {
            let service = ScreenCaptureService()
            apps = try await service.fetchCapturableApplications()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private func selectApp(_ info: AppCaptureInfo) {
        if captureType == .video {
            startAppRecording(info)
        } else {
            captureAppScreenshot(info)
        }
    }

    private func captureAppScreenshot(_ info: AppCaptureInfo) {
        Task {
            do {
                let service = ScreenCaptureService()
                let image = try await service.captureApplication(info.scApp)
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

    private func startAppRecording(_ info: AppCaptureInfo) {
        RecordingCoordinator.shared.arm(
            rect: nil,
            begin: {
                try await RecordingCoordinator.shared.recordingService.startApplicationRecording(info.scApp)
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
        dismiss()
    }
}

private struct AppTile: View {
    let info: AppCaptureInfo
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(.controlBackgroundColor))
                        .frame(height: 100)

                    if let icon = NSRunningApplication(processIdentifier: info.id)?.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                    } else {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 32))
                            .foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(spacing: 2) {
                    Text(info.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(info.windowCount == 1 ? "1 window" : "\(info.windowCount) windows")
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
    }
}
