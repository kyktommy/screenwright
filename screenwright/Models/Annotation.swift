import SwiftUI

/// Identifies which resize handle the user is interacting with
enum ResizeHandle: Equatable {
    // For arrow/line: endpoints
    case startPoint, endPoint
    // For rect/ellipse/blur: 8 handles
    case topLeft, topCenter, topRight
    case middleLeft, middleRight
    case bottomLeft, bottomCenter, bottomRight
}

enum AnnotationTool: Equatable {
    case pointer  // draw-on-screen only: overlay is click-through, the desktop owns the cursor
    case select
    case arrow
    case line
    case brush
    case rectangle
    case ellipse
    case blur
    case text
    case crop

    var annotationType: AnnotationType? {
        switch self {
        case .pointer, .select, .text, .crop: return nil
        case .arrow: return .arrow
        case .line: return .line
        case .brush: return .brush
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .blur: return .blur
        }
    }
}

enum AnnotationType {
    case arrow
    case line
    case brush
    case rectangle
    case ellipse
    case blur
    case text
}

struct Annotation: Identifiable {
    let id: UUID
    var type: AnnotationType
    var startPoint: CGPoint
    var endPoint: CGPoint
    var color: Color
    var strokeWidth: CGFloat
    var text: String
    var textWidth: CGFloat  // text box width in image-space pixels
    var points: [CGPoint]   // freehand path in image-space (brush only)
    var timeStart: Double?  // nil = always visible (screenshot mode)
    var timeEnd: Double?    // nil = always visible (screenshot mode)
    var mosaicTime: Double? // video mosaic: timeline second the redacted frame is sampled from

    var fontSize: CGFloat { max(28, strokeWidth * 4) }

    var textLineCount: CGFloat {
        max(1, CGFloat(text.utf8.lazy.filter { $0 == UInt8(ascii: "\n") }.count + 1))
    }

    var estimatedTextHeight: CGFloat { fontSize * 1.4 * textLineCount }

    var boundingRect: CGRect {
        if type == .brush, points.count > 1 { return pathBounds(points) }
        return rectFromPoints(startPoint, endPoint)
    }

    /// Whether this annotation is visible at the given time (always true for screenshot annotations)
    func isVisible(at time: Double?) -> Bool {
        guard let time, let ts = timeStart, let te = timeEnd else { return true }
        return time >= ts && time <= te
    }

    init(type: AnnotationType, start: CGPoint, end: CGPoint, color: Color = .red, strokeWidth: CGFloat = 2, text: String = "", textWidth: CGFloat = 200, points: [CGPoint] = [], timeStart: Double? = nil, timeEnd: Double? = nil, mosaicTime: Double? = nil) {
        self.id = UUID()
        self.type = type
        self.startPoint = start
        self.endPoint = end
        self.color = color
        self.strokeWidth = strokeWidth
        self.text = text
        self.textWidth = textWidth
        self.points = points
        self.timeStart = timeStart
        self.timeEnd = timeEnd
        self.mosaicTime = mosaicTime
    }
}

/// Arrowhead geometry, shared by the canvas, video overlay, and both exporters
let arrowHeadHalfAngle: CGFloat = .pi / 7

/// Head length scales with the arrow's length so short arrows aren't swallowed by the head,
/// clamped to stroke-width multiples. Pass both values in the same coordinate space.
func arrowHeadLength(strokeWidth: CGFloat, arrowLength: CGFloat) -> CGFloat {
    min(max(arrowLength * 0.3, strokeWidth * 3), strokeWidth * 7.5)
}

/// Builds a rect from two arbitrary corner points (handles any ordering)
func rectFromPoints(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
}

/// Axis-aligned bounding box enclosing all points in a freehand path
func pathBounds(_ points: [CGPoint]) -> CGRect {
    guard let first = points.first else { return .zero }
    var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
    for p in points.dropFirst() {
        minX = min(minX, p.x); minY = min(minY, p.y)
        maxX = max(maxX, p.x); maxY = max(maxY, p.y)
    }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
}
