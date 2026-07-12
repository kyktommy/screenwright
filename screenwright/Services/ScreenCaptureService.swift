import ScreenCaptureKit
import AppKit

enum CaptureError: LocalizedError {
    case noDisplay
    case permissionDenied
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay: "No display found to capture."
        case .permissionDenied: "Screen recording permission is required. Enable it in System Settings → Privacy & Security."
        case .captureFailed(let reason): "Capture failed: \(reason)"
        }
    }
}

actor ScreenCaptureService {
    // MARK: - Screenshot

    func captureFullscreen() async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }

        let filter = Self.filterExcludingApp(display: display, content: content)
        let config = SCStreamConfiguration()
        config.width = display.width * 2
        config.height = display.height * 2
        config.scalesToFit = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    func captureWindowThumbnail(_ window: SCWindow) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        // Thumbnail size: 320px wide
        let scale = 320.0 / window.frame.width
        config.width = 320
        config.height = max(1, Int(window.frame.height * scale))
        config.scalesToFit = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    func captureWindow(_ window: SCWindow) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width) * 2
        config.height = Int(window.frame.height) * 2
        config.scalesToFit = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    func captureDisplay(_ displayID: CGDirectDisplayID) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID })
                ?? content.displays.first else { throw CaptureError.noDisplay }

        let filter = Self.filterExcludingApp(display: display, content: content)
        let config = SCStreamConfiguration()
        config.width = display.width * 2
        config.height = display.height * 2
        config.scalesToFit = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Create a content filter that excludes the entire app (all windows, including the
    /// selection scrim overlay and HUD) so they don't get baked into the screenshot.
    private static func filterExcludingApp(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        if let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) {
            return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        }
        return SCContentFilter(display: display, excludingWindows: [])
    }

    func captureArea(_ rect: CGRect, displayID: CGDirectDisplayID) async throws -> CGImage {
        // Capture the correct display then crop to the selected rect
        let fullImage = try await captureDisplay(displayID)
        let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) ?? NSScreen.main
        let scaleX = CGFloat(fullImage.width) / CGFloat(screen?.frame.width ?? CGFloat(fullImage.width))
        let scaleY = CGFloat(fullImage.height) / CGFloat(screen?.frame.height ?? CGFloat(fullImage.height))
        // SwiftUI top-left → CGImage top-left (same origin, just scaled)
        let cropRect = CGRect(
            x: rect.minX * scaleX,
            y: rect.minY * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
        guard let cropped = fullImage.cropping(to: cropRect) else {
            throw CaptureError.captureFailed("Failed to crop image to selected area")
        }
        return cropped
    }

    // MARK: - Display enumeration

    func fetchDisplays() async throws -> [DisplayInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.map { display in
            let screen = NSScreen.screens.first(where: { $0.displayID == display.displayID })
            let name = screen?.localizedName ?? "Display \(display.displayID)"
            let isMain = CGDisplayIsMain(display.displayID) != 0
            return DisplayInfo(id: display.displayID, scDisplay: display, name: name, isMain: isMain, width: display.width, height: display.height)
        }
    }

    func captureDisplayThumbnail(_ display: SCDisplay) async throws -> CGImage {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = 320.0 / CGFloat(display.width)
        config.width = 320
        config.height = max(1, Int(CGFloat(display.height) * scale))
        config.scalesToFit = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    // MARK: - Application capture

    /// Screenshot of every on-screen window of one application, composited on the
    /// display hosting most of them and cropped tight around the windows.
    func captureApplication(_ app: SCRunningApplication) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = Self.onScreenWindows(of: app, in: content)
        guard let display = Self.displayHostingMostArea(of: windows, in: content) else {
            throw CaptureError.captureFailed("\(app.applicationName) has no visible windows to capture.")
        }

        // Include the app's document windows only — an app-level filter would
        // also render its status-item and menu-bar windows at the display top.
        let filter = SCContentFilter(display: display, including: windows)
        let config = SCStreamConfiguration()
        config.width = display.width * 2
        config.height = display.height * 2
        config.scalesToFit = false
        config.ignoreShadowsDisplay = true
        // .clear is a singleton — backgroundColor is unowned(unsafe), so a
        // freshly created CGColor here would dangle before the capture reads it.
        config.backgroundColor = .clear
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        // Crop from the rendered pixels, not the SCWindow frames — frame-based
        // math mis-mapped coordinate spaces and cropped off window tops. Only
        // the included windows are drawn on a clear background, so the alpha
        // bounding box is exactly the app.
        guard let bounds = Self.opaqueBounds(of: image) else { return image }
        let padded = bounds
            .insetBy(dx: -Self.appCropPadding, dy: -Self.appCropPadding)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: padded) else { return image }
        return cropped
    }

    /// Transparent breathing room around the app crop — 16pt at the 2× capture scale.
    private static let appCropPadding: CGFloat = 32

    /// Bounding box (image coordinates, top-left origin) of all pixels with
    /// non-zero alpha, or nil if the image is fully transparent or unreadable.
    private static func opaqueBounds(of image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = ctx.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ row: Int) -> UInt8 { pixels[row + x * 4 + 3] }

        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            guard let first = (0..<width).first(where: { alpha($0, row) != 0 }) else { continue }
            let last: Int = (first..<width).last(where: { alpha($0, row) != 0 }) ?? first
            minX = min(minX, first)
            maxX = max(maxX, last)
            if minY == height { minY = y }
            maxY = y
        }
        guard maxY >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Running applications with at least one capturable on-screen window,
    /// excluding this app and system UI processes.
    func fetchCapturableApplications() async throws -> [AppCaptureInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownBundleID = Bundle.main.bundleIdentifier ?? ""
        var byPID: [pid_t: (app: SCRunningApplication, count: Int)] = [:]
        for window in content.windows {
            guard window.isOnScreen, window.windowLayer == 0,
                  let app = window.owningApplication,
                  !app.applicationName.isEmpty,
                  app.bundleIdentifier != ownBundleID,
                  !Self.isSystemProcess(app.bundleIdentifier) else { continue }
            byPID[app.processID, default: (app, 0)].count += 1
        }
        return byPID.values
            .map { AppCaptureInfo(scApp: $0.app, name: $0.app.applicationName, windowCount: $0.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func onScreenWindows(of app: SCRunningApplication, in content: SCShareableContent) -> [SCWindow] {
        content.windows.filter {
            $0.owningApplication?.processID == app.processID && $0.isOnScreen && $0.windowLayer == 0
        }
    }

    /// The display containing the largest total area of the given windows.
    static func displayHostingMostArea(of windows: [SCWindow], in content: SCShareableContent) -> SCDisplay? {
        guard !windows.isEmpty else { return nil }
        func area(on display: SCDisplay) -> CGFloat {
            windows.reduce(0) { sum, window in
                let overlap = window.frame.intersection(display.frame)
                return sum + (overlap.isEmpty ? 0 : overlap.width * overlap.height)
            }
        }
        return content.displays.max { area(on: $0) < area(on: $1) }
    }

    // MARK: - Window enumeration

    func fetchOpenWindows() async throws -> [WindowInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows.compactMap { window in
            guard window.isOnScreen,
                  window.windowLayer == 0,
                  let title = window.title, !title.isEmpty,
                  let app = window.owningApplication,
                  !Self.isSystemProcess(app.bundleIdentifier) else { return nil }
            return WindowInfo(
                scWindow: window,
                title: title,
                appName: app.applicationName,
                windowID: window.windowID
            )
        }
    }

    private static func isSystemProcess(_ bundleID: String?) -> Bool {
        guard let id = bundleID else { return false }
        let systemPrefixes = ["com.apple.dock", "com.apple.WindowManager",
                              "com.apple.SystemUIServer", "com.apple.controlcenter",
                              "com.apple.notificationcenterui", "com.apple.Spotlight",
                              "com.apple.loginwindow", "com.apple.finder"]
        return systemPrefixes.contains(id)
    }
}

struct DisplayInfo: Identifiable {
    let id: CGDirectDisplayID
    let scDisplay: SCDisplay
    let name: String
    let isMain: Bool
    let width: Int
    let height: Int
}

// Sendable wrapper for a capturable application (safe to pass across actor boundaries)
struct AppCaptureInfo: Identifiable, Sendable {
    var id: pid_t { scApp.processID }
    let scApp: SCRunningApplication
    let name: String
    let windowCount: Int
}

// Sendable wrapper for window info (safe to pass across actor boundaries)
struct WindowInfo: Identifiable, Sendable {
    let id: CGWindowID
    let scWindow: SCWindow
    let title: String
    let appName: String
    let windowID: CGWindowID

    init(scWindow: SCWindow, title: String, appName: String, windowID: CGWindowID) {
        self.id = windowID
        self.scWindow = scWindow
        self.title = title
        self.appName = appName
        self.windowID = windowID
    }

    // Use captureWindowThumbnail(_:) from ScreenCaptureService for async thumbnail loading
}
