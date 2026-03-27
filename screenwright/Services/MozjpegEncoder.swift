import AppKit
import mozjpeg

/// Compresses an NSBitmapImageRep to JPEG using the bundled mozjpeg encoder.
enum MozjpegEncoder {
    /// Encode bitmap to JPEG data via mozjpeg. Quality 0–100.
    static func encode(_ bitmap: NSBitmapImageRep, quality: Int) -> Data? {
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return try? image.mozjpegRepresentation(quality: Float(quality) / 100.0)
    }
}
