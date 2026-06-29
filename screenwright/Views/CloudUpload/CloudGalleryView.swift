import SwiftUI
import AppKit

/// Grid gallery of every asset Screenwright has shared to Cloudinary. Thumbnails load lazily.
/// Each tile can copy its share link or download the original file.
struct CloudGalleryView: View {
    @State private var cloud = CloudinaryManager.shared
    @State private var resources: [CloudinaryResource] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showToast = false
    @State private var toastID = 0

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12)]

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                message(errorMessage, systemImage: "exclamationmark.triangle")
            } else if resources.isEmpty {
                message("Nothing shared yet.", systemImage: "tray")
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(resources) { resource in
                            GalleryTile(resource: resource, onCopy: copy, onDownload: download)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 460)
        .overlay(alignment: .bottom) {
            if showToast {
                Label("Link copied", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
                    .shadow(radius: 8, y: 2)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toastID) {
                        try? await Task.sleep(for: .seconds(1.8))
                        withAnimation { showToast = false }
                    }
            }
        }
        .animation(.spring(duration: 0.3), value: showToast)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { load() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh")
                    .disabled(isLoading)
            }
        }
        .task { load() }
    }

    private func message(_ text: String, systemImage: String) -> some View {
        ContentUnavailableView(text, systemImage: systemImage)
    }

    private func load() {
        Task {
            isLoading = true
            errorMessage = nil
            do {
                resources = try await cloud.fetchAllShared()
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func copy(_ resource: CloudinaryResource) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(resource.url.absoluteString, forType: .string)
        toastID += 1
        withAnimation { showToast = true }
    }

    private func download(_ resource: CloudinaryResource) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = resource.url.lastPathComponent
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: resource.url) else { return }
            try? data.write(to: dest)
            NSWorkspace.shared.selectFile(dest.path, inFileViewerRootedAtPath: "")
        }
    }
}

// MARK: - Tile

private struct GalleryTile: View {
    let resource: CloudinaryResource
    let onCopy: (CloudinaryResource) -> Void
    let onDownload: (CloudinaryResource) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.secondary.opacity(0.1)
                AsyncImage(url: resource.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    case .failure:
                        Image(systemName: resource.isVideo ? "film" : "photo")
                            .font(.system(size: 28)).foregroundStyle(.secondary)
                    case .empty:
                        ProgressView().controlSize(.small)
                    @unknown default:
                        EmptyView()
                    }
                }
                if resource.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.white)
                        .shadow(radius: 3)
                }
            }
            .frame(height: 130)
            .frame(maxWidth: .infinity)
            .clipped()

            HStack(spacing: 8) {
                Text(resource.publicID.components(separatedBy: "/").last ?? resource.publicID)
                    .font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Button { onCopy(resource) } label: { Image(systemName: "doc.on.doc") }
                        .help("Copy share link")
                    Button { onDownload(resource) } label: { Image(systemName: "arrow.down.circle") }
                        .help("Download")
                }
                .buttonStyle(.bordered)
            }
            .padding(8)
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
    }
}
