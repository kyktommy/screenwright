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
