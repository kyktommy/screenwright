import AVFoundation
import CoreMediaIO
import CoreImage

/// iPhone / iPad screen capture over a USB cable — the same path QuickTime uses.
/// A plugged-in, unlocked, trusted device shows up as a `.muxed` external
/// `AVCaptureDevice` once CoreMediaIO is told to expose screen-capture devices.
///
/// One session per preview: the frame output always runs (screenshots, frame
/// size), the movie output records on demand. Both work at the device's own
/// pixel resolution — never the Mac display's.
final class DeviceCaptureService: NSObject {
    let session = AVCaptureSession()
    private let frameOutput = AVCaptureVideoDataOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let frameQueue = DispatchQueue(label: "screenwright.device-frames")
    nonisolated private let latestFrame = FrameBox()

    /// Set by `close()` — a close can land while `start()` is still awaiting
    /// permission or the device, and must not leave the session running.
    private var isClosed = false
    /// Set once the movie output confirms it is writing; a stop that lands earlier
    /// fails with "Cannot Record", which is a cancel, not a failure.
    private var recordingStarted = false
    private var stopRequested = false

    /// Fires on the first frame and whenever the frame size changes (device rotated).
    var onFrameSize: ((CGSize) -> Void)?
    var onRecordingStarted: (() -> Void)?
    /// The finished movie, or nil if the recording produced nothing usable.
    var onRecordingFinished: ((URL?) -> Void)?
    var onError: ((Error) -> Void)?

    var isRecording: Bool { movieOutput.isRecording }

    // MARK: - Discovery

    /// Idempotent. Devices appear asynchronously after this (`wasConnectedNotification`).
    static func enableScreenCaptureDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
                                  UInt32(MemoryLayout<UInt32>.size), &allow)
    }

    static func connectedDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
    }

    // MARK: - Session

    func start(device: AVCaptureDevice) async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw CaptureError.captureFailed("Camera access is off for Screenwright. Turn it on in System Settings → Privacy & Security → Camera — macOS treats a connected iPhone/iPad screen as a camera.")
        }
        guard !isClosed else { return }

        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw CaptureError.captureFailed("\(device.localizedName) is busy. Close QuickTime or other apps using it, then try again.")
        }
        session.addInput(input)
        // After addInput: the session's default preset may pick a scaled-down
        // format; choosing one explicitly switches it to `.inputPriority`.
        Self.useLargestFormat(of: device)

        frameOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        frameOutput.setSampleBufferDelegate(self, queue: frameQueue)
        if session.canAddOutput(frameOutput) { session.addOutput(frameOutput) }
        if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
        session.commitConfiguration()

        // `startRunning` blocks until the device answers — keep it off the main thread.
        let session = session
        await Task.detached { session.startRunning() }.value
        if isClosed { stopSession() }
    }

    func startRecording() {
        guard session.isRunning, !movieOutput.isRecording else { return }
        recordingStarted = false
        stopRequested = false
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
        movieOutput.startRecording(to: url, recordingDelegate: self)
    }

    func stopRecording() {
        stopRequested = true
        movieOutput.stopRecording()
    }

    /// Ends the session. Stop a running recording first — closing mid-recording
    /// drops the file.
    func close() {
        isClosed = true
        stopSession()
    }

    /// The most recent frame at full device resolution, or nil before the first frame.
    func grabFrame() -> CGImage? {
        guard let buffer = latestFrame.value else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(image, from: image.extent)
    }

    private func stopSession() {
        let session = session
        Task.detached { session.stopRunning() }
    }

    private static func useLargestFormat(of device: AVCaptureDevice) {
        func pixels(_ format: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return d.width * d.height
        }
        guard let largest = device.formats.max(by: { pixels($0) < pixels($1) }),
              (try? device.lockForConfiguration()) != nil else { return }
        device.activeFormat = largest
        device.unlockForConfiguration()
    }
}

extension DeviceCaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let previous = latestFrame.swap(buffer)
        let previousSize = previous.map { CGSize(width: CVPixelBufferGetWidth($0), height: CVPixelBufferGetHeight($0)) }
        guard previousSize != size else { return }
        Task { @MainActor in self.onFrameSize?(size) }
    }
}

extension DeviceCaptureService: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        Task { @MainActor in
            self.recordingStarted = true
            self.onRecordingStarted?()
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        // AVFoundation reports some clean finishes (e.g. device unplugged) as errors
        // with this flag set — the file is still complete.
        let finishedCleanly = error == nil
            || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        Task { @MainActor in
            if finishedCleanly {
                self.onRecordingFinished?(outputFileURL)
            } else {
                self.onRecordingFinished?(nil)
                if let error, self.recordingStarted || !self.stopRequested { self.onError?(error) }
            }
        }
    }
}

/// Latest-frame slot written on the capture queue, read on main for screenshots.
private final class FrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?

    nonisolated var value: CVPixelBuffer? { lock.withLock { buffer } }

    /// Stores the new frame, returns the one it replaced.
    nonisolated func swap(_ new: CVPixelBuffer) -> CVPixelBuffer? {
        lock.withLock {
            let old = buffer
            buffer = new
            return old
        }
    }
}
