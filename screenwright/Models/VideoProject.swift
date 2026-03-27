import Foundation

struct VideoProject: Identifiable {
    let id: UUID
    var fileURL: URL
    var trimStart: Double
    var trimEnd: Double
    var textOverlays: [TextOverlay]
    var annotations: [Annotation]
    var cropRect: CGRect?  // normalized (0-1) coordinates, nil = no crop
    let captureDate: Date

    init(fileURL: URL, duration: Double) {
        self.id = UUID()
        self.fileURL = fileURL
        self.trimStart = 0
        self.trimEnd = duration
        self.textOverlays = []
        self.annotations = []
        self.cropRect = nil
        self.captureDate = Date()
    }

    var suggestedFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "recording-\(formatter.string(from: captureDate))"
    }
}
