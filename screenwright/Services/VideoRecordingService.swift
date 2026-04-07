import ScreenCaptureKit
import AVFoundation
import AppKit

@MainActor
final class VideoRecordingService: NSObject {
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private(set) var outputURL: URL?

    var onStarted: (() -> Void)?
    var onFinished: ((URL?) -> Void)?
    var onError: ((Error) -> Void)?

    // Read user defaults for recording settings
    private var fps: Int { UserDefaults.standard.integer(forKey: "videoDefaultFPS").clamped(to: 1...120, fallback: 30) }
    private var codec: AVVideoCodecType {
        UserDefaults.standard.string(forKey: "videoDefaultCodec") == "hevc" ? .hevc : .h264
    }
    private var showCursor: Bool {
        let val = UserDefaults.standard.object(forKey: "videoShowCursor")
        return (val as? Bool) ?? true
    }

    func startFullscreenRecording() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let filter = Self.filterExcludingApp(display: display, content: content)
        try await startRecording(filter: filter, size: CGSize(width: display.width, height: display.height))
    }

    func startDisplayRecording(displayID: CGDirectDisplayID) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID })
                ?? content.displays.first else { throw CaptureError.noDisplay }
        let filter = Self.filterExcludingApp(display: display, content: content)
        try await startRecording(filter: filter, size: CGSize(width: display.width, height: display.height))
    }

    func startWindowRecording(_ window: SCWindow) async throws {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        try await startRecording(filter: filter, size: window.frame.size)
    }

    func startAreaRecording(rect: CGRect, displayID: CGDirectDisplayID) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID })
                ?? content.displays.first else { throw CaptureError.noDisplay }

        let filter = Self.filterExcludingApp(display: display, content: content)

        // The incoming rect is in SwiftUI local coordinates (top-left origin)
        // within the AreaSelectionWindow, which fills the target screen.
        //
        // SCStreamConfiguration.sourceRect is in the display's native-pixel
        // coordinate space with top-left origin.
        let scaleFactor = CGFloat(display.width) / display.frame.width
        let sourceRect = CGRect(
            x: rect.minX * scaleFactor,
            y: rect.minY * scaleFactor,
            width: rect.width * scaleFactor,
            height: rect.height * scaleFactor
        )

        // Video encoders require even dimensions
        let outputWidth = Int(rect.width * scaleFactor) & ~1
        let outputHeight = Int(rect.height * scaleFactor) & ~1

        try await startRecording(
            filter: filter,
            size: CGSize(width: outputWidth, height: outputHeight),
            sourceRect: sourceRect
        )
    }

    private func startRecording(filter: SCContentFilter, size: CGSize, sourceRect: CGRect? = nil) async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")

        let streamConfig = SCStreamConfiguration()
        if let sourceRect {
            streamConfig.sourceRect = sourceRect
            streamConfig.width = Int(size.width)
            streamConfig.height = Int(size.height)
        } else {
            streamConfig.width = Int(size.width) * 2
            streamConfig.height = Int(size.height) * 2
        }
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        streamConfig.queueDepth = 5
        streamConfig.showsCursor = showCursor

        // Use sRGB color space for accurate, non-washed-out colors
        streamConfig.colorSpaceName = CGColorSpace.sRGB

        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = tempURL
        recordingConfig.videoCodecType = codec
        recordingConfig.outputFileType = .mov

        let output = SCRecordingOutput(configuration: recordingConfig, delegate: self)
        recordingOutput = output
        outputURL = tempURL

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: nil)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        self.stream = stream
    }

    func stopRecording() async throws {
        guard let stream else { return }
        try await stream.stopCapture()
        self.stream = nil
    }

    /// Create a content filter that excludes the entire app (all windows, including overlays and HUD).
    private static func filterExcludingApp(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        if let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) {
            return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        }
        return SCContentFilter(display: display, excludingWindows: [])
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>, fallback: Int) -> Int {
        self == 0 ? fallback : Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

extension VideoRecordingService: SCRecordingOutputDelegate {
    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.onStarted?() }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.onFinished?(self.outputURL) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in self.onError?(error) }
    }
}
