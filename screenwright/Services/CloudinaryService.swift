import Foundation
import CryptoKit

struct CloudinaryCredentials: Equatable {
    var cloudName: String
    var apiKey: String
    var apiSecret: String

    var isComplete: Bool {
        !cloudName.isEmpty && !apiKey.isEmpty && !apiSecret.isEmpty
    }
}

/// A single asset Screenwright uploaded, as returned by the Admin API list-by-tag call.
struct CloudinaryResource: Identifiable, Equatable {
    let publicID: String
    let url: URL
    let resourceType: CloudinaryService.ResourceType
    let format: String
    let createdAt: String
    var id: String { publicID }
    var isVideo: Bool { resourceType == .video }

    /// A bandwidth-friendly square thumbnail URL (Cloudinary on-the-fly transform).
    /// For videos this resolves to a JPEG poster frame.
    var thumbnailURL: URL {
        var string = url.absoluteString
        if let range = string.range(of: "/upload/") {
            string.replaceSubrange(range, with: "/upload/c_fill,w_400,h_400/")
        }
        if isVideo, !format.isEmpty {
            string = string.replacingOccurrences(of: ".\(format)", with: ".jpg")
        }
        return URL(string: string) ?? url
    }
}

/// Stateless networking layer for Cloudinary. All uploads are tagged and foldered
/// with `Cloudinary.tag` so they can be bulk-deleted later (one-click stop sharing).
actor CloudinaryService {
    /// The mark applied to every asset Screenwright uploads — both the folder and the tag.
    static let tag = "screenwright"

    enum ResourceType: String, CaseIterable {
        case image
        case video
    }

    /// Uploads raw bytes via a signed POST. Returns the secure URL and Cloudinary public ID.
    func upload(
        data: Data,
        filename: String,
        resourceType: ResourceType,
        credentials: CloudinaryCredentials
    ) async throws -> (url: URL, publicID: String) {
        guard credentials.isComplete else { throw CloudinaryError.notConfigured }

        let timestamp = String(Int(Date().timeIntervalSince1970))
        // Params included in the signature, sorted alphabetically by key.
        let signed = ["folder": Self.tag, "tags": Self.tag, "timestamp": timestamp]
        let signature = sign(signed, secret: credentials.apiSecret)

        let endpoint = URL(string: "https://api.cloudinary.com/v1_1/\(credentials.cloudName)/\(resourceType.rawValue)/upload")!
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let fields = signed.merging([
            "api_key": credentials.apiKey,
            "signature": signature,
        ]) { current, _ in current }
        request.httpBody = multipartBody(boundary: boundary, fields: fields, fileData: data, filename: filename)

        let (responseData, response) = try await URLSession.shared.data(for: request)
        try Self.validate(response, body: responseData)

        guard let json = try JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let urlString = json["secure_url"] as? String,
              let url = URL(string: urlString),
              let publicID = json["public_id"] as? String
        else { throw CloudinaryError.http(0, "Unexpected upload response.") }

        return (url, publicID)
    }

    /// Verifies credentials by pinging the Admin API. Throws if they're rejected.
    func validate(credentials: CloudinaryCredentials) async throws {
        guard credentials.isComplete else { throw CloudinaryError.notConfigured }
        let auth = Data("\(credentials.apiKey):\(credentials.apiSecret)".utf8).base64EncodedString()
        let endpoint = URL(string: "https://api.cloudinary.com/v1_1/\(credentials.cloudName)/ping")!
        var request = URLRequest(url: endpoint)
        request.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.validate(response, body: data)
    }

    /// Lists every image and video tagged with `Cloudinary.tag` (up to 500 of each).
    func listByTag(credentials: CloudinaryCredentials) async throws -> [CloudinaryResource] {
        guard credentials.isComplete else { throw CloudinaryError.notConfigured }
        let auth = Data("\(credentials.apiKey):\(credentials.apiSecret)".utf8).base64EncodedString()
        var resources: [CloudinaryResource] = []

        for type in ResourceType.allCases {
            let endpoint = URL(string: "https://api.cloudinary.com/v1_1/\(credentials.cloudName)/resources/\(type.rawValue)/tags/\(Self.tag)?max_results=500")!
            var request = URLRequest(url: endpoint)
            request.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")

            let (data, response) = try await URLSession.shared.data(for: request)
            try Self.validate(response, body: data)

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["resources"] as? [[String: Any]] else { continue }
            for item in items {
                guard let publicID = item["public_id"] as? String,
                      let urlString = (item["secure_url"] as? String) ?? (item["url"] as? String),
                      let url = URL(string: urlString) else { continue }
                resources.append(CloudinaryResource(
                    publicID: publicID,
                    url: url,
                    resourceType: type,
                    format: item["format"] as? String ?? "",
                    createdAt: item["created_at"] as? String ?? ""
                ))
            }
        }
        // Newest first.
        return resources.sorted { $0.createdAt > $1.createdAt }
    }

    /// Deletes every image and video tagged with `Cloudinary.tag`. Returns the number deleted.
    /// Note: the Admin API deletes up to 1000 resources per resource-type per call.
    func deleteAllByTag(credentials: CloudinaryCredentials) async throws -> Int {
        guard credentials.isComplete else { throw CloudinaryError.notConfigured }

        let auth = Data("\(credentials.apiKey):\(credentials.apiSecret)".utf8).base64EncodedString()
        var total = 0

        for type in ResourceType.allCases {
            let endpoint = URL(string: "https://api.cloudinary.com/v1_1/\(credentials.cloudName)/resources/\(type.rawValue)/tags/\(Self.tag)")!
            var request = URLRequest(url: endpoint)
            request.httpMethod = "DELETE"
            request.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")

            let (responseData, response) = try await URLSession.shared.data(for: request)
            try Self.validate(response, body: responseData)

            if let json = try JSONSerialization.jsonObject(with: responseData) as? [String: Any],
               let deleted = json["deleted"] as? [String: Any] {
                total += deleted.count
            }
        }
        return total
    }

    // MARK: - Helpers

    /// SHA1 hex of "k=v&k=v..." (alphabetical) with the API secret appended — Cloudinary's signing scheme.
    private func sign(_ params: [String: String], secret: String) -> String {
        let payload = params.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&") + secret
        let digest = Insecure.SHA1.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func multipartBody(boundary: String, fields: [String: String], fileData: Data, filename: String) -> Data {
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }

        for (key, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n")
            append("\(value)\r\n")
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: application/octet-stream\r\n\r\n")
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    private static func validate(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            // Cloudinary returns {"error":{"message":"..."}} on failure.
            var message = String(data: body, encoding: .utf8) ?? "Request failed."
            if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let error = json["error"] as? [String: Any],
               let msg = error["message"] as? String {
                message = msg
            }
            throw CloudinaryError.http(http.statusCode, message)
        }
    }
}

enum CloudinaryError: LocalizedError {
    case notConfigured
    case encodingFailed
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Add your Cloudinary credentials in Settings → Sharing first."
        case .encodingFailed: "Could not encode the asset for upload."
        case .http(let code, let message): code > 0 ? "Cloudinary error \(code): \(message)" : message
        }
    }
}
