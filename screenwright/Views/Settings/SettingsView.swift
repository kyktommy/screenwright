import SwiftUI
import AppKit

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gearshape") }
            ImageSettingsTab()
                .tabItem { Label("Image", systemImage: "photo") }
            VideoSettingsTab()
                .tabItem { Label("Video", systemImage: "film") }
            SharingSettingsTab()
                .tabItem { Label("Sharing", systemImage: "square.and.arrow.up") }
        }
        .frame(width: 450, height: 420)
    }
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
    @AppStorage("globalShortcutKeyCode") private var shortcutKeyCode = 0
    @AppStorage("globalShortcutModifiers") private var shortcutModifiers = 0
    @AppStorage("drawShortcutKeyCode") private var drawShortcutKeyCode = 0
    @AppStorage("drawShortcutModifiers") private var drawShortcutModifiers = 0
    @AppStorage("appTheme") private var appTheme = "system"
    @AppStorage("displayModeDock") private var showInDock = false
    @AppStorage("displayModeMenu") private var showInMenu = true
    @State private var isRecordingShortcut = false
    @State private var isRecordingDrawShortcut = false
    @State private var hasScreenAccess = CGPreflightScreenCaptureAccess()

    private var activeCount: Int {
        [showInDock, showInMenu].filter(\.self).count
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appTheme) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
            }

            Section("Display Mode") {
                Toggle("Dock", isOn: $showInDock)
                    .disabled(activeCount <= 1 && showInDock)
                Toggle("Menu Bar", isOn: $showInMenu)
                    .disabled(activeCount <= 1 && showInMenu)
                Text("At least one display mode must be active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Global Shortcuts") {
                HStack {
                    Text("Activate Screenwright")
                    Spacer()
                    ShortcutRecorderButton(
                        keyCode: $shortcutKeyCode,
                        modifiers: $shortcutModifiers,
                        isRecording: $isRecordingShortcut,
                        defaultDisplay: "⌘⇧S"
                    )
                }
                HStack {
                    Text("Toggle Draw Mode")
                    Spacer()
                    ShortcutRecorderButton(
                        keyCode: $drawShortcutKeyCode,
                        modifiers: $drawShortcutModifiers,
                        isRecording: $isRecordingDrawShortcut,
                        defaultDisplay: "⌘⇧D"
                    )
                }
                Text("Defaults: ⌘⇧S · Draw ⌘⇧D")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Permissions") {
                HStack(spacing: 6) {
                    Circle().fill(hasScreenAccess ? Color.green : Color.orange).frame(width: 8, height: 8)
                    Text("Screen Recording")
                    Spacer()
                    Button(hasScreenAccess ? "Open System Settings" : "Activate") { activateScreenAccess() }
                }
                Text("Required for capture. Re-activate here if macOS revoked it or you denied the prompt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasScreenAccess = CGPreflightScreenCaptureAccess()
        }
    }

    /// Re-trigger the system prompt when access is missing, then open the Privacy pane —
    /// macOS only shows the prompt once, so the pane is the reliable path either way.
    private func activateScreenAccess() {
        if !hasScreenAccess { CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        hasScreenAccess = CGPreflightScreenCaptureAccess()
    }
}

// MARK: - Image Tab

private struct ImageSettingsTab: View {
    @AppStorage("defaultExportFormat") private var defaultFormat = "jpeg"
    @AppStorage("jpegQuality") private var jpegQuality = 0.85

    var body: some View {
        Form {
            Section("Export Defaults") {
                Picker("Default Format", selection: $defaultFormat) {
                    Text("JPEG").tag("jpeg")
                    Text("PNG").tag("png")
                }
                .pickerStyle(.segmented)

                if defaultFormat == "jpeg" {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("JPEG Quality — \(Int(jpegQuality * 100))%")
                        Slider(value: $jpegQuality, in: 0.1...1.0, step: 0.05)
                    }
                }
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    Text("mozjpeg encoder").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Video Tab

private struct VideoSettingsTab: View {
    @AppStorage("videoDefaultFormat") private var videoFormat = "mp4"
    @AppStorage("videoDefaultQuality") private var videoQuality = "medium"
    @AppStorage("videoDefaultFPS") private var videoFPS = 30
    @AppStorage("videoDefaultCodec") private var videoCodec = "h264"
    @AppStorage("videoShowCursor") private var showCursor = true
    @AppStorage("videoCountdownEnabled") private var countdownEnabled = true

    var body: some View {
        Form {
            Section("Recording") {
                Picker("Frame Rate", selection: $videoFPS) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented)

                Picker("Codec", selection: $videoCodec) {
                    Text("HEVC (H.265)").tag("hevc")
                    Text("H.264").tag("h264")
                }
                .pickerStyle(.segmented)

                Toggle("Show Cursor in Recording", isOn: $showCursor)

                Toggle("Countdown Before Recording", isOn: $countdownEnabled)
            }

            Section("Export Defaults") {
                Picker("Default Format", selection: $videoFormat) {
                    Text("MP4").tag("mp4")
                    Text("MOV").tag("mov")
                }
                .pickerStyle(.segmented)

                Picker("Default Quality", selection: $videoQuality) {
                    Text("Low").tag("low")
                    Text("Medium").tag("medium")
                    Text("High").tag("high")
                    Text("Max").tag("max")
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sharing Tab

private struct SharingSettingsTab: View {
    @State private var cloud = CloudinaryManager.shared
    @Environment(\.openWindow) private var openWindow
    @State private var cloudName = ""
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var showDeleteConfirm = false
    @State private var isDeleting = false
    @State private var resultMessage: String?
    @State private var isSaving = false
    @State private var saveMessage: String?
    @State private var saveSucceeded = false

    private var sharedCount: Int { cloud.sharedAssets.count }

    private func saveCredentials() {
        Task {
            isSaving = true
            saveMessage = nil
            do {
                try await cloud.validateAndSave(CloudinaryCredentials(
                    cloudName: cloudName.trimmingCharacters(in: .whitespaces),
                    apiKey: apiKey.trimmingCharacters(in: .whitespaces),
                    apiSecret: apiSecret.trimmingCharacters(in: .whitespaces)
                ))
                saveSucceeded = true
                saveMessage = "Verified & saved"
            } catch {
                saveSucceeded = false
                saveMessage = error.localizedDescription
            }
            isSaving = false
        }
    }

    var body: some View {
        Form {
            Section("Cloudinary Account") {
                TextField("Cloud Name", text: $cloudName)
                TextField("API Key", text: $apiKey)
                SecureField("API Secret", text: $apiSecret)

                HStack {
                    Button("Verify & Save") { saveCredentials() }
                        .disabled(cloudName.isEmpty || apiKey.isEmpty || apiSecret.isEmpty || isSaving)

                    if isSaving { ProgressView().controlSize(.small) }

                    Spacer()

                    if let saveMessage {
                        Label(saveMessage, systemImage: saveSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(saveSucceeded ? .green : .red).font(.caption)
                            .lineLimit(1)
                    } else if cloud.isConfigured {
                        Label("Configured", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.caption)
                    }
                }
                Text("Credentials are verified against Cloudinary, then stored in your macOS Keychain. Find them in your Cloudinary dashboard.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Shared Files") {
                Text("\(sharedCount) file\(sharedCount == 1 ? "" : "s") shared via Screenwright.")
                    .foregroundStyle(.secondary)

                HStack {
                    Button {
                        openWindow(id: "cloudGallery")
                        NSApp.activate(ignoringOtherApps: true)
                    } label: {
                        Label("Browse All", systemImage: "square.grid.2x2")
                    }
                    .disabled(!cloud.isConfigured)

                    Spacer()

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        if isDeleting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Delete All")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(!cloud.isConfigured || isDeleting)
                }

                if let resultMessage {
                    Text(resultMessage).font(.caption).foregroundStyle(.secondary)
                }
                Text("Removes every image and video Screenwright uploaded. Links stop working immediately.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            cloudName = cloud.credentials?.cloudName ?? ""
            apiKey = cloud.credentials?.apiKey ?? ""
            apiSecret = cloud.credentials?.apiSecret ?? ""
        }
        .confirmationDialog(
            "Delete all shared files?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) {
                Task {
                    isDeleting = true
                    resultMessage = nil
                    do {
                        let count = try await cloud.stopSharingAll()
                        resultMessage = "Deleted \(count) file\(count == 1 ? "" : "s")."
                    } catch {
                        resultMessage = error.localizedDescription
                    }
                    isDeleting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes every asset Screenwright uploaded to Cloudinary. This cannot be undone.")
        }
    }
}

// MARK: - Shortcut Recorder

private struct ShortcutRecorderButton: View {
    @Binding var keyCode: Int
    @Binding var modifiers: Int
    @Binding var isRecording: Bool
    var defaultDisplay: String = "⌘⇧S"

    var body: some View {
        Button {
            isRecording.toggle()
        } label: {
            if isRecording {
                Text("Press shortcut…")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            } else {
                Text(shortcutDisplayString)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(.controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isRecording ? Color.accentColor : Color(.separatorColor)))
        .background {
            if isRecording {
                ShortcutCaptureView(keyCode: $keyCode, modifiers: $modifiers, isRecording: $isRecording)
                    .frame(width: 0, height: 0)
            }
        }
    }

    private var shortcutDisplayString: String {
        guard keyCode > 0 || modifiers > 0 else { return defaultDisplay }
        let mods = NSEvent.ModifierFlags(rawValue: UInt(modifiers))
        var parts: [String] = []
        if mods.contains(.control) { parts.append("⌃") }
        if mods.contains(.option) { parts.append("⌥") }
        if mods.contains(.shift) { parts.append("⇧") }
        if mods.contains(.command) { parts.append("⌘") }
        parts.append(keyName(UInt16(keyCode)))
        return parts.joined()
    }

    private func keyName(_ code: UInt16) -> String {
        let names: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 31: "O", 32: "U", 34: "I", 35: "P", 37: "L",
            38: "J", 40: "K", 45: "N", 46: "M",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
            25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            49: "Space", 36: "Return", 48: "Tab", 51: "Delete",
            53: "Esc", 122: "F1", 120: "F2", 99: "F3", 118: "F4",
            96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
            109: "F10", 103: "F11", 111: "F12",
        ]
        return names[code] ?? "Key\(code)"
    }
}

// MARK: - NSView-based key capture

private struct ShortcutCaptureView: NSViewRepresentable {
    @Binding var keyCode: Int
    @Binding var modifiers: Int
    @Binding var isRecording: Bool

    func makeNSView(context: Context) -> ShortcutCaptureNSView {
        let view = ShortcutCaptureNSView()
        view.onCapture = { code, mods in
            keyCode = Int(code)
            modifiers = Int(mods.rawValue)
            isRecording = false
        }
        view.onCancel = { isRecording = false }
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }

    func updateNSView(_ nsView: ShortcutCaptureNSView, context: Context) {
        if isRecording {
            DispatchQueue.main.async { nsView.window?.makeFirstResponder(nsView) }
        }
    }
}

final class ShortcutCaptureNSView: NSView {
    var onCapture: ((UInt16, NSEvent.ModifierFlags) -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape cancels
            onCancel?()
            return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Require at least one modifier key
        guard !mods.intersection([.command, .control, .option, .shift]).isEmpty else { return }
        onCapture?(event.keyCode, mods)
    }
}
