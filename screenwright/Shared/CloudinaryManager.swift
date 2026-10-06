import Foundation
import Observation

/// App-wide bridge between the Cloudinary networking layer, Keychain-stored credentials,
/// and a local manifest of shared assets. A singleton because the `Settings` scene has no
/// access to the `appState` environment object.
@MainActor
@Observable
final class CloudinaryManager {
    static let shared = CloudinaryManager()

    /// One record per uploaded asset — lets the UI show "what's shared" without a network call.
    /// Non-secret, so persisted in UserDefaults (credentials live in the Keychain instead).
    struct SharedAsset: Codable, Identifiable {
        enum Kind: String, Codable { case image, video }
        let id: UUID
        let publicID: String
        let url: String
        let kind: Kind
        let date: Date
    }

    /// Read from the Keychain on first access, not at launch: a Keychain read can prompt
    /// the user (an ad-hoc-signed build has no stable code identity), so the prompt should
    /// surface only when sharing is actually used, never when an editor merely opens.
    private(set) var credentials: CloudinaryCredentials? {
        get {
            if !credentialsLoaded { loadCredentials() }
            return storedCredentials
        }
        set { storedCredentials = newValue }
    }
    private var storedCredentials: CloudinaryCredentials?
    @ObservationIgnored private var credentialsLoaded = false
    private(set) var sharedAssets: [SharedAsset] = []

    private let service = CloudinaryService()
    private let manifestKey = "cloudinarySharedAssets"
    private enum CredKey {
        static let cloudName = "cloudinaryCloudName"
        static let apiKey = "cloudinaryAPIKey"
        static let apiSecret = "cloudinaryAPISecret"
    }

    var isConfigured: Bool { credentials?.isComplete ?? false }

    private init() {
        loadManifest()
    }

    // MARK: - Credentials

    /// Verifies the credentials against Cloudinary before persisting them. Throws if invalid.
    func validateAndSave(_ creds: CloudinaryCredentials) async throws {
        try await service.validate(credentials: creds)
        Keychain.save(creds.cloudName, forKey: CredKey.cloudName)
        Keychain.save(creds.apiKey, forKey: CredKey.apiKey)
        Keychain.save(creds.apiSecret, forKey: CredKey.apiSecret)
        credentials = creds
    }

    func clearCredentials() {
        Keychain.delete(forKey: CredKey.cloudName)
        Keychain.delete(forKey: CredKey.apiKey)
        Keychain.delete(forKey: CredKey.apiSecret)
        credentials = nil
    }

    private func loadCredentials() {
        let creds = CloudinaryCredentials(
            cloudName: Keychain.read(forKey: CredKey.cloudName) ?? "",
            apiKey: Keychain.read(forKey: CredKey.apiKey) ?? "",
            apiSecret: Keychain.read(forKey: CredKey.apiSecret) ?? ""
        )
        storedCredentials = creds.isComplete ? creds : nil
        credentialsLoaded = true
    }

    // MARK: - Sharing

    func share(imageData: Data, filename: String) async throws -> URL {
        try await upload(data: imageData, filename: filename, resourceType: .image, kind: .image)
    }

    func share(videoURL: URL) async throws -> URL {
        let data = try Data(contentsOf: videoURL)
        return try await upload(data: data, filename: videoURL.lastPathComponent, resourceType: .video, kind: .video)
    }

    /// Uploads an arbitrary image/video file from disk (used by the Share upload tool).
    func shareFile(url: URL) async throws -> URL {
        let ext = url.pathExtension.lowercased()
        let isVideo = FileExtensions.video.contains(ext)
        let data = try Data(contentsOf: url)
        return try await upload(
            data: data,
            filename: url.lastPathComponent,
            resourceType: isVideo ? .video : .image,
            kind: isVideo ? .video : .image
        )
    }

    private func upload(
        data: Data,
        filename: String,
        resourceType: CloudinaryService.ResourceType,
        kind: SharedAsset.Kind
    ) async throws -> URL {
        guard let credentials else { throw CloudinaryError.notConfigured }
        let result = try await service.upload(
            data: data, filename: filename, resourceType: resourceType, credentials: credentials
        )
        sharedAssets.append(SharedAsset(
            id: UUID(), publicID: result.publicID, url: result.url.absoluteString, kind: kind, date: Date()
        ))
        saveManifest()
        return result.url
    }

    /// Fetches every asset tagged by Screenwright from Cloudinary (authoritative, for the gallery).
    func fetchAllShared() async throws -> [CloudinaryResource] {
        guard let credentials else { throw CloudinaryError.notConfigured }
        return try await service.listByTag(credentials: credentials)
    }

    /// Deletes every asset Screenwright uploaded (by tag), then clears the local manifest.
    @discardableResult
    func stopSharingAll() async throws -> Int {
        guard let credentials else { throw CloudinaryError.notConfigured }
        let deleted = try await service.deleteAllByTag(credentials: credentials)
        sharedAssets = []
        saveManifest()
        return deleted
    }

    // MARK: - Manifest persistence

    private func loadManifest() {
        guard let data = UserDefaults.standard.data(forKey: manifestKey),
              let assets = try? JSONDecoder().decode([SharedAsset].self, from: data)
        else { return }
        sharedAssets = assets
    }

    private func saveManifest() {
        guard let data = try? JSONEncoder().encode(sharedAssets) else { return }
        UserDefaults.standard.set(data, forKey: manifestKey)
    }
}
