import SwiftUI
import AppKit

extension View {
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }

    func glassButton(in shape: some Shape = Circle()) -> some View {
        self.glassEffect(.regular.interactive(), in: shape)
    }

    func cursor(_ cursor: NSCursor) -> some View {
        self.onHover { inside in
            if inside { cursor.push() } else { NSCursor.pop() }
        }
    }
}

// Shared glass tile button style used in LauncherView and WindowPickerView
struct GlassTileStyle: ButtonStyle {
    var cornerRadius: CGFloat = 14
    var pressScale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            .scaleEffect(configuration.isPressed ? pressScale : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
