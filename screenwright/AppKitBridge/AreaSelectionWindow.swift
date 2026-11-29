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
    /// A selection is on screen awaiting confirmation (restored, or adjusted by its handles)
    /// rather than being drawn right now. Adjusting never auto-commits; Return does.
    var isPending = false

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

    /// Replace the selection with an explicit rect (used by restore and by handle drags).
    func setGlobalRect(_ rect: CGRect) {
        selectionStart = CGPoint(x: rect.minX, y: rect.minY)
        selectionEnd = CGPoint(x: rect.maxX, y: rect.maxY)
    }
}

/// Corner and edge grips on a pending selection.
enum AreaHandle: CaseIterable {
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight

    func point(in r: CGRect) -> CGPoint {
        switch self {
        case .topLeft:     return CGPoint(x: r.minX, y: r.minY)
        case .top:         return CGPoint(x: r.midX, y: r.minY)
        case .topRight:    return CGPoint(x: r.maxX, y: r.minY)
        case .left:        return CGPoint(x: r.minX, y: r.midY)
        case .right:       return CGPoint(x: r.maxX, y: r.midY)
        case .bottomLeft:  return CGPoint(x: r.minX, y: r.maxY)
        case .bottom:      return CGPoint(x: r.midX, y: r.maxY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        }
    }

    var isCorner: Bool {
        switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
        case .top, .bottom, .left, .right: return false
        }
    }

    var cursor: NSCursor {
        switch self {
        case .top, .bottom: return .resizeUpDown
        case .left, .right: return .resizeLeftRight
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return .crosshair
        }
    }

    /// The grip under `p`, if any. Shared by the selection overlay and the armed
    /// recording overlay so both stages grab the same way.
    static func hit(at p: CGPoint, in r: CGRect, tolerance: CGFloat) -> AreaHandle? {
        // Corners before edges, so the shared pixels resize two sides at once.
        for h in allCases where h.isCorner {
            let c = h.point(in: r)
            if hypot(p.x - c.x, p.y - c.y) < tolerance { return h }
        }
        for h in allCases where !h.isCorner {
            let c = h.point(in: r)
            let onEdge = (h == .top || h == .bottom)
                ? abs(p.y - c.y) < tolerance && p.x > r.minX + tolerance && p.x < r.maxX - tolerance
                : abs(p.x - c.x) < tolerance && p.y > r.minY + tolerance && p.y < r.maxY - tolerance
            if onEdge { return h }
        }
        return nil
    }

    /// Apply a drag translation to `start`, keeping the opposite edge(s) fixed.
    func resize(_ start: CGRect, dx: CGFloat, dy: CGFloat, minSize: CGFloat) -> CGRect {
        var r = start
        switch self {
        case .topLeft, .left, .bottomLeft:
            r.origin.x = min(start.maxX - minSize, start.minX + dx)
            r.size.width = start.maxX - r.origin.x
        case .topRight, .right, .bottomRight:
            r.size.width = max(minSize, start.width + dx)
        case .top, .bottom:
            break
        }
        switch self {
        case .topLeft, .top, .topRight:
            r.origin.y = min(start.maxY - minSize, start.minY + dy)
            r.size.height = start.maxY - r.origin.y
        case .bottomLeft, .bottom, .bottomRight:
            r.size.height = max(minSize, start.height + dy)
        case .left, .right:
            break
        }
        return r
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

    // MARK: - Last selection memory

    private static let lastRectKey = "lastAreaSelectionRect"

    /// Persist the confirmed selection (global top-left coords) so the next session can offer it again.
    private static func saveLastRect(_ rect: CGRect) {
        UserDefaults.standard.set(
            [rect.minX, rect.minY, rect.width, rect.height],
            forKey: lastRectKey
        )
    }

    /// The previous selection, but only if it still fits entirely on one of the current screens.
    /// (Capture is per-display, so a rect straddling a changed arrangement would map wrong.)
    private static func loadLastRect(fitting screenRects: [CGRect]) -> CGRect? {
        guard let v = UserDefaults.standard.array(forKey: lastRectKey) as? [CGFloat], v.count == 4 else { return nil }
        let rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
        guard rect.width > 32, rect.height > 32,
              screenRects.contains(where: { $0.contains(rect) }) else { return nil }
        return rect
    }

    /// A screen's frame in the overlays' global top-left coordinate system.
    private static func globalFrame(of screen: NSScreen) -> CGRect {
        let globalTop = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }.maxY
        return CGRect(x: screen.frame.minX, y: globalTop - screen.frame.maxY,
                      width: screen.frame.width, height: screen.frame.height)
    }

    /// The remembered selection, if it still fits one of the current screens. Video
    /// arms straight from this — its armed stage has grips of its own, so a second
    /// confirm step here would be redundant.
    static func lastSelection() -> AreaSelection? {
        let screens = NSScreen.screens.map { (frame: globalFrame(of: $0), displayID: $0.displayID) }
        guard let rect = loadLastRect(fitting: screens.map(\.frame)),
              let screen = screens.first(where: { $0.frame.contains(rect) }) else { return nil }
        return AreaSelection(rect: rect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY),
                             displayID: screen.displayID)
    }

    /// Remember a selection that was adjusted outside this overlay (the armed recording stage).
    static func remember(_ selection: AreaSelection) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == selection.displayID }) else { return }
        let frame = globalFrame(of: screen)
        saveLastRect(selection.rect.offsetBy(dx: frame.minX, dy: frame.minY))
    }

    /// Tear down any selection overlays from a previous session so scrims never stack.
    static func dismissActive() {
        for w in activeWindows { w.orderOut(nil) }
        activeWindows.removeAll()
    }

    /// Show area selection overlays on ALL screens with shared state.
    @discardableResult
    static func show(
        restoreLast: Bool = true,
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

        // Offer the previous selection, ready to confirm with Return.
        let globalScreenRects = screenInfos.map {
            CGRect(x: $0.frame.minX, y: globalTop - $0.frame.maxY,
                   width: $0.frame.width, height: $0.frame.height)
        }
        if restoreLast, let last = loadLastRect(fitting: globalScreenRects) {
            sharedState.setGlobalRect(last)
            sharedState.isPending = true
        }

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
                    saveLastRect(globalRect)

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
                },
                onPointerEnter: { [weak window] in
                    guard let window, !window.isKeyWindow else { return }
                    window.makeKey()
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
    /// Key this screen's panel when the pointer arrives — Return/Esc only reach the
    /// key window, and the pending selection may live on a screen the pointer didn't start on.
    var onPointerEnter: () -> Void = {}

    /// Convert a global rect to this screen's local view coordinates
    private func localRect(from global: CGRect) -> CGRect {
        CGRect(
            x: global.minX - screenOriginX,
            y: global.minY - screenOriginY,
            width: global.width,
            height: global.height
        )
    }

    /// Live drag bookkeeping. `dragStart` is the pre-drag rect for handle/move drags.
    @State private var dragMode: DragMode = .new
    @State private var dragStart: CGRect?

    private enum DragMode: Equatable {
        case new                 // drawing a fresh selection — commits on release
        case move                // sliding a pending selection
        case resize(AreaHandle)  // dragging one of its grips
    }

    private let handleHit: CGFloat = 20
    /// Comfortably above `hasValidSelection`'s 32pt floor — clamping to exactly 32
    /// would leave a rect that fails validation, so Return would silently do nothing.
    private let minSize: CGFloat = 48

    private var hintText: String {
        if sharedState.isDragging && dragMode == .new { return "Release to capture" }
        if sharedState.isPending { return "Drag the edges to adjust  ·  or drag a new area" }
        return "Drag to select  ·  Esc to cancel"
    }

    /// Show the Capture bar only while a selection is sitting there awaiting confirmation —
    /// not mid-drag, where it would chase the pointer.
    private var showControls: Bool { sharedState.isPending && !sharedState.isDragging }

    /// Only the screen holding the selection's centre draws its readout/controls,
    /// so a cross-screen rect doesn't stamp a copy on every display.
    private func isCentreOnThisScreen(_ global: CGRect) -> Bool {
        let c = CGPoint(x: global.midX - screenOriginX, y: global.midY - screenOriginY)
        return c.x >= 0 && c.x <= screenWidth && c.y >= 0 && c.y <= screenHeight
    }

    /// Confirm / cancel for a pending selection. Lives in an overlay *above* the drag
    /// gesture, not inside it — pressing a button with a few pixels of jitter would
    /// otherwise start a fresh selection and discard the very rect being confirmed.
    @ViewBuilder
    private var controlBar: some View {
        if showControls, let global = sharedState.globalRect, isCentreOnThisScreen(global) {
            let anchor = controlsAnchor(for: localRect(from: global))
            HStack(spacing: 8) {
                Text("\(Int(global.width)) × \(Int(global.height))")
                    .font(.system(.caption, design: .monospaced).weight(.medium))

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 22, height: 22)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")

                Button(action: onConfirm) {
                    Text("Capture")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(Color.accentColor, in: .capsule)
                }
                .buttonStyle(.plain)
                .help("Capture (Return)")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
            .position(x: anchor.x, y: anchor.y)
        }
    }

    /// Park the control bar under the selection, flipping above (or inside) when the
    /// selection hugs the bottom edge, and keeping it clear of the screen sides.
    /// A button the pointer can't reach is the same as no button.
    private func controlsAnchor(for r: CGRect) -> CGPoint {
        let barHalfWidth: CGFloat = 110
        let gap: CGFloat = 30
        let y: CGFloat
        if r.maxY + gap <= screenHeight - 12 {
            y = r.maxY + gap
        } else if r.minY - gap >= 12 {
            y = r.minY - gap
        } else {
            y = min(max(r.maxY - gap, 12), screenHeight - 12)
        }
        return CGPoint(
            x: min(max(r.midX, barHalfWidth), screenWidth - barHalfWidth),
            y: y
        )
    }

    /// This screen's bounds in global top-left coordinates — the clamp for adjustments,
    /// so a pending rect always stays on one capturable display.
    private var screenGlobalBounds: CGRect {
        CGRect(x: screenOriginX, y: screenOriginY, width: screenWidth, height: screenHeight)
    }

    /// What a drag starting at this global point should do.
    private func hitTest(_ p: CGPoint) -> DragMode {
        guard sharedState.isPending, let r = sharedState.globalRect else { return .new }
        if let h = AreaHandle.hit(at: p, in: r, tolerance: handleHit) { return .resize(h) }
        return r.contains(p) ? .move : .new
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

                // Grips — only on a pending selection, never while drawing a fresh one
                if sharedState.isPending {
                    ForEach(Array(AreaHandle.allCases.enumerated()), id: \.offset) { _, h in
                        let p = h.point(in: local)
                        if h.isCorner {
                            Circle()
                                .fill(.white)
                                .shadow(color: .black.opacity(0.4), radius: 2)
                                .frame(width: 10, height: 10)
                                .position(x: p.x, y: p.y)
                        } else {
                            let isVertical = (h == .left || h == .right)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(.white)
                                .shadow(color: .black.opacity(0.4), radius: 2)
                                .frame(width: isVertical ? 4 : 24, height: isVertical ? 24 : 4)
                                .position(x: p.x, y: p.y)
                        }
                    }
                    .allowsHitTesting(false)
                }

                // Readout + controls, on the screen holding the selection centre.
                // A pending selection gets a Capture button: the drag path commits on
                // release, but a restored one has no gesture left to commit on.
                if !showControls, global.width > 80, isCentreOnThisScreen(global) {
                    Text("\(Int(global.width)) × \(Int(global.height))")
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .glassEffect(.regular, in: .capsule)
                        .position(x: local.midX, y: local.maxY + 28)
                        .allowsHitTesting(false)
                }
            }

            // Hint label
            VStack {
                Spacer()
                Text(hintText)
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .animation(.easeOut(duration: 0.15), value: hintText)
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
                        dragMode = hitTest(globalPoint(from: value.startLocation))
                        dragStart = sharedState.globalRect
                        if dragMode == .new {
                            sharedState.isPending = false
                            sharedState.selectionStart = globalPoint(from: value.startLocation)
                        }
                    }

                    switch dragMode {
                    case .new:
                        sharedState.selectionEnd = globalPoint(from: value.location)
                    case .move:
                        guard let start = dragStart else { return }
                        var r = start
                        let b = screenGlobalBounds
                        r.origin.x = min(max(b.minX, start.minX + value.translation.width), b.maxX - start.width)
                        r.origin.y = min(max(b.minY, start.minY + value.translation.height), b.maxY - start.height)
                        sharedState.setGlobalRect(r)
                    case .resize(let handle):
                        guard let start = dragStart else { return }
                        let r = handle.resize(start,
                                              dx: value.translation.width,
                                              dy: value.translation.height,
                                              minSize: minSize)
                        sharedState.setGlobalRect(r.intersection(screenGlobalBounds))
                    }
                }
                .onEnded { _ in
                    sharedState.isDragging = false
                    dragStart = nil
                    guard sharedState.hasValidSelection else { return }
                    // Drawing commits on release; adjusting an existing selection
                    // stays pending so it can be nudged more than once.
                    if dragMode == .new {
                        onConfirm()
                    } else {
                        sharedState.isPending = true
                    }
                }
        )
        .overlay { controlBar }
        .onKeyPress(.escape) {
            onCancel()
            return .handled
        }
        .onKeyPress(.return) {
            guard sharedState.hasValidSelection else { return .ignored }
            onConfirm()
            return .handled
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Continuous hover (not onHover push/pop) so each grip can show its own
        // direction cursor — the pointer never leaves the view between handles.
        .onContinuousHover { phase in
            guard case .active(let p) = phase else { return }
            onPointerEnter()
            if sharedState.isDragging {
                if case .resize(let h) = dragMode { h.cursor.set() }
                else if dragMode == .move { NSCursor.closedHand.set() }
                else { NSCursor.crosshair.set() }
                return
            }
            switch hitTest(globalPoint(from: p)) {
            case .resize(let h): h.cursor.set()
            case .move: NSCursor.openHand.set()
            case .new: NSCursor.crosshair.set()
            }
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
