import AppKit
import SwiftUI

/// A fullscreen borderless overlay that shows a dark scrim outside the recording area
/// with a dotted border around the recording region. Passes through all mouse events.
final class RecordingOverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver - 1
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    /// Show the recording overlay. `rect` is in SwiftUI view coordinates (top-left origin); nil = fullscreen border only.
    @discardableResult
    static func show(rect: CGRect?) -> RecordingOverlayWindow {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let window = RecordingOverlayWindow(screen: screen)

        let content = RecordingOverlayView(recordingRect: rect)
        window.contentView = NSHostingView(rootView: content)
        window.orderFront(nil)
        return window
    }

    func dismiss() {
        orderOut(nil)
    }
}

// MARK: - Overlay View

private struct RecordingOverlayView: View {
    // recordingRect is in SwiftUI view coordinates (top-left origin), nil = fullscreen
    let recordingRect: CGRect?

    var body: some View {
        Canvas { context, size in
            if let rect = recordingRect {
                // Dark scrim outside recording area, transparent inside
                let outer = Path(CGRect(origin: .zero, size: size))
                var scrimPath = outer
                scrimPath.addPath(Path(rect))
                context.fill(scrimPath, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))

                // Dotted border drawn entirely outside the recording area
                let borderRect = rect.insetBy(dx: -2.5, dy: -2.5)
                context.stroke(
                    Path(borderRect),
                    with: .color(Color.accentColor),
                    style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
                )
            } else {
                // Fullscreen: dotted border around entire screen edge
                let inset = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
                context.stroke(
                    Path(inset),
                    with: .color(Color.accentColor),
                    style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
                )
            }
        }
        .allowsHitTesting(false)
    }
}
