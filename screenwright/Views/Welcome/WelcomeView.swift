import SwiftUI
import ScreenCaptureKit

/// Blurred overlay that appears on top of the launcher when screen recording permission is not granted.
/// Automatically dismisses once permission is detected.
struct PermissionOverlay: ViewModifier {
    @State private var hasPermission = CGPreflightScreenCaptureAccess()
    @State private var checkTimer: Timer?
    /// Tracks whether the overlay was shown (permission was denied on appear).
    @State private var wasShowingOverlay = false

    func body(content: Content) -> some View {
        ZStack {
            content
                .blur(radius: hasPermission ? 0 : 6)
                .allowsHitTesting(hasPermission)

            if !hasPermission {
                Color.black.opacity(0.15)
                    .ignoresSafeArea()

                VStack(spacing: 20) {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 36, height: 36)
                        Text("Screen Recording Permission")
                            .font(.system(size: 20, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.orange.opacity(0.35))
                                    .rotationEffect(.degrees(-1.5))
                            )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        stepRow(number: 1, text: "Click \"Open Settings\" below")
                        stepRow(number: 2, text: "Enable Screenwright in the list")
                        stepRow(number: 3, text: "Return here — it detects automatically")
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .glassCard(cornerRadius: 12)

                    Button {
                        openSystemSettings()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.open")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Open Privacy Settings")
                                .font(.system(size: 15, weight: .semibold))
                            Image(systemName: "arrow.up.forward")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(GlassTileStyle(cornerRadius: 12))

                    // The launcher under the blur is hit-test disabled, so its ⏻ is
                    // unreachable; without this an accessory app with no permission
                    // can't be quit at all (no Dock icon, no Force Quit entry).
                    Button("Quit Screenwright") { quitScreenwright() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 40)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: hasPermission)
        .onAppear {
            wasShowingOverlay = !hasPermission
            if !hasPermission { registerInScreenRecordingList() }
            startPollingPermission()
        }
        .onDisappear { checkTimer?.invalidate() }
        .onChange(of: hasPermission) { _, granted in
            if granted && wasShowingOverlay {
                hideLauncherWindow()
            }
        }
    }

    private func stepRow(number: Int, text: String) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.tint.opacity(0.2)))
            Text(text)
                .font(.system(size: 13))
        }
    }

    private func startPollingPermission() {
        checkTimer?.invalidate()
        checkTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            let granted = CGPreflightScreenCaptureAccess()
            if granted != hasPermission {
                withAnimation(.easeInOut(duration: 0.4)) {
                    hasPermission = granted
                }
            }
            if granted {
                checkTimer?.invalidate()
                checkTimer = nil
            }
        }
    }

    private func openSystemSettings() {
        registerInScreenRecordingList()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// On macOS 15+ the legacy `CGRequestScreenCaptureAccess` is refused outright
    /// (tccd: "does not allow prompting") and does *not* add the app to the Screen
    /// Recording list — so a fresh install has nothing to toggle and this overlay
    /// never clears. A ScreenCaptureKit content request is what registers the app
    /// there (and raises the system alert); it throws until access is granted.
    private func registerInScreenRecordingList() {
        Task { _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
    }

    /// Hide the launcher window after permission setup completes.
    private func hideLauncherWindow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("launcher") == true }) {
                window.orderOut(nil)
            }
        }
    }
}

extension View {
    func permissionOverlay() -> some View {
        modifier(PermissionOverlay())
    }
}
