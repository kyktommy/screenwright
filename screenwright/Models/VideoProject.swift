import Foundation

struct VideoProject: Identifiable {
    let id: UUID
    var fileURL: URL
    var trimStart: Double
    var trimEnd: Double
    var textOverlays: [TextOverlay]
    var annotations: [Annotation]
    var cropRect: CGRect?  // normalized (0-1) coordinates, nil = no crop
    /// Clicks captured during recording (normalized 0-1, top-left). Rendered as ripples
    /// in the editor preview and baked into export when `showClickRipples` is on.
    var clickEvents: [RecordedClick]
    var showClickRipples: Bool
    let captureDate: Date

    init(fileURL: URL, duration: Double, clickEvents: [RecordedClick] = []) {
        self.id = UUID()
        self.fileURL = fileURL
        self.trimStart = 0
        self.trimEnd = duration
        self.textOverlays = []
        self.annotations = []
        self.cropRect = nil
        self.clickEvents = clickEvents
        // Default on when there are clicks to show, so the effect appears out of the box.
        self.showClickRipples = !clickEvents.isEmpty
        self.captureDate = Date()
    }

    var suggestedFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "recording-\(formatter.string(from: captureDate))"
    }

    /// Stamped with the current time so every export gets a unique default name.
    var exportFilename: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "recording-\(formatter.string(from: Date()))"
    }
}
