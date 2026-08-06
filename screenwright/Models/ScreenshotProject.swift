import AppKit

struct ScreenshotProject: Identifiable {
    let id: UUID
    var image: CGImage
    var annotations: [Annotation]
    let captureDate: Date

    init(image: CGImage) {
        self.id = UUID()
        self.image = image
        self.annotations = []
        self.captureDate = Date()
    }

    var imageSize: CGSize {
        CGSize(width: image.width, height: image.height)
    }

    var suggestedFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "screenshot-\(formatter.string(from: captureDate))"
    }

    /// Stamped with the current time so every export gets a unique default name.
    var exportFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "screenshot-\(formatter.string(from: Date()))"
    }
}
