import AppKit
import SwiftUI
import AVFoundation

/// Owns one iPhone/iPad live preview: the `DeviceCaptureService` plus the
/// floating panel. From the panel the user takes screenshots or starts/stops
/// recordings; each result opens its editor and the preview stays up for more.
///
/// Separate from `RecordingCoordinator` on purpose — no scrim, no countdown,
/// no SCStream — a device feed is mirrored, not the Mac screen.
@MainActor
final class DevicePreviewController {
    static let shared = DevicePreviewController()

    private var service: DeviceCaptureService?
    private var panel: NSPanel?
    private var disconnectObserver: Any?
    /// Close was requested mid-recording — finish the file first, then close.
    private var closeAfterRecording = false
    private let state = DevicePreviewState()

    private static let barHeight: CGFloat = 44
    private static let padding: CGFloat = 8

    private init() {}

    func begin(device: AVCaptureDevice,
               onImage: @escaping (CGImage) -> Void,
               onVideo: @escaping (URL) -> Void) {
        // Never cut a running recording short — just surface it.
        if state.isRecording {
            panel?.orderFrontRegardless()
            return
        }
        teardown()

        let service = DeviceCaptureService()
        self.service = service
        state.reset(deviceName: device.localizedName)

        service.onFrameSize = { [weak self] size in
            self?.state.frameSize = size
            self?.fitPanel(to: size)
        }
        service.onRecordingStarted = { [weak self] in self?.state.recordingStart = .now }
        service.onRecordingFinished = { [weak self] url in
            guard let self else { return }
            state.isRecording = false
            state.recordingStart = nil
            if let url { onVideo(url) }
            if closeAfterRecording { teardown() }
        }
        service.onError = { [weak self] error in
            self?.teardown()
            Self.presentError(error)
        }

        disconnectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }

        showPanel(
            session: service.session,
            onScreenshot: { [weak self] in
                guard let image = self?.service?.grabFrame() else { return }
                onImage(image)
            },
            onRecord: { [weak self] in
                self?.state.isRecording = true
                self?.service?.startRecording()
            },
            onStop: { [weak self] in self?.service?.stopRecording() },
            onClose: { [weak self] in self?.close() }
        )

        Task {
            do {
                try await service.start(device: device)
            } catch {
                guard self.service === service else { return }
                teardown()
                Self.presentError(error)
            }
        }
    }

    private func close() {
        if state.isRecording, let service {
            closeAfterRecording = true
            service.stopRecording()
        } else {
            teardown()
        }
    }

    private func teardown() {
        service?.close()
        service = nil
        closeAfterRecording = false
        state.isRecording = false
        if let disconnectObserver { NotificationCenter.default.removeObserver(disconnectObserver) }
        disconnectObserver = nil
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - Panel

    private func showPanel(session: AVCaptureSession,
                           onScreenshot: @escaping () -> Void,
                           onRecord: @escaping () -> Void,
                           onStop: @escaping () -> Void,
                           onClose: @escaping () -> Void) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        // Portrait-phone placeholder until the first frame gives the real size.
        let size = Self.panelSize(forPreview: CGSize(width: 300, height: 600), on: screen)
        let origin = CGPoint(x: screen.visibleFrame.maxX - size.width - 24,
                             y: screen.visibleFrame.maxY - size.height - 24)

        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        // Normal level: a regular window that other apps and the editors can cover.
        panel.level = .normal
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: DevicePreviewView(
            session: session,
            state: state,
            onScreenshot: onScreenshot,
            onRecord: onRecord,
            onStop: onStop,
            onClose: onClose
        ))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// Re-fits the panel to the device's aspect (first frame, rotation), keeping
    /// its top-left corner where the user left it.
    private func fitPanel(to frameSize: CGSize) {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let size = Self.panelSize(forPreview: frameSize, on: screen)
        let frame = CGRect(x: panel.frame.minX, y: panel.frame.maxY - size.height,
                           width: size.width, height: size.height)
        panel.setFrame(frame, display: true, animate: true)
    }

    private static func panelSize(forPreview frame: CGSize, on screen: NSScreen) -> CGSize {
        let maxHeight = min(640, screen.visibleFrame.height * 0.75)
        let scale = min(640 / frame.width, maxHeight / frame.height)
        // Wide enough for the control bar even when the preview is a narrow portrait.
        return CGSize(width: max(280, (frame.width * scale).rounded() + padding * 2),
                      height: (frame.height * scale).rounded() + padding * 3 + barHeight)
    }

    private static func presentError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Device Capture Failed"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }
}

@Observable
final class DevicePreviewState {
    var deviceName = ""
    /// Device pixel size of the live feed — nil until the first frame.
    var frameSize: CGSize?
    /// True from Record until the file finishes; `recordingStart` lags it until
    /// the movie output actually begins writing.
    var isRecording = false
    var recordingStart: Date?

    func reset(deviceName: String) {
        self.deviceName = deviceName
        frameSize = nil
        isRecording = false
        recordingStart = nil
    }
}

// MARK: - Preview view

private struct DevicePreviewView: View {
    let session: AVCaptureSession
    let state: DevicePreviewState
    let onScreenshot: () -> Void
    let onRecord: () -> Void
    let onStop: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                CaptureSessionPreview(session: session)
                if state.frameSize == nil {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for \(state.deviceName)…\nKeep it unlocked and connected.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 8) {
                if state.isRecording { recordingControls } else { idleControls }
            }
            .padding(.horizontal, 4)
            .frame(height: 44)
        }
        .padding(8)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    @ViewBuilder
    private var idleControls: some View {
        // Device pixel size — what screenshots and recordings come out at.
        Text(state.frameSize.map { "\(Int($0.width))×\(Int($0.height))" } ?? state.deviceName)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        Spacer(minLength: 0)

        Button(action: onScreenshot) {
            Image(systemName: "camera.fill")
                .font(.system(size: 13))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(state.frameSize == nil)
        .help("Take Screenshot")

        Button(action: onRecord) {
            HStack(spacing: 6) {
                Image(systemName: "record.circle.fill")
                Text("Record")
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color.green, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(state.frameSize == nil)
        .opacity(state.frameSize == nil ? 0.5 : 1)
        .help("Start Recording")

        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .help("Close Preview")
    }

    @ViewBuilder
    private var recordingControls: some View {
        Circle()
            .fill(state.recordingStart == nil ? Color.secondary : Color.red)
            .frame(width: 10, height: 10)

        if let start = state.recordingStart {
            Text(start, style: .timer)
                .font(.system(size: 15, design: .monospaced).weight(.medium))
        } else {
            Text("Starting…")
                .font(.system(size: 15).weight(.medium))
                .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)

        // Stopping before the movie output has written its first frame fails
        // with "Cannot Record" — hold Stop until the file is actually rolling.
        Button(action: onStop) {
            Image(systemName: "stop.fill")
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color.red, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(state.recordingStart == nil)
        .opacity(state.recordingStart == nil ? 0.5 : 1)
        .help(state.recordingStart == nil ? "Starting…" : "Stop Recording")
    }
}

/// Hosts an `AVCaptureVideoPreviewLayer` — the live device mirror.
private struct CaptureSessionPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
