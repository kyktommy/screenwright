import SwiftUI
import UniformTypeIdentifiers

/// A compact file-document icon with folded corner and format label band.
/// Supports click (export dialog) and drag-to-Finder as a real file.
struct DraggableExportIcon: View {
    let label: String        // e.g. "IMAGE" or "VIDEO"
    let formatTag: String    // e.g. "JPG", "PNG", "MP4"
    let iconName: String     // SF Symbol name (for drag preview)
    let suggestedName: String // e.g. "screenshot-2026-04-01.jpg"
    let onClick: () -> Void
    let fileProvider: () -> URL?
    /// When true, the file is generated up front and dragged via `NSItemProvider(contentsOf:)`,
    /// which exposes it as a real file to any drop target (Chrome, WhatsApp, Mail, …).
    /// Leave false for slow exports (video) so the drag isn't blocked while the file is produced.
    var eagerDrag: Bool = false

    private let iconWidth: CGFloat = 30
    private let iconHeight: CGFloat = 38
    private let foldSize: CGFloat = 7
    private let cornerRadius: CGFloat = 2.5

    private var utType: UTType {
        switch formatTag.uppercased() {
        case "PNG":  return .png
        case "JPG":  return .jpeg
        case "JPEG": return .jpeg
        case "MP4":  return .mpeg4Movie
        case "MOV":  return .quickTimeMovie
        default:     return .data
        }
    }

    var body: some View {
        fileDocumentIcon
            .onTapGesture(perform: onClick)
            .onDrag {
                if eagerDrag {
                    // Produce the file now so the drag carries a concrete, copyable file.
                    guard let url = self.fileProvider(),
                          let provider = NSItemProvider(contentsOf: url) else {
                        return NSItemProvider()
                    }
                    provider.suggestedName = suggestedName
                    return provider
                }

                let provider = NSItemProvider()
                let type = utType
                provider.suggestedName = suggestedName
                provider.registerFileRepresentation(
                    forTypeIdentifier: type.identifier,
                    fileOptions: [],
                    visibility: .all
                ) { completion in
                    if let url = self.fileProvider() {
                        completion(url, false, nil)
                    } else {
                        completion(nil, false, ExportDragError.exportFailed)
                    }
                    return nil
                }
                return provider
            }
            .cursor(.pointingHand)
    }

    // MARK: - Icon

    private var fileDocumentIcon: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let fold = foldSize
            let cr = cornerRadius

            // -- Document outline path --
            var doc = Path()
            doc.move(to: CGPoint(x: cr, y: 0))
            doc.addLine(to: CGPoint(x: rect.maxX - fold, y: 0))
            doc.addLine(to: CGPoint(x: rect.maxX, y: fold))
            doc.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cr))
            doc.addQuadCurve(to: CGPoint(x: rect.maxX - cr, y: rect.maxY),
                             control: CGPoint(x: rect.maxX, y: rect.maxY))
            doc.addLine(to: CGPoint(x: cr, y: rect.maxY))
            doc.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY - cr),
                             control: CGPoint(x: 0, y: rect.maxY))
            doc.addLine(to: CGPoint(x: 0, y: cr))
            doc.addQuadCurve(to: CGPoint(x: cr, y: 0),
                             control: .zero)
            doc.closeSubpath()

            // Fill white
            context.fill(doc, with: .color(.white))

            // -- Format label band (lower ~38%) --
            let bandTop = rect.maxY * 0.55
            let bandRect = CGRect(x: 3, y: bandTop, width: rect.width - 6, height: rect.maxY - bandTop - 3)
            let band = RoundedRectangle(cornerRadius: 2).path(in: bandRect)
            context.fill(band, with: .color(Color.accentColor.opacity(0.12)))

            // Format text
            let text = Text(formatTag)
                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                .foregroundStyle(Color.accentColor)
            context.draw(text, at: CGPoint(x: bandRect.midX, y: bandRect.midY))

            // -- Fold triangle --
            var foldPath = Path()
            foldPath.move(to: CGPoint(x: rect.maxX - fold, y: 0))
            foldPath.addLine(to: CGPoint(x: rect.maxX - fold, y: fold))
            foldPath.addLine(to: CGPoint(x: rect.maxX, y: fold))
            foldPath.closeSubpath()
            context.fill(foldPath, with: .color(Color.primary.opacity(0.06)))
            context.stroke(foldPath, with: .color(Color.primary.opacity(0.18)), lineWidth: 0.5)

            // -- Outline stroke --
            context.stroke(doc, with: .color(Color.primary.opacity(0.22)), lineWidth: 1)
        }
        .frame(width: iconWidth, height: iconHeight)
        .contentShape(Rectangle())
    }
}

private enum ExportDragError: Error, LocalizedError {
    case exportFailed
    var errorDescription: String? { "Failed to create export file." }
}
