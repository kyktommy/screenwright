import AppKit
import SwiftUI

final class AreaSelectionWindow: NSPanel {
    private var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc key
            onCancel?()
            orderOut(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    @discardableResult
    static func show(
        onConfirm: @escaping (CGRect) -> Void,
        onCancel: @escaping () -> Void
    ) -> AreaSelectionWindow {
        let screen = NSScreen.main ?? NSScreen.screens[0]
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
        window.onCancel = onCancel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = AreaSelectionView(
            onConfirm: { rect in
                // Hide the overlay BEFORE the callback so it's not captured in recordings
                window.orderOut(nil)
                onConfirm(rect)
            },
            onCancel: {
                window.orderOut(nil)
                onCancel()
            }
        )
        window.contentView = NSHostingView(rootView: content)
        window.makeKeyAndOrderFront(nil)
        return window
    }
}
