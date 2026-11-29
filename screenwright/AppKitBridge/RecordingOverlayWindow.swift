import AppKit
import SwiftUI

/// A fullscreen borderless overlay that shows a dark scrim outside the recording area
/// with a dotted border around the recording region. Click-through everywhere, except
/// the area's grips while the session is armed — those resize or move the rect before Start.
final class RecordingOverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Tighter than the selection overlay's 20pt: this band also blocks clicks into
    /// the content the user is setting up just inside the border.
    fileprivate static let handleHit: CGFloat = 12

    /// Radius of the move grip parked at the area's centre.
    fileprivate static let moveGripRadius: CGFloat = 16

    /// What a press at `p` grabs on an armed area, if anything.
    fileprivate enum Grab {
        case resize(AreaHandle)
        case move
    }

    fileprivate static func grab(at p: CGPoint, in rect: CGRect) -> Grab? {
        if let handle = AreaHandle.hit(at: p, in: rect, tolerance: handleHit) { return .resize(handle) }
        // A dedicated grip, not the whole interior: the rest of the area stays
        // click-through so the content being recorded can still be set up.
        if hypot(p.x - rect.midX, p.y - rect.midY) < moveGripRadius + 4 { return .move }
        return nil
    }

    private var hoverTimer: Timer?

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

    /// Show the recording overlay for the session in `appState`. Its `recordingRect` is in
    /// SwiftUI view coordinates (top-left origin); nil = fullscreen border only.
    @discardableResult
    static func show(appState: AppState, screen: NSScreen) -> RecordingOverlayWindow {
        let window = RecordingOverlayWindow(screen: screen)

        let content = RecordingOverlayView(appState: appState)
        window.contentView = FirstMouseHostingView(rootView: content)
        window.orderFront(nil)
        window.trackHandles(appState: appState)
        return window
    }

    func dismiss() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        orderOut(nil)
    }

    /// Accept the mouse only while it sits on a grip of an armed area. A window can't
    /// be click-through per-region, and a click-through window gets no mouse-moved
    /// events to react to, so poll the pointer — only while armed; the timer ends
    /// itself (and restores full click-through) the moment the phase moves on.
    private func trackHandles(appState: AppState) {
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, appState.recordingState?.phase == .armed,
                      let rect = appState.recordingState?.recordingRect else {
                    self?.ignoresMouseEvents = true
                    timer.invalidate()
                    return
                }
                // Never flip mid-drag — the pointer outruns the grip it's holding.
                guard NSEvent.pressedMouseButtons == 0 else { return }
                let mouse = NSEvent.mouseLocation
                let point = CGPoint(x: mouse.x - self.frame.minX, y: self.frame.maxY - mouse.y)
                let grab = Self.grab(at: point, in: rect)
                self.ignoresMouseEvents = grab == nil
                switch grab {
                case .resize(let handle): handle.cursor.set()
                case .move: NSCursor.openHand.set()
                case nil: break
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }
}

// MARK: - Overlay View

private struct RecordingOverlayView: View {
    let appState: AppState

    /// The grip being dragged and the rect it started from (delta-based, never snap-to-pointer).
    @State private var drag: (grab: RecordingOverlayWindow.Grab, start: CGRect)?

    /// Matches the selection overlay's floor, so the area stays a valid capture size.
    private let minSize: CGFloat = 48

    /// The overlay fills its screen, so this is the clamp for a resize or move.
    @State private var canvasSize: CGSize = .zero

    var body: some View {
        // recordingRect is in SwiftUI view coordinates (top-left origin), nil = fullscreen
        let recordingRect = appState.recordingState?.recordingRect
        let isArmed = appState.recordingState?.phase == .armed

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

                // Grips — only while the area can still be adjusted. Centred on the
                // border (outside the area), so they never land in the recording.
                if isArmed {
                    for handle in AreaHandle.allCases {
                        let p = handle.point(in: borderRect)
                        let isVertical = (handle == .left || handle == .right)
                        let gripSize = handle.isCorner
                            ? CGSize(width: 10, height: 10)
                            : CGSize(width: isVertical ? 4 : 24, height: isVertical ? 24 : 4)
                        let grip = CGRect(x: p.x - gripSize.width / 2, y: p.y - gripSize.height / 2,
                                          width: gripSize.width, height: gripSize.height)
                        context.fill(
                            Path(roundedRect: grip, cornerRadius: handle.isCorner ? 5 : 2),
                            with: .color(.white)
                        )
                    }

                    // Move grip at the centre. Gone once the countdown starts, so it
                    // never lands in the recording.
                    let radius = RecordingOverlayWindow.moveGripRadius
                    let centre = CGPoint(x: rect.midX, y: rect.midY)
                    context.fill(
                        Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                               width: radius * 2, height: radius * 2)),
                        with: .color(.black.opacity(0.55))
                    )
                    var glyph = context.resolve(Image(systemName: "arrow.up.and.down.and.arrow.left.and.right"))
                    glyph.shading = .color(.white)
                    context.draw(glyph, at: centre)
                }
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
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
        // The window only takes the mouse while it's on a grip (see `trackHandles`),
        // so this gesture never sees clicks meant for the apps underneath.
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard isArmed, let rect = recordingRect else { return }
                    if drag == nil,
                       let grab = RecordingOverlayWindow.grab(at: value.startLocation, in: rect) {
                        drag = (grab, rect)
                    }
                    guard let drag else { return }
                    let start = drag.start
                    switch drag.grab {
                    case .resize(let handle):
                        let resized = handle.resize(start,
                                                    dx: value.translation.width,
                                                    dy: value.translation.height,
                                                    minSize: minSize)
                        appState.recordingState?.recordingRect =
                            resized.intersection(CGRect(origin: .zero, size: canvasSize))
                    case .move:
                        var moved = start
                        moved.origin.x = min(max(0, start.minX + value.translation.width), canvasSize.width - start.width)
                        moved.origin.y = min(max(0, start.minY + value.translation.height), canvasSize.height - start.height)
                        appState.recordingState?.recordingRect = moved
                    }
                }
                .onEnded { _ in drag = nil }
        )
    }
}
