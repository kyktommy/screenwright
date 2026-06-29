import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Standalone "Share" tool: drop (or pick) images/videos and upload them to Cloudinary.
/// Drop anywhere → upload → the link is copied automatically. Each upload is tagged
/// `screenwright`, so it's covered by Settings → Sharing → Delete All.
struct CloudUploadView: View {
    @State private var cloud = CloudinaryManager.shared
    @Environment(\.openSettings) private var openSettings
    @State private var items: [UploadItem] = []
    @State private var isTargeted = false
    @State private var showToast = false
    @State private var toastID = 0

    var body: some View {
        ZStack {
            if items.isEmpty {
                emptyPrompt
            } else {
                fileList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard cloud.isConfigured else { return false }
            urls.forEach(ingestAndUpload)
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .padding(8)
                .opacity(isTargeted ? 1 : 0)
        }
        .overlay(alignment: .top) {
            if !cloud.isConfigured { notConfiguredBanner.padding(16) }
        }
        .overlay(alignment: .bottom) { toast }
        .animation(.spring(duration: 0.3), value: showToast)
        .animation(.easeOut(duration: 0.15), value: isTargeted)
        .frame(minWidth: 460, minHeight: 420)
    }

    // MARK: - States

    private var emptyPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.and.arrow.up.on.square")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop images or videos here")
                .font(.title3.weight(.medium))
            Text("The shareable link is copied automatically.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Choose Files…") { pickFiles() }
                .buttonStyle(.borderedProminent)
                .disabled(!cloud.isConfigured)
                .padding(.top, 4)
        }
        .padding(32)
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Choose Files…") { pickFiles() }
                    .disabled(!cloud.isConfigured)
                Spacer()
                Button("Clear") { items.removeAll() }
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        UploadRow(item: item, onCopy: copy)
                    }
                }
                .padding(16)
            }
        }
    }

    private var notConfiguredBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Add your Cloudinary credentials to upload.").font(.callout)
            Spacer()
            Button("Open Settings") { openSettings() }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 10))
    }

    @ViewBuilder private var toast: some View {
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

    // MARK: - Actions

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie]
        panel.message = "Choose images or videos to share"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(ingestAndUpload)
    }

    /// Copies the dropped/picked file into a temp location (under security-scoped access),
    /// adds a row, then uploads it and auto-copies the resulting link.
    private func ingestAndUpload(_ source: URL) {
        let ext = source.pathExtension.lowercased()
        guard FileExtensions.image.contains(ext) || FileExtensions.video.contains(ext) else { return }

        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString)-\(source.lastPathComponent)")
        try? FileManager.default.removeItem(at: temp)
        guard (try? FileManager.default.copyItem(at: source, to: temp)) != nil else { return }

        let item = UploadItem(name: source.lastPathComponent)
        items.append(item)
        let id = item.id

        Task {
            do {
                let url = try await cloud.shareFile(url: temp)
                updateItem(id) { $0.status = .done(url) }
                copy(url)
            } catch {
                updateItem(id) { $0.status = .failed(error.localizedDescription) }
            }
            try? FileManager.default.removeItem(at: temp)
        }
    }

    private func updateItem(_ id: UUID, _ mutate: (inout UploadItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        mutate(&items[idx])
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        toastID += 1
        withAnimation { showToast = true }
    }
}

// MARK: - Model

struct UploadItem: Identifiable {
    enum Status {
        case uploading
        case done(URL)
        case failed(String)
    }
    let id = UUID()
    let name: String
    var status: Status = .uploading
}

// MARK: - Row

private struct UploadRow: View {
    let item: UploadItem
    let onCopy: (URL) -> Void

    var body: some View {
        HStack(spacing: 10) {
            statusIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.callout).lineLimit(1)
                detail
            }
            Spacer()
            if case .done(let url) = item.status {
                Button { onCopy(url) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy link")
            }
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 10))
    }

    @ViewBuilder private var statusIcon: some View {
        switch item.status {
        case .uploading: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    @ViewBuilder private var detail: some View {
        switch item.status {
        case .uploading:
            Text("Uploading…").font(.caption).foregroundStyle(.secondary)
        case .done(let url):
            Text(url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
    }
}
