import AppKit
import QuartzCore
import SwiftUI

/// A single recorded click: when it happened and where, in the captured video's
/// coordinate space. Position is normalized (0…1) with a top-left origin so it maps
/// cleanly onto the video regardless of resolution or crop.
struct RecordedClick: Equatable {
    var time: Double        // seconds from recording start
    var position: CGPoint   // normalized (0…1), top-left origin
}

/// Records mouse-click positions and timestamps *during* a recording, without drawing
/// anything on screen. The ripples themselves are rendered later, non-destructively,
/// in the video editor (preview + export) — so nothing is baked into the raw capture.
@MainActor
final class ClickRecorder {
    private var monitor: Any?
    private var region: CGRect = .zero   // captured region in global (bottom-left origin) coords
    /// Set when the video capture actually begins; click times are measured from here
    /// so they line up with the recorded video's timeline (not the slightly-earlier
    /// moment the monitor was installed).
    private var zeroTime: CFTimeInterval?
    private var rawClicks: [(time: CFTimeInterval, position: CGPoint)] = []

    /// Recorded clicks, times relative to capture start. Normalized (0-1), top-left.
    var clicks: [RecordedClick] {
        let zero = zeroTime ?? rawClicks.first?.time ?? 0
        return rawClicks.map { RecordedClick(time: max(0, $0.time - zero), position: $0.position) }
    }

    /// Begin watching clicks that land within `region` (global screen coordinates,
    /// bottom-left origin — the area that maps to the video frame).
    func start(region: CGRect) {
        stop()
        self.region = region
        self.rawClicks = []
        self.zeroTime = nil

        // Global monitor: clicks land in whatever app the user is driving.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.record(NSEvent.mouseLocation) }
        }
    }

    /// Anchor the timeline to the moment video capture actually started.
    func markCaptureStarted() {
        zeroTime = CACurrentMediaTime()
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func record(_ global: CGPoint) {
        guard region.width > 0, region.height > 0, region.contains(global) else { return }
        let nx = (global.x - region.minX) / region.width
        let ny = (region.maxY - global.y) / region.height  // flip to top-left origin
        rawClicks.append((time: CACurrentMediaTime(), position: CGPoint(x: nx, y: ny)))
    }
}

// MARK: - Ripple style (shared by editor preview and export baking)

enum ClickRippleStyle {
    /// How long a single ripple animates, in seconds.
    static let duration: Double = 0.35
    static let color = Color(red: 1.0, green: 0.82, blue: 0.0)
    static var cgColor: CGColor { CGColor(red: 1.0, green: 0.82, blue: 0.0, alpha: 1) }
}
