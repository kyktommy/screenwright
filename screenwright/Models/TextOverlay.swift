import Foundation

struct TextOverlay: Identifiable {
    let id: UUID
    var text: String
    var startTime: Double
    var duration: Double
    var position: CGPoint

    init(text: String = "Text", startTime: Double = 0, duration: Double = 3, position: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        self.id = UUID()
        self.text = text
        self.startTime = startTime
        self.duration = duration
        self.position = position
    }
}
