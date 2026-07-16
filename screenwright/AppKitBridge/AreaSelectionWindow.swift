import AppKit
import SwiftUI
import Observation

/// Represents a selected area with its associated display.
struct AreaSelection {
    let rect: CGRect          // In screen-local coordinates (top-left origin, relative to the target display)
    let displayID: CGDirectDisplayID
}

/// Shared state across all area selection windows so drag on one screen is visible on all.
@Observable
final class AreaSelectionState {
    var selectionStart: CGPoint? = nil   // Global screen coordinates (top-left origin)
    var selectionEnd: CGPoint? = nil
    var isDragging = false

    var globalRect: CGRect? {
        guard let start = selectionStart, let end = selectionEnd else { return nil }
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        return rect.width > 4 && rect.height > 4 ? rect : nil
    }

    var hasValidSelection: Bool {
        guard let rect = globalRect else { return false }
        return rect.width > 32 && rect.height > 32
    }
}

final class AreaSelectionWindow: NSPanel {
    private var onCancel: (() -> Void)?

    /// Currently-displayed selection overlays. Only one selection session may exist at a time.
    private static var activeWindows: [AreaSelectionWindow] = []

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
            orderOut(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    /// Tear down any selection overlays from a previous session so scrims never stack.
    static func dismissActive() {
        for w in activeWindows { w.orderOut(nil) }
        activeWindows.removeAll()
    }

    /// Show area selection overlays on ALL screens with shared state.
    @discardableResult
    static func show(
        onConfirm: @escaping (AreaSelection) -> Void,
        onCancel: @escaping () -> Void
    ) -> [AreaSelectionWindow] {
        // Exit any previous selection session before entering a new one.
        dismissActive()

        var windows: [AreaSelectionWindow] = []
        let sharedState = AreaSelectionState()

        // Snapshot screen info
        let screenInfos: [(frame: CGRect, displayID: CGDirectDisplayID)] = NSScreen.screens.map {
            (frame: $0.frame, displayID: $0.displayID)
        }

        // Compute global top-left coordinate system:
        // AppKit uses bottom-left origin. We convert to top-left for SwiftUI consistency.
        let unionFrame = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        let globalTop = unionFrame.maxY

        for screen in NSScreen.screens {
            let window = AreaSelectionWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = .screenSaver
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.isFloatingPanel = true
            window.becomesKeyOnlyIfNeeded = false
            window.acceptsMouseMovedEvents = true
            // NSPanel defaults hidesOnDeactivate to true. Closing the menu-bar
            // popover can deactivate the app a beat after show(), which would
            // silently hide the overlay — the "Area does nothing" bug.
            window.hidesOnDeactivate = false
            window.onCancel = {
                dismissActive()
                onCancel()
            }
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            // This screen's origin in our global top-left coordinate system
            let screenOriginX = screen.frame.minX
            let screenOriginY = globalTop - screen.frame.maxY
            let screenSize = screen.frame.size

            let content = AreaSelectionScreenView(
                sharedState: sharedState,
                screenOriginX: screenOriginX,
                screenOriginY: screenOriginY,
                screenWidth: screenSize.width,
                screenHeight: screenSize.height,
                onConfirm: {
                    dismissActive()
                    guard let globalRect = sharedState.globalRect, sharedState.hasValidSelection else { return }

                    // Find which screen contains the center of the selection
                    let centerGlobal = CGPoint(x: globalRect.midX, y: globalRect.midY)
                    // Convert center back to AppKit coords to match screen.frame
                    let centerAppKit = CGPoint(x: centerGlobal.x, y: globalTop - centerGlobal.y)

                    let target = screenInfos.first(where: { $0.frame.contains(centerAppKit) })
                        ?? screenInfos.first!

                    // Convert globalRect to screen-local top-left coords
                    let targetOriginY = globalTop - target.frame.maxY
                    let localRect = CGRect(
                        x: globalRect.minX - target.frame.minX,
                        y: globalRect.minY - targetOriginY,
                        width: globalRect.width,
                        height: globalRect.height
                    )

                    onConfirm(AreaSelection(rect: localRect, displayID: target.displayID))
                },
                onCancel: {
                    dismissActive()
                    onCancel()
                }
            )
            let hostingView = FirstMouseHostingView(rootView: content)
            window.contentView = hostingView
            window.orderFront(nil)
            windows.append(window)
        }

        activeWindows = windows
        // The menu-bar popover path may leave the app (about to be) inactive;
        // without activation the panels can't become key, so Esc wouldn't work.
        NSApp.activate(ignoringOtherApps: true)
        // Key the overlay under the pointer, *after* activating — activation
        // re-keys the app's previous key window (launcher/editor), which pulls
        // focus to that window's screen instead of the one the user invoked
        // capture from (e.g. via the menu-bar item on another display).
        let mouse = NSEvent.mouseLocation
        let keyTarget = windows.first { $0.frame.contains(mouse) } ?? windows.first
        keyTarget?.makeKey()
        return windows
    }
}

// MARK: - Per-screen view that shares state

struct AreaSelectionScreenView: View {
    @Bindable var sharedState: AreaSelectionState
    let screenOriginX: CGFloat
    let screenOriginY: CGFloat
    let screenWidth: CGFloat
    let screenHeight: CGFloat
    let onConfirm: () -> Void
    let onCancel: () -> Void

    /// Convert a global rect to this screen's local view coordinates
    private func localRect(from global: CGRect) -> CGRect {
        CGRect(
            x: global.minX - screenOriginX,
            y: global.minY - screenOriginY,
            width: global.width,
            height: global.height
        )
    }

    var body: some View {
        ZStack {
            // Dark scrim
            Color.black.opacity(0.45)

            // Transparent cutout if selection overlaps this screen
            if let global = sharedState.globalRect {
                let local = localRect(from: global)
                let screenBounds = CGRect(x: 0, y: 0, width: screenWidth, height: screenHeight)
                let clipped = local.intersection(screenBounds)

                if !clipped.isEmpty {
                    Rectangle()
                        .fill(.black)
                        .frame(width: clipped.width, height: clipped.height)
                        .position(x: clipped.midX, y: clipped.midY)
                        .blendMode(.destinationOut)
                        .allowsHitTesting(false)

                    Rectangle()
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                        .frame(width: clipped.width, height: clipped.height)
                        .position(x: clipped.midX, y: clipped.midY)
                        .allowsHitTesting(false)
                }

                // Dimension label (show only on the screen where selection center is)
                if global.width > 80 {
                    let centerLocal = CGPoint(x: global.midX - screenOriginX, y: global.midY - screenOriginY)
                    if centerLocal.x >= 0 && centerLocal.x <= screenWidth
                        && centerLocal.y >= 0 && centerLocal.y <= screenHeight {
                        Text("\(Int(global.width)) × \(Int(global.height))")
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .glassEffect(.regular, in: .capsule)
                            .position(x: local.midX, y: local.maxY + 28)
                            .allowsHitTesting(false)
                    }
                }
            }

            // Hint label
            VStack {
                Spacer()
                Text(sharedState.isDragging ? "Release to capture" : "Drag to select  ·  Esc to cancel")
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .animation(.easeOut(duration: 0.15), value: sharedState.isDragging)
                    .padding(.bottom, 40)
            }
            .allowsHitTesting(false)
        }
        .compositingGroup()
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .local)
                .onChanged { value in
                    if !sharedState.isDragging {
                        sharedState.isDragging = true
                        sharedState.selectionStart = globalPoint(from: value.startLocation)
                    }
                    sharedState.selectionEnd = globalPoint(from: value.location)
                }
                .onEnded { _ in
                    sharedState.isDragging = false
                    if sharedState.hasValidSelection {
                        onConfirm()
                    }
                }
        )
        .onKeyPress(.escape) {
            onCancel()
            return .handled
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { inside in
            if inside { NSCursor.crosshair.push() } else { NSCursor.pop() }
        }
    }

    /// Convert view-local point to global top-left coordinates
    private func globalPoint(from local: CGPoint) -> CGPoint {
        CGPoint(x: local.x + screenOriginX, y: local.y + screenOriginY)
    }
}

// MARK: - Hosting view that accepts first mouse

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - NSScreen displayID helper

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? CGMainDisplayID()
    }
}
