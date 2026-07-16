import SwiftUI
import AppKit
import Observation

private let maxUndoLevels = 50

struct CachedMosaic {
    let imgRect: CGRect
    let cols: Int
    let rows: Int
    let blockSize: CGFloat
    let colors: [(r: Double, g: Double, b: Double)]
}

@Observable
final class AnnotationViewModel {
    var project: ScreenshotProject
    var selectedTool: AnnotationTool = .arrow
    var selectedColor: Color = .red
    var strokeWidth: CGFloat = 8
    var currentDrag: Annotation?

    var isEditingText = false
    var textEditPosition: CGPoint = .zero
    var textEditImagePosition: CGPoint = .zero
    var textEditContent: String = ""
    var textEditWidth: CGFloat = 200       // image-space width
    var textEditSessionID: UUID = UUID()

    var hoveredAnnotationID: UUID?
    var selectedAnnotationID: UUID?
    var movingAnnotationID: UUID?
    var editingAnnotationID: UUID?  // existing text annotation being edited
    var activeResizeHandle: ResizeHandle?
    var hoveredResizeHandle: ResizeHandle?
    private var resizingAnnotationID: UUID?
    private var resizeOriginalStart: CGPoint?
    private var resizeOriginalEnd: CGPoint?
    private var moveStartImagePoint: CGPoint?
    private var moveOriginalStart: CGPoint?
    private var moveOriginalEnd: CGPoint?
    private var moveOriginalPoints: [CGPoint]?
    private var lastClickTime: Date = .distantPast
    private var lastClickAnnotationID: UUID?

    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []
    private var mosaicCache: [UUID: CachedMosaic] = [:]

    init(project: ScreenshotProject) { self.project = project }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard !undoStack.isEmpty else { return }
        redoStack.append(project.annotations)
        project.annotations = undoStack.removeLast()
        rebuildMosaicCache()
    }

    func redo() {
        guard !redoStack.isEmpty else { return }
        undoStack.append(project.annotations)
        project.annotations = redoStack.removeLast()
        rebuildMosaicCache()
    }

    func clearAll() {
        guard !project.annotations.isEmpty else { return }
        pushUndo()
        mosaicCache.removeAll()
        project.annotations.removeAll()
        selectedAnnotationID = nil
    }

    func deleteSelected() {
        guard let id = selectedAnnotationID else { return }
        pushUndo()
        mosaicCache.removeValue(forKey: id)
        project.annotations.removeAll { $0.id == id }
        selectedAnnotationID = nil
    }

    private func pushUndo() {
        undoStack.append(project.annotations)
        redoStack.removeAll()
        if undoStack.count > maxUndoLevels { undoStack.removeFirst() }
    }

    private func commitAnnotation(_ annotation: Annotation) {
        pushUndo()
        project.annotations.append(annotation)
        if annotation.type == .blur { cacheMosaic(for: annotation) }
    }

    // MARK: - Mosaic cache (opaque block colors)

    private func cacheMosaic(for annotation: Annotation) {
        // Clamp to the image: area dragged past the artboard has no content to
        // pixelate, so the mosaic only covers the in-bounds region — and isn't
        // stretched (enlarged) to fill an oversized rect.
        let imgRect = annotation.boundingRect.intersection(CGRect(origin: .zero, size: project.imageSize))
        guard imgRect.width > 2, imgRect.height > 2,
              let cropped = project.image.cropping(to: imgRect) else { return }

        let bs = max(8, annotation.strokeWidth * 2)
        let cols = max(1, Int(ceil(imgRect.width / bs)))
        let rows = max(1, Int(ceil(imgRect.height / bs)))

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8,
                                   bytesPerRow: cols * 4, space: cs,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        guard let data = ctx.data else { return }

        let ptr = data.assumingMemoryBound(to: UInt8.self)
        var colors: [(r: Double, g: Double, b: Double)] = []
        colors.reserveCapacity(cols * rows)
        for i in 0..<(cols * rows) {
            let off = i * 4
            colors.append((Double(ptr[off]) / 255, Double(ptr[off+1]) / 255, Double(ptr[off+2]) / 255))
        }
        mosaicCache[annotation.id] = CachedMosaic(imgRect: imgRect, cols: cols, rows: rows, blockSize: bs, colors: colors)
    }

    private func rebuildMosaicCache(for id: UUID? = nil) {
        if let id {
            mosaicCache.removeValue(forKey: id)
            if let a = project.annotations.first(where: { $0.id == id }), a.type == .blur {
                cacheMosaic(for: a)
            }
        } else {
            mosaicCache.removeAll()
            for a in project.annotations where a.type == .blur { cacheMosaic(for: a) }
        }
    }

    // MARK: - Text editing

    func beginTextEditing(at viewPoint: CGPoint, imageFrame: CGRect) {
        textEditPosition = viewPoint
        textEditImagePosition = toImagePoint(viewPoint, imageFrame: imageFrame)
        textEditContent = ""
        textEditWidth = 200
        editingAnnotationID = nil
        textEditSessionID = UUID()
        isEditingText = true
    }

    func beginEditingExistingText(_ annotationID: UUID, imageFrame: CGRect) {
        guard let idx = project.annotations.firstIndex(where: { $0.id == annotationID }),
              project.annotations[idx].type == .text else { return }
        let a = project.annotations[idx]
        textEditImagePosition = a.startPoint
        textEditPosition = toViewPoint(a.startPoint, imageFrame: imageFrame)
        textEditContent = a.text
        textEditWidth = a.textWidth
        strokeWidth = a.strokeWidth
        editingAnnotationID = annotationID
        textEditSessionID = UUID()
        isEditingText = true
    }

    func commitText() {
        guard isEditingText else { return }
        if let editID = editingAnnotationID {
            if let idx = project.annotations.firstIndex(where: { $0.id == editID }) {
                pushUndo()
                if textEditContent.isEmpty {
                    project.annotations.remove(at: idx)
                } else {
                    project.annotations[idx].text = textEditContent
                    project.annotations[idx].textWidth = textEditWidth
                    project.annotations[idx].strokeWidth = strokeWidth
                }
            }
        } else if !textEditContent.isEmpty {
            commitAnnotation(Annotation(type: .text, start: textEditImagePosition, end: textEditImagePosition,
                                         color: selectedColor, strokeWidth: strokeWidth, text: textEditContent,
                                         textWidth: textEditWidth))
        }
        isEditingText = false; textEditContent = ""; editingAnnotationID = nil
    }

    func cancelTextEditing() { isEditingText = false; textEditContent = ""; editingAnnotationID = nil }

    var textFontSize: CGFloat { max(28, strokeWidth * 4) }

    // MARK: - Hit testing

    func hitTest(viewPoint: CGPoint, imageFrame: CGRect) -> UUID? {
        let pt = toImagePoint(viewPoint, imageFrame: imageFrame)
        for a in project.annotations.reversed() {
            let hp: CGFloat = 12 + a.strokeWidth / 2
            switch a.type {
            case .rectangle, .blur:
                if a.boundingRect.insetBy(dx: -hp, dy: -hp).contains(pt) { return a.id }
            case .ellipse:
                let r = a.boundingRect; let cx = r.midX, cy = r.midY
                let rx = r.width / 2 + hp, ry = r.height / 2 + hp
                guard rx > 0, ry > 0 else { continue }
                let dx = pt.x - cx, dy = pt.y - cy
                if (dx*dx)/(rx*rx) + (dy*dy)/(ry*ry) <= 1 { return a.id }
            case .arrow, .line:
                if distToSeg(pt, a.startPoint, a.endPoint) < hp { return a.id }
            case .brush:
                guard a.points.count > 1 else { continue }
                for i in 1..<a.points.count where distToSeg(pt, a.points[i-1], a.points[i]) < hp { return a.id }
            case .text:
                guard !a.text.isEmpty else { continue }
                let estH = a.estimatedTextHeight
                let tr = CGRect(x: a.startPoint.x - 4, y: a.startPoint.y - 4,
                                width: a.textWidth + 8, height: estH + 8)
                if tr.contains(pt) { return a.id }
            }
        }
        return nil
    }

    private func isDoubleClick(on hitID: UUID?, imageFrame: CGRect) -> Bool {
        let now = Date()
        if let hitID, hitID == lastClickAnnotationID,
           now.timeIntervalSince(lastClickTime) < 0.4,
           project.annotations.first(where: { $0.id == hitID })?.type == .text {
            beginEditingExistingText(hitID, imageFrame: imageFrame)
            lastClickTime = .distantPast
            lastClickAnnotationID = nil
            return true
        }
        lastClickTime = now
        lastClickAnnotationID = hitID
        return false
    }

    private func distToSeg(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, lenSq = dx*dx + dy*dy
        guard lenSq > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x)*dx + (p.y - a.y)*dy) / lenSq))
        return hypot(p.x - (a.x + t*dx), p.y - (a.y + t*dy))
    }

    // MARK: - Resize handle positions (view-space)

    func resizeHandlePositions(for a: Annotation, imageFrame: CGRect) -> [(ResizeHandle, CGPoint)] {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)

        switch a.type {
        case .arrow, .line:
            return [(.startPoint, s), (.endPoint, e)]
        case .brush:
            // Freehand strokes are move-only (no resize handles)
            return []
        case .rectangle, .ellipse, .blur:
            let minX = min(s.x, e.x), minY = min(s.y, e.y)
            let maxX = max(s.x, e.x), maxY = max(s.y, e.y)
            let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
            return [
                (.topLeft, CGPoint(x: minX, y: minY)),
                (.topCenter, CGPoint(x: midX, y: minY)),
                (.topRight, CGPoint(x: maxX, y: minY)),
                (.middleLeft, CGPoint(x: minX, y: midY)),
                (.middleRight, CGPoint(x: maxX, y: midY)),
                (.bottomLeft, CGPoint(x: minX, y: maxY)),
                (.bottomCenter, CGPoint(x: midX, y: maxY)),
                (.bottomRight, CGPoint(x: maxX, y: maxY)),
            ]
        case .text:
            // Text already has its own resize overlay — no canvas handles
            return []
        }
    }

    /// Updates hover state and returns the appropriate cursor. Avoids no-op writes to observable properties.
    func updateHover(at viewPoint: CGPoint, imageFrame: CGRect) -> NSCursor {
        let handle = hitTestResizeHandle(viewPoint: viewPoint, imageFrame: imageFrame)
        if hoveredResizeHandle != handle { hoveredResizeHandle = handle }
        if let handle {
            if hoveredAnnotationID != nil { hoveredAnnotationID = nil }
            return cursorForResizeHandle(handle)
        }
        let hitID = hitTest(viewPoint: viewPoint, imageFrame: imageFrame)
        if hoveredAnnotationID != hitID { hoveredAnnotationID = hitID }
        if movingAnnotationID != nil || activeResizeHandle != nil { return .closedHand }
        if hitID != nil { return .openHand }
        return .arrow
    }

    private func cursorForResizeHandle(_ handle: ResizeHandle) -> NSCursor {
        switch handle {
        case .startPoint, .endPoint: return .crosshair
        case .topCenter, .bottomCenter: return .resizeUpDown
        case .middleLeft, .middleRight: return .resizeLeftRight
        case .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
        }
    }

    func hitTestResizeHandle(viewPoint: CGPoint, imageFrame: CGRect) -> ResizeHandle? {
        guard let sid = selectedAnnotationID,
              let a = project.annotations.first(where: { $0.id == sid }) else { return nil }
        let grabRadius: CGFloat = 10
        for (handle, pos) in resizeHandlePositions(for: a, imageFrame: imageFrame) {
            if hypot(viewPoint.x - pos.x, viewPoint.y - pos.y) <= grabRadius { return handle }
        }
        return nil
    }

    /// Apply resize by moving the appropriate control point(s) in image-space
    func applyResize(handle: ResizeHandle, to imagePt: CGPoint, annotationID: UUID) {
        guard let idx = project.annotations.firstIndex(where: { $0.id == annotationID }),
              let origS = resizeOriginalStart, let origE = resizeOriginalEnd else { return }
        let a = project.annotations[idx]

        switch a.type {
        case .arrow, .line:
            switch handle {
            case .startPoint: project.annotations[idx].startPoint = imagePt
            case .endPoint: project.annotations[idx].endPoint = imagePt
            default: break
            }
        case .rectangle, .ellipse, .blur:
            let minX = min(origS.x, origE.x), minY = min(origS.y, origE.y)
            let maxX = max(origS.x, origE.x), maxY = max(origS.y, origE.y)
            var newMinX = minX, newMinY = minY, newMaxX = maxX, newMaxY = maxY
            switch handle {
            case .topLeft:     newMinX = min(imagePt.x, maxX - 8); newMinY = min(imagePt.y, maxY - 8)
            case .topCenter:   newMinY = min(imagePt.y, maxY - 8)
            case .topRight:    newMaxX = max(imagePt.x, minX + 8); newMinY = min(imagePt.y, maxY - 8)
            case .middleLeft:  newMinX = min(imagePt.x, maxX - 8)
            case .middleRight: newMaxX = max(imagePt.x, minX + 8)
            case .bottomLeft:  newMinX = min(imagePt.x, maxX - 8); newMaxY = max(imagePt.y, minY + 8)
            case .bottomCenter: newMaxY = max(imagePt.y, minY + 8)
            case .bottomRight: newMaxX = max(imagePt.x, minX + 8); newMaxY = max(imagePt.y, minY + 8)
            default: break
            }
            project.annotations[idx].startPoint = CGPoint(x: newMinX, y: newMinY)
            project.annotations[idx].endPoint = CGPoint(x: newMaxX, y: newMaxY)
        case .brush, .text: break
        }
    }

    // MARK: - Drag handling

    func handleDragChanged(_ value: DragGesture.Value, imageFrame: CGRect) {
        if selectedTool == .select {
            let imagePt = toImagePoint(value.location, imageFrame: imageFrame)

            // First drag event: determine if resize handle, move, or nothing
            if movingAnnotationID == nil && resizingAnnotationID == nil {
                // Check resize handles first (they take priority over body drag)
                if let handle = hitTestResizeHandle(viewPoint: value.startLocation, imageFrame: imageFrame),
                   let sid = selectedAnnotationID,
                   let idx = project.annotations.firstIndex(where: { $0.id == sid }) {
                    pushUndo()
                    resizingAnnotationID = sid
                    activeResizeHandle = handle
                    resizeOriginalStart = project.annotations[idx].startPoint
                    resizeOriginalEnd = project.annotations[idx].endPoint
                } else if let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame) {
                    // Body drag → move
                    guard let idx = project.annotations.firstIndex(where: { $0.id == hitID }) else { return }
                    pushUndo()
                    movingAnnotationID = hitID; selectedAnnotationID = hitID
                    moveStartImagePoint = toImagePoint(value.startLocation, imageFrame: imageFrame)
                    moveOriginalStart = project.annotations[idx].startPoint
                    moveOriginalEnd = project.annotations[idx].endPoint
                    moveOriginalPoints = project.annotations[idx].points
                }
            }

            if let rid = resizingAnnotationID, let handle = activeResizeHandle {
                applyResize(handle: handle, to: imagePt, annotationID: rid)
                return
            }

            if let mid = movingAnnotationID, let origin = moveStartImagePoint,
               let os = moveOriginalStart, let oe = moveOriginalEnd,
               let idx = project.annotations.firstIndex(where: { $0.id == mid }) {
                let dx = imagePt.x - origin.x, dy = imagePt.y - origin.y
                project.annotations[idx].startPoint = CGPoint(x: os.x + dx, y: os.y + dy)
                project.annotations[idx].endPoint = CGPoint(x: oe.x + dx, y: oe.y + dy)
                if let op = moveOriginalPoints, !op.isEmpty {
                    project.annotations[idx].points = op.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                }
            }
            return
        }
        if selectedTool == .text { return }

        let start = toImagePoint(value.startLocation, imageFrame: imageFrame)
        var end = toImagePoint(value.location, imageFrame: imageFrame)
        guard let type = selectedTool.annotationType else { return }

        // Brush: accumulate a freehand path point-by-point
        if type == .brush {
            if currentDrag?.type == .brush {
                currentDrag?.points.append(end)
                currentDrag?.endPoint = end
            } else {
                var a = Annotation(type: .brush, start: start, end: end, color: selectedColor, strokeWidth: strokeWidth)
                a.points = [start, end]
                currentDrag = a
            }
            return
        }

        // Shift: constrain shapes
        let isShift = NSEvent.modifierFlags.contains(.shift)
        if isShift {
            switch type {
            case .rectangle, .ellipse, .blur:
                let size = max(abs(end.x - start.x), abs(end.y - start.y))
                end = CGPoint(x: start.x + size * (end.x >= start.x ? 1 : -1),
                              y: start.y + size * (end.y >= start.y ? 1 : -1))
            case .arrow, .line:
                let dx = end.x - start.x, dy = end.y - start.y
                let angle = atan2(dy, dx)
                let snapped = round(angle / (CGFloat.pi / 4)) * (CGFloat.pi / 4)
                let dist = sqrt(dx*dx + dy*dy)
                end = CGPoint(x: start.x + dist * cos(snapped), y: start.y + dist * sin(snapped))
            default: break
            }
        }

        currentDrag = Annotation(type: type, start: start, end: end, color: selectedColor, strokeWidth: strokeWidth)
    }

    func handleDragEnded(_ value: DragGesture.Value, imageFrame: CGRect) {
        if selectedTool == .select {
            if resizingAnnotationID != nil {
                        if let rid = resizingAnnotationID, project.annotations.first(where: { $0.id == rid })?.type == .blur {
                    rebuildMosaicCache(for: rid)
                }
                resizingAnnotationID = nil; activeResizeHandle = nil; resizeOriginalStart = nil; resizeOriginalEnd = nil
            } else if movingAnnotationID == nil {
                let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame)
                if isDoubleClick(on: hitID, imageFrame: imageFrame) == false {
                    selectedAnnotationID = hitID
                }
            } else if let mid = movingAnnotationID, project.annotations.first(where: { $0.id == mid })?.type == .blur {
                rebuildMosaicCache(for: mid)
            }
            movingAnnotationID = nil; moveStartImagePoint = nil; moveOriginalStart = nil; moveOriginalEnd = nil; moveOriginalPoints = nil
            return
        }
        if selectedTool == .text {
            let dx = abs(value.location.x - value.startLocation.x), dy = abs(value.location.y - value.startLocation.y)
            if dx < 8, dy < 8 {
                if isEditingText { commitText() }
                let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame)
                if isDoubleClick(on: hitID, imageFrame: imageFrame) == false {
                    beginTextEditing(at: value.startLocation, imageFrame: imageFrame)
                }
            }
            return
        }
        guard let annotation = currentDrag else { return }
        if annotation.type == .brush {
            if annotation.points.count > 1 { commitAnnotation(annotation) }
            currentDrag = nil; return
        }
        let dx = abs(annotation.endPoint.x - annotation.startPoint.x)
        let dy = abs(annotation.endPoint.y - annotation.startPoint.y)
        guard dx > 4 || dy > 4 else { currentDrag = nil; return }
        commitAnnotation(annotation); currentDrag = nil
    }

    // MARK: - Canvas rendering

    func drawAnnotations(in context: GraphicsContext, imageFrame: CGRect) {
        let scale = imageFrame.width / max(1, project.imageSize.width)
        let sr = 3 * scale  // shadow radius scaled
        let so = 1 * scale  // shadow offset scaled
        for a in project.annotations where a.type == .blur {
            if a.id == editingAnnotationID { continue }
            drawMosaic(a, in: context, imageFrame: imageFrame)
        }
        for a in project.annotations where a.type != .blur {
            if a.id == editingAnnotationID { continue }
            if a.type == .arrow {
                drawArrowWithShadow(a, in: context, imageFrame: imageFrame, sr: sr, so: so, opacity: 1.0)
            } else {
                context.drawLayer { ctx in
                    ctx.addFilter(.shadow(color: .black.opacity(0.45), radius: sr, x: so, y: so))
                    draw(a, in: ctx, imageFrame: imageFrame, opacity: 1.0)
                }
            }
        }
        if let drag = currentDrag {
            if drag.type == .blur {
                let s = toViewPoint(drag.startPoint, imageFrame: imageFrame)
                let e = toViewPoint(drag.endPoint, imageFrame: imageFrame)
                let r = rectFromPoints(s, e)
                context.fill(Path(r), with: .color(Color.gray.opacity(0.35)))
                context.stroke(Path(r), with: .color(Color.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            } else if drag.type == .arrow {
                drawArrowWithShadow(drag, in: context, imageFrame: imageFrame, sr: sr, so: so, opacity: 0.5)
            } else {
                context.drawLayer { ctx in
                    ctx.addFilter(.shadow(color: .black.opacity(0.45), radius: sr, x: so, y: so))
                    draw(drag, in: ctx, imageFrame: imageFrame, opacity: 0.5)
                }
            }
        }
        if selectedTool == .select {
            if let sid = selectedAnnotationID, movingAnnotationID == nil {
                drawHighlight(for: sid, in: context, imageFrame: imageFrame, selected: true)
            }
            if let hid = hoveredAnnotationID, hid != selectedAnnotationID, movingAnnotationID == nil {
                drawHighlight(for: hid, in: context, imageFrame: imageFrame, selected: false)
            }
        }
    }

    private func drawMosaic(_ annotation: Annotation, in context: GraphicsContext, imageFrame: CGRect) {
        guard let cache = mosaicCache[annotation.id] else { return }
        let ir = cache.imgRect
        // Pre-compute affine transform to avoid per-block toViewPoint calls
        let sz = project.imageSize
        let scaleX = imageFrame.width / max(1, sz.width)
        let scaleY = imageFrame.height / max(1, sz.height)
        let offX = imageFrame.minX, offY = imageFrame.minY
        for row in 0..<cache.rows {
            for col in 0..<cache.cols {
                let c = cache.colors[row * cache.cols + col]
                let bx = ir.minX + CGFloat(col) * cache.blockSize
                let by = ir.minY + CGFloat(row) * cache.blockSize
                let bw = min(cache.blockSize, ir.maxX - bx)
                let bh = min(cache.blockSize, ir.maxY - by)
                let vx = offX + bx * scaleX, vy = offY + by * scaleY
                let vw = bw * scaleX, vh = bh * scaleY
                context.fill(Path(CGRect(x: vx, y: vy, width: vw, height: vh)),
                             with: .color(Color(red: c.r, green: c.g, blue: c.b)))
            }
        }
    }

    private func drawHighlight(for id: UUID, in context: GraphicsContext, imageFrame: CGRect, selected: Bool) {
        guard let a = project.annotations.first(where: { $0.id == id }) else { return }

        let selectionPath: Path
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let scale = imageFrame.width / max(1, project.imageSize.width)
        let pad = a.strokeWidth * scale / 2 + 2
        switch a.type {
        case .rectangle, .blur:
            selectionPath = Path(rectFromPoints(s, e).insetBy(dx: -pad, dy: -pad))
        case .ellipse:
            selectionPath = Path(ellipseIn: rectFromPoints(s, e).insetBy(dx: -pad, dy: -pad))
        case .arrow:
            let headLen = arrowHeadLength(strokeWidth: a.strokeWidth * scale, arrowLength: hypot(e.x - s.x, e.y - s.y))
            selectionPath = Path(rectFromPoints(s, e).insetBy(dx: -headLen - pad, dy: -pad))
        case .line:
            selectionPath = Path(rectFromPoints(s, e).insetBy(dx: -pad, dy: -pad))
        case .brush:
            let vpts = a.points.map { toViewPoint($0, imageFrame: imageFrame) }
            selectionPath = Path(pathBounds(vpts).insetBy(dx: -pad, dy: -pad))
        case .text:
            let tw = a.textWidth * scale
            let th = a.estimatedTextHeight * scale
            selectionPath = Path(CGRect(x: s.x - 2, y: s.y - 2, width: tw + 4, height: th + 4))
        }

        let opacity: Double = selected ? 1.0 : 0.6
        if !selectionPath.isEmpty {
            context.stroke(selectionPath, with: .color(Color.accentColor.opacity(opacity)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }

        if selected {
            let handles = resizeHandlePositions(for: a, imageFrame: imageFrame)
            for (handle, pos) in handles {
                let isActive = handle == activeResizeHandle
                let isHovered = handle == hoveredResizeHandle
                let dotSize: CGFloat = 8
                let dotRect = CGRect(x: pos.x - dotSize / 2, y: pos.y - dotSize / 2, width: dotSize, height: dotSize)

                let fillColor: Color = isActive ? .accentColor : isHovered ? Color.accentColor.opacity(0.15) : .white
                let strokeColor: Color = isActive ? .white : .accentColor
                let ellipse = Path(ellipseIn: dotRect)
                context.fill(ellipse, with: .color(fillColor))
                context.stroke(ellipse, with: .color(strokeColor), lineWidth: 1.5)
            }
        }
    }

    private func draw(_ a: Annotation, in context: GraphicsContext, imageFrame: CGRect, opacity: Double) {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let color = a.color.opacity(opacity)
        let scale = imageFrame.width / max(1, project.imageSize.width)
        let lw = a.strokeWidth * scale
        let r = rectFromPoints(s, e)
        switch a.type {
        case .rectangle:
            context.stroke(Path(r), with: .color(color), lineWidth: lw)
        case .ellipse:
            context.stroke(Path(ellipseIn: r), with: .color(color), lineWidth: lw)
        case .line:
            var p = Path(); p.move(to: s); p.addLine(to: e)
            context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        case .brush:
            guard a.points.count > 1 else { break }
            var p = Path()
            p.move(to: toViewPoint(a.points[0], imageFrame: imageFrame))
            for pt in a.points.dropFirst() { p.addLine(to: toViewPoint(pt, imageFrame: imageFrame)) }
            context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        case .arrow: break // arrows routed to drawArrowWithShadow
        case .text:
            if !a.text.isEmpty {
                let fs = a.fontSize * scale
                let tw = a.textWidth * scale
                let resolved = Text(a.text).font(.system(size: fs, weight: .semibold)).foregroundStyle(color)
                context.draw(resolved, in: CGRect(x: s.x, y: s.y, width: tw, height: .greatestFiniteMagnitude))
            }
        case .blur: break
        }
    }

    /// Draws an arrow annotation: line with shadow, filled head without shadow
    private func drawArrowWithShadow(_ a: Annotation, in context: GraphicsContext, imageFrame: CGRect, sr: CGFloat, so: CGFloat, opacity: Double) {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let color = a.color.opacity(opacity)
        let scale = imageFrame.width / max(1, project.imageSize.width)
        let lw = a.strokeWidth * scale
        let dx = e.x - s.x, dy = e.y - s.y
        guard dx * dx + dy * dy > 0 else { return }

        let hl = arrowHeadLength(strokeWidth: lw, arrowLength: hypot(dx, dy))
        let angle = atan2(dy, dx)
        let shortenedEnd = CGPoint(x: e.x - hl * 0.5 * cos(angle), y: e.y - hl * 0.5 * sin(angle))
        let (p1, p2) = arrowHeadPoints(from: s, to: e, headLength: hl)

        // Line with shadow
        context.drawLayer { ctx in
            ctx.addFilter(.shadow(color: .black.opacity(0.45), radius: sr, x: so, y: so))
            var line = Path(); line.move(to: s); line.addLine(to: shortenedEnd)
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        }
        // Filled head without shadow
        var head = Path(); head.move(to: e); head.addLine(to: p1); head.addLine(to: p2); head.closeSubpath()
        context.fill(head, with: .color(color))
    }

    /// Computes arrowhead triangle points for a given line
    private func arrowHeadPoints(from s: CGPoint, to e: CGPoint, headLength: CGFloat) -> (CGPoint, CGPoint) {
        let dx = e.x - s.x, dy = e.y - s.y
        let angle = atan2(dy, dx)
        let ha = arrowHeadHalfAngle
        return (
            CGPoint(x: e.x - headLength * cos(angle - ha), y: e.y - headLength * sin(angle - ha)),
            CGPoint(x: e.x - headLength * cos(angle + ha), y: e.y - headLength * sin(angle + ha))
        )
    }

    // MARK: - Coordinate mapping

    func toImagePoint(_ viewPoint: CGPoint, imageFrame: CGRect) -> CGPoint {
        let sz = project.imageSize
        guard imageFrame.width > 0, imageFrame.height > 0 else { return viewPoint }
        return CGPoint(x: (viewPoint.x - imageFrame.minX) * (sz.width / imageFrame.width),
                       y: (viewPoint.y - imageFrame.minY) * (sz.height / imageFrame.height))
    }

    func toViewPoint(_ ip: CGPoint, imageFrame: CGRect) -> CGPoint {
        let sz = project.imageSize
        guard sz.width > 0, sz.height > 0 else { return ip }
        return CGPoint(x: imageFrame.minX + ip.x * (imageFrame.width / sz.width),
                       y: imageFrame.minY + ip.y * (imageFrame.height / sz.height))
    }

    // MARK: - CG Export

    /// Compute bounding box of image + all annotations in image-space coordinates
    private func exportBounds() -> CGRect {
        var bounds = CGRect(origin: .zero, size: project.imageSize)
        let pad: CGFloat = 10 // extra padding for stroke width / arrowheads
        for a in project.annotations {
            let aBounds: CGRect
            switch a.type {
            case .rectangle, .ellipse, .blur, .brush:
                aBounds = a.boundingRect.insetBy(dx: -a.strokeWidth - pad, dy: -a.strokeWidth - pad)
            case .arrow:
                let headLen = arrowHeadLength(strokeWidth: a.strokeWidth,
                                              arrowLength: hypot(a.endPoint.x - a.startPoint.x, a.endPoint.y - a.startPoint.y))
                aBounds = a.boundingRect.insetBy(dx: -headLen - a.strokeWidth - pad, dy: -headLen - a.strokeWidth - pad)
            case .line:
                let r = a.boundingRect
                aBounds = CGRect(x: r.minX, y: r.minY, width: max(r.width, 1), height: max(r.height, 1))
                    .insetBy(dx: -a.strokeWidth - pad, dy: -a.strokeWidth - pad)
            case .text:
                aBounds = CGRect(x: a.startPoint.x - pad, y: a.startPoint.y - pad,
                                 width: a.textWidth + pad * 2, height: a.estimatedTextHeight + pad * 2)
            }
            bounds = bounds.union(aBounds)
        }
        return bounds
    }

    func exportToBitmap() -> NSBitmapImageRep? {
        let bounds = exportBounds()
        let w = Int(ceil(bounds.width)), h = Int(ceil(bounds.height))
        guard w > 0, h > 0 else { return nil }
        let ox = -bounds.minX, oy = -bounds.minY

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: w * 4, space: cs,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        // Flip to top-left origin (matches image-space coordinates)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        // Draw source image (CGImage.draw needs un-flip)
        ctx.saveGState()
        ctx.translateBy(x: ox, y: oy + project.imageSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(project.image, in: CGRect(origin: .zero, size: project.imageSize))
        ctx.restoreGState()

        // Set up NSGraphicsContext for text drawing
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let offset = CGPoint(x: ox, y: oy)
        for a in project.annotations where a.type == .blur {
            exportAnnotation(a, in: ctx, offset: offset)
        }
        for a in project.annotations where a.type != .blur {
            exportAnnotation(a, in: ctx, offset: offset)
        }

        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: w, height: h)
        return rep
    }

    // All coordinates in top-left (flipped) space — same as image space + offset
    private func exportAnnotation(_ a: Annotation, in ctx: CGContext, offset: CGPoint) {
        ctx.saveGState()
        let sx = a.startPoint.x + offset.x, sy = a.startPoint.y + offset.y
        let ex = a.endPoint.x + offset.x, ey = a.endPoint.y + offset.y

        if a.type == .blur {
            exportMosaic(a, in: ctx, offset: offset)
            ctx.restoreGState(); return
        }

        ctx.setShadow(offset: CGSize(width: 1, height: 1), blur: 3, color: CGColor(gray: 0, alpha: 0.4))
        let cc = NSColor(a.color).cgColor
        ctx.setStrokeColor(cc); ctx.setLineWidth(a.strokeWidth); ctx.setLineCap(.round)

        let r = rectFromPoints(CGPoint(x: sx, y: sy), CGPoint(x: ex, y: ey))
        switch a.type {
        case .rectangle:
            ctx.stroke(r)
        case .ellipse:
            ctx.strokeEllipse(in: r)
        case .line:
            ctx.move(to: CGPoint(x: sx, y: sy)); ctx.addLine(to: CGPoint(x: ex, y: ey)); ctx.strokePath()
        case .brush:
            guard a.points.count > 1 else { break }
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: a.points[0].x + offset.x, y: a.points[0].y + offset.y))
            for pt in a.points.dropFirst() { ctx.addLine(to: CGPoint(x: pt.x + offset.x, y: pt.y + offset.y)) }
            ctx.strokePath()
        case .arrow:
            let dx = ex-sx, dy = ey-sy; guard dx*dx+dy*dy > 0 else { break }
            let hl = arrowHeadLength(strokeWidth: a.strokeWidth, arrowLength: hypot(dx, dy))
            let ang = atan2(dy, dx)
            let shortenedEx = ex - hl * 0.5 * cos(ang)
            let shortenedEy = ey - hl * 0.5 * sin(ang)
            ctx.move(to: CGPoint(x: sx, y: sy)); ctx.addLine(to: CGPoint(x: shortenedEx, y: shortenedEy)); ctx.strokePath()
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 0)
            let s = CGPoint(x: sx, y: sy), e = CGPoint(x: ex, y: ey)
            let (p1, p2) = arrowHeadPoints(from: s, to: e, headLength: hl)
            ctx.setFillColor(cc)
            ctx.move(to: e); ctx.addLine(to: p1); ctx.addLine(to: p2); ctx.closePath()
            ctx.fillPath()
            ctx.restoreGState()
        case .text:
            if !a.text.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: a.fontSize, weight: .semibold),
                    .foregroundColor: NSColor(a.color)
                ]
                let drawRect = NSRect(x: sx, y: sy, width: a.textWidth, height: 10000)
                (a.text as NSString).draw(in: drawRect, withAttributes: attrs)
            }
        case .blur: break
        }
        ctx.restoreGState()
    }

    private func exportMosaic(_ a: Annotation, in ctx: CGContext, offset: CGPoint) {
        if mosaicCache[a.id] == nil { cacheMosaic(for: a) }
        guard let cache = mosaicCache[a.id] else { return }
        for row in 0..<cache.rows {
            for col in 0..<cache.cols {
                let c = cache.colors[row * cache.cols + col]
                let bx = cache.imgRect.minX + CGFloat(col) * cache.blockSize + offset.x
                let by = cache.imgRect.minY + CGFloat(row) * cache.blockSize + offset.y
                let bw = min(cache.blockSize, cache.imgRect.maxX + offset.x - bx)
                let bh = min(cache.blockSize, cache.imgRect.maxY + offset.y - by)
                ctx.setFillColor(CGColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1.0))
                ctx.fill(CGRect(x: bx, y: by, width: bw, height: bh))
            }
        }
    }
}
