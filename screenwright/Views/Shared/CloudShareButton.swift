import SwiftUI
import AppKit

/// Toolbar button that uploads the current asset to Cloudinary and copies the resulting link.
/// `upload` bakes the WYSIWYG asset and returns the shared URL (caller wires image vs. video).
struct CloudShareButton: View {
    let upload: () async throws -> URL

    @State private var cloud = CloudinaryManager.shared
    @Environment(\.openSettings) private var openSettings
    @State private var isSharing = false
    @State private var sharedURL: URL?
    @State private var errorMessage: String?
    @State private var showNotConfigured = false

    var body: some View {
        Button {
            guard cloud.isConfigured else { showNotConfigured = true; return }
            Task {
                isSharing = true
                do {
                    let url = try await upload()
                    copyToPasteboard(url)
                    sharedURL = url
                } catch {
                    errorMessage = error.localizedDescription
                }
                isSharing = false
            }
        } label: {
            Group {
                if isSharing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .symbolRenderingMode(.monochrome)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassButton()
        .disabled(isSharing)
        .help("Share via Cloudinary")
        .cursor(.pointingHand)
        .alert("Set Up Sharing", isPresented: $showNotConfigured) {
            Button("Open Settings") { openSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Add your Cloudinary credentials in Settings → Sharing to share a link.")
        }
        .alert("Link Copied", isPresented: Binding(
            get: { sharedURL != nil },
            set: { if !$0 { sharedURL = nil } }
        )) {
            Button("Copy Again") { if let url = sharedURL { copyToPasteboard(url) } }
            Button("Done", role: .cancel) {}
        } message: {
            Text(sharedURL?.absoluteString ?? "")
        }
        .alert("Share Failed", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func copyToPasteboard(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}
