import CoreGraphics

enum CaptureType: String, Codable, Hashable, CaseIterable {
    case image
    case video
    case draw
}

enum FileExtensions {
    static let image = ["png", "jpg", "jpeg", "heic", "tiff", "bmp", "gif", "webp"]
    static let video = ["mov", "mp4", "m4v", "avi", "mkv"]
}

extension CGRect {
    /// Whether this normalized 0-1 crop rect represents an actual crop (not full-frame).
    nonisolated var isCropApplied: Bool {
        minX > 0.01 || minY > 0.01 || width < 0.99 || height < 0.99
    }
}
