import SwiftUI
import AppKit
import Observation


/// Lightweight annotation overlay for video editor.
/// Reuses the same drawing approach as AnnotationViewModel but works with video dimensions
/// and filters annotations by current playback time.
@Observable
final class VideoAnnotationViewModel {
    /// Owned annotation array. Synced to/from VideoProject by the view layer.
    var annotations: [Annotation] = [] {
        didSet { _cachedVisible = nil; drawVersion &+= 1 }
    }
    var videoSize: CGSize

    var selectedTool: AnnotationTool = .arrow
    var selectedColor: Color = .red
    var strokeWidth: CGFloat = 8
    var currentDrag: Annotation? { didSet { drawVersion &+= 1 } }
    var currentTime: Double = 0 { didSet { if abs(currentTime - oldValue) > 0.01 { _cachedVisible = nil; drawVersion &+= 1 } } }
    var duration: Double = 0

    var isEditingText = false
    var textEditPosition: CGPoint = .zero
    var textEditImagePosition: CGPoint = .zero
    var textEditContent: String = ""
    var textEditWidth: CGFloat = 200
    var textEditSessionID: UUID = UUID()

    var hoveredAnnotationID: UUID? { didSet { drawVersion &+= 1 } }
    var selectedAnnotationID: UUID? { didSet { drawVersion &+= 1 } }
    var movingAnnotationID: UUID?
    var editingAnnotationID: UUID?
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

    /// Cached visible annotations, invalidated when annotations or currentTime change.
    @ObservationIgnored private var _cachedVisible: [Annotation]?
    @ObservationIgnored private var _cachedVisibleTime: Double = -.infinity
    @ObservationIgnored private var _cachedVisibleCount: Int = -1

    /// Incremented on every mutation to force Canvas redraws.
    var drawVersion: Int = 0

    /// Samples the video frame (oriented to `videoSize`, top-left origin) at a
    /// timeline second. Set by the editor view, which owns the asset/player.
    @ObservationIgnored var frameProvider: ((Double) async -> CGImage?)?
    /// Pixelated redaction patch per blur annotation, sampled from its frame.
    @ObservationIgnored private var mosaicImages: [UUID: CGImage] = [:]

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(videoSize: CGSize) {
        self.videoSize = videoSize
    }

    // MARK: - Visible annotations at current time

    var visibleAnnotations: [Annotation] {
        let count = annotations.count
        if let cached = _cachedVisible,
           _cachedVisibleTime == currentTime,
           _cachedVisibleCount == count {
            return cached
        }
        let result = annotations.filter { $0.isVisible(at: currentTime) }
        _cachedVisible = result
        _cachedVisibleTime = currentTime
        _cachedVisibleCount = count
        return result
    }

    // MARK: - Undo/Redo

    func undo() {
        guard !undoStack.isEmpty else { return }
        redoStack.append(annotations)
        annotations = undoStack.removeLast()
        regenerateAllMosaics()
    }

    func redo() {
        guard !redoStack.isEmpty else { return }
        undoStack.append(annotations)
        if undoStack.count > 50 { undoStack.removeFirst() }
        annotations = redoStack.removeLast()
        regenerateAllMosaics()
    }

    // MARK: - Mosaic (video redaction)

    func mosaicImage(for id: UUID) -> CGImage? { mosaicImages[id] }

    /// Rebuild one blur annotation's pixelated patch from its sampled frame.
    func regenerateMosaic(for id: UUID) {
        guard let a = annotations.first(where: { $0.id == id }), a.type == .blur,
              let provider = frameProvider else { return }
        let rect = a.boundingRect
        let bs = max(8, a.strokeWidth * 2)
        let time = a.mosaicTime ?? a.timeStart ?? 0
        Task { @MainActor in
            guard let frame = await provider(time),
                  let img = makeMosaicImage(from: frame, rect: rect, blockSize: bs) else { return }
            mosaicImages[id] = img
            drawVersion &+= 1
        }
    }

    /// Rebuild every blur patch — after undo/redo or when the frame source appears.
    func regenerateAllMosaics() {
        mosaicImages.removeAll()
        for a in annotations where a.type == .blur { regenerateMosaic(for: a.id) }
    }

    private func pushUndo() {
        undoStack.append(annotations)
        redoStack.removeAll()
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    func deleteSelected() {
        guard let id = selectedAnnotationID else { return }
        pushUndo()
        annotations.removeAll { $0.id == id }
        mosaicImages.removeValue(forKey: id)
        selectedAnnotationID = nil
    }

    func clearAll() {
        guard !annotations.isEmpty else { return }
        pushUndo()
        annotations.removeAll()
        mosaicImages.removeAll()
        selectedAnnotationID = nil
    }

    private func commitAnnotation(_ annotation: Annotation) {
        var a = annotation
        a.startPoint = clampToVideo(a.startPoint)
        a.endPoint = clampToVideo(a.endPoint)
        if !a.points.isEmpty { a.points = a.points.map { clampToVideo($0) } }
        a.timeStart = 0
        a.timeEnd = duration  // default to full timeline
        if a.type == .blur { a.mosaicTime = currentTime }
        pushUndo()
        annotations.append(a)
        if a.type == .blur { regenerateMosaic(for: a.id) }
    }

    // MARK: - Text editing

    var textFontSize: CGFloat { max(28, strokeWidth * 4) }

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
        guard let idx = annotations.firstIndex(where: { $0.id == annotationID }),
              annotations[idx].type == .text else { return }
        let a = annotations[idx]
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
            if let idx = annotations.firstIndex(where: { $0.id == editID }) {
                pushUndo()
                if textEditContent.isEmpty {
                    annotations.remove(at: idx)
                } else {
                    annotations[idx].text = textEditContent
                    annotations[idx].textWidth = textEditWidth
                    annotations[idx].strokeWidth = strokeWidth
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

    // MARK: - Hit testing

    func hitTest(viewPoint: CGPoint, imageFrame: CGRect) -> UUID? {
        let pt = toImagePoint(viewPoint, imageFrame: imageFrame)
        for a in visibleAnnotations.reversed() {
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
           annotations.first(where: { $0.id == hitID })?.type == .text {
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

    // MARK: - Resize handles

    func resizeHandlePositions(for a: Annotation, imageFrame: CGRect) -> [(ResizeHandle, CGPoint)] {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        switch a.type {
        case .arrow, .line:
            return [(.startPoint, s), (.endPoint, e)]
        case .rectangle, .ellipse, .blur:
            let minX = min(s.x, e.x), minY = min(s.y, e.y)
            let maxX = max(s.x, e.x), maxY = max(s.y, e.y)
            let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
            return [
                (.topLeft, CGPoint(x: minX, y: minY)), (.topCenter, CGPoint(x: midX, y: minY)), (.topRight, CGPoint(x: maxX, y: minY)),
                (.middleLeft, CGPoint(x: minX, y: midY)), (.middleRight, CGPoint(x: maxX, y: midY)),
                (.bottomLeft, CGPoint(x: minX, y: maxY)), (.bottomCenter, CGPoint(x: midX, y: maxY)), (.bottomRight, CGPoint(x: maxX, y: maxY)),
            ]
        case .brush, .text: return []
        }
    }

    func updateHover(at viewPoint: CGPoint, imageFrame: CGRect) -> NSCursor {
        let handle = hitTestResizeHandle(viewPoint: viewPoint, imageFrame: imageFrame)
        if hoveredResizeHandle != handle { hoveredResizeHandle = handle }
        if let handle {
            if hoveredAnnotationID != nil { hoveredAnnotationID = nil }
            switch handle {
            case .startPoint, .endPoint, .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
            case .topCenter, .bottomCenter: return .resizeUpDown
            case .middleLeft, .middleRight: return .resizeLeftRight
            }
        }
        let hitID = hitTest(viewPoint: viewPoint, imageFrame: imageFrame)
        if hoveredAnnotationID != hitID { hoveredAnnotationID = hitID }
        if movingAnnotationID != nil || activeResizeHandle != nil { return .closedHand }
        if hitID != nil { return .openHand }
        return .arrow
    }

    func hitTestResizeHandle(viewPoint: CGPoint, imageFrame: CGRect) -> ResizeHandle? {
        guard let sid = selectedAnnotationID,
              let a = annotations.first(where: { $0.id == sid }) else { return nil }
        for (handle, pos) in resizeHandlePositions(for: a, imageFrame: imageFrame) {
            if hypot(viewPoint.x - pos.x, viewPoint.y - pos.y) <= 10 { return handle }
        }
        return nil
    }

    func applyResize(handle: ResizeHandle, to rawPt: CGPoint, annotationID: UUID) {
        guard let idx = annotations.firstIndex(where: { $0.id == annotationID }),
              let origS = resizeOriginalStart, let origE = resizeOriginalEnd else { return }
        let imagePt = clampToVideo(rawPt)
        let a = annotations[idx]
        switch a.type {
        case .arrow, .line:
            switch handle {
            case .startPoint: annotations[idx].startPoint = imagePt
            case .endPoint: annotations[idx].endPoint = imagePt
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
            annotations[idx].startPoint = CGPoint(x: newMinX, y: newMinY)
            annotations[idx].endPoint = CGPoint(x: newMaxX, y: newMaxY)
        case .brush, .text: break
        }
    }

    // MARK: - Drag handling

    func handleDragChanged(_ value: DragGesture.Value, imageFrame: CGRect) {
        if selectedTool == .select {
            let imagePt = toImagePoint(value.location, imageFrame: imageFrame)
            if movingAnnotationID == nil && resizingAnnotationID == nil {
                if let handle = hitTestResizeHandle(viewPoint: value.startLocation, imageFrame: imageFrame),
                   let sid = selectedAnnotationID,
                   let idx = annotations.firstIndex(where: { $0.id == sid }) {
                    pushUndo()
                    resizingAnnotationID = sid; activeResizeHandle = handle
                    resizeOriginalStart = annotations[idx].startPoint
                    resizeOriginalEnd = annotations[idx].endPoint
                } else if let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame) {
                    guard let idx = annotations.firstIndex(where: { $0.id == hitID }) else { return }
                    pushUndo()
                    movingAnnotationID = hitID; selectedAnnotationID = hitID
                    moveStartImagePoint = toImagePoint(value.startLocation, imageFrame: imageFrame)
                    moveOriginalStart = annotations[idx].startPoint
                    moveOriginalEnd = annotations[idx].endPoint
                    moveOriginalPoints = annotations[idx].points
                }
            }
            if let rid = resizingAnnotationID, let handle = activeResizeHandle {
                applyResize(handle: handle, to: imagePt, annotationID: rid); return
            }
            if let mid = movingAnnotationID, let origin = moveStartImagePoint,
               let os = moveOriginalStart, let oe = moveOriginalEnd,
               let idx = annotations.firstIndex(where: { $0.id == mid }) {
                let dx = imagePt.x - origin.x, dy = imagePt.y - origin.y
                let newStart = CGPoint(x: os.x + dx, y: os.y + dy)
                let newEnd = CGPoint(x: oe.x + dx, y: oe.y + dy)
                // Clamp the entire shape within video bounds (use the freehand path bounds for brush)
                let translatedPoints = moveOriginalPoints.map { $0.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
                let bounds = translatedPoints.map { pathBounds($0) } ?? rectFromPoints(newStart, newEnd)
                var ox: CGFloat = 0, oy: CGFloat = 0
                if bounds.minX < 0 { ox = -bounds.minX }
                else if bounds.maxX > videoSize.width { ox = videoSize.width - bounds.maxX }
                if bounds.minY < 0 { oy = -bounds.minY }
                else if bounds.maxY > videoSize.height { oy = videoSize.height - bounds.maxY }
                annotations[idx].startPoint = CGPoint(x: newStart.x + ox, y: newStart.y + oy)
                annotations[idx].endPoint = CGPoint(x: newEnd.x + ox, y: newEnd.y + oy)
                if let tp = translatedPoints, !tp.isEmpty {
                    annotations[idx].points = tp.map { CGPoint(x: $0.x + ox, y: $0.y + oy) }
                }
            }
            return
        }
        if selectedTool == .text { return }
        let start = clampToVideo(toImagePoint(value.startLocation, imageFrame: imageFrame))
        var end = clampToVideo(toImagePoint(value.location, imageFrame: imageFrame))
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
            if let rid = resizingAnnotationID {
                if annotations.first(where: { $0.id == rid })?.type == .blur { regenerateMosaic(for: rid) }
                resizingAnnotationID = nil; activeResizeHandle = nil; resizeOriginalStart = nil; resizeOriginalEnd = nil
            } else if movingAnnotationID == nil {
                let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame)
                if !isDoubleClick(on: hitID, imageFrame: imageFrame) { selectedAnnotationID = hitID }
            }
            if let mid = movingAnnotationID, annotations.first(where: { $0.id == mid })?.type == .blur {
                regenerateMosaic(for: mid)
            }
            movingAnnotationID = nil; moveStartImagePoint = nil; moveOriginalStart = nil; moveOriginalEnd = nil; moveOriginalPoints = nil
            return
        }
        if selectedTool == .text {
            let dx = abs(value.location.x - value.startLocation.x), dy = abs(value.location.y - value.startLocation.y)
            if dx < 8, dy < 8 {
                if isEditingText { commitText() }
                let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame)
                if !isDoubleClick(on: hitID, imageFrame: imageFrame) {
                    beginTextEditing(at: value.startLocation, imageFrame: imageFrame)
                }
            }
            return
        }
        guard let annotation = currentDrag else {
            // No drag produced — treat as a click. Select annotation under cursor.
            let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame)
            if hitID != nil { selectedAnnotationID = hitID }
            return
        }
        if annotation.type == .brush {
            if annotation.points.count > 1 { commitAnnotation(annotation) }
            currentDrag = nil; return
        }
        let dx = abs(annotation.endPoint.x - annotation.startPoint.x)
        let dy = abs(annotation.endPoint.y - annotation.startPoint.y)
        guard dx > 4 || dy > 4 else {
            currentDrag = nil
            // Too small to be a shape — treat as click, select annotation under cursor.
            let hitID = hitTest(viewPoint: value.startLocation, imageFrame: imageFrame)
            if hitID != nil { selectedAnnotationID = hitID }
            return
        }
        commitAnnotation(annotation); currentDrag = nil
    }

    // MARK: - Drawing

    func drawAnnotations(in context: GraphicsContext, imageFrame: CGRect) {
        let scale = imageFrame.width / max(1, videoSize.width)
        let sr = 3 * scale, so = 1 * scale
        let visible = visibleAnnotations  // single call, cached
        let editID = editingAnnotationID

        // Pass 1: blur annotations (no shadow needed)
        for a in visible where a.type == .blur && a.id != editID {
            drawSimple(a, in: context, imageFrame: imageFrame, opacity: 1.0)
        }

        // Pass 2: non-blur annotations in a single shadow layer to avoid per-annotation layer allocation
        let nonBlur = visible.filter { $0.type != .blur && $0.id != editID }
        if !nonBlur.isEmpty {
            context.drawLayer { ctx in
                ctx.addFilter(.shadow(color: .black.opacity(0.45), radius: sr, x: so, y: so))
                for a in nonBlur {
                    if a.type == .arrow {
                        drawArrowBody(a, in: ctx, imageFrame: imageFrame, opacity: 1.0)
                    } else {
                        drawSimple(a, in: ctx, imageFrame: imageFrame, opacity: 1.0)
                    }
                }
            }
            // Arrow heads drawn outside the shadow layer so they don't get double-shadowed
            for a in nonBlur where a.type == .arrow {
                drawArrowHead(a, in: context, imageFrame: imageFrame, opacity: 1.0)
            }
        }

        // Active drag preview
        if let drag = currentDrag {
            if drag.type == .blur {
                let s = toViewPoint(drag.startPoint, imageFrame: imageFrame)
                let e = toViewPoint(drag.endPoint, imageFrame: imageFrame)
                let r = rectFromPoints(s, e)
                context.fill(Path(r), with: .color(Color.gray.opacity(0.35)))
            } else {
                context.drawLayer { ctx in
                    ctx.addFilter(.shadow(color: .black.opacity(0.45), radius: sr, x: so, y: so))
                    if drag.type == .arrow {
                        drawArrowBody(drag, in: ctx, imageFrame: imageFrame, opacity: 0.5)
                    } else {
                        drawSimple(drag, in: ctx, imageFrame: imageFrame, opacity: 0.5)
                    }
                }
                if drag.type == .arrow {
                    drawArrowHead(drag, in: context, imageFrame: imageFrame, opacity: 0.5)
                }
            }
        }

        // Selection / hover highlights
        if selectedTool == .select {
            if let sid = selectedAnnotationID, movingAnnotationID == nil {
                drawHighlight(for: sid, in: context, imageFrame: imageFrame, selected: true)
            }
            if let hid = hoveredAnnotationID, hid != selectedAnnotationID, movingAnnotationID == nil {
                drawHighlight(for: hid, in: context, imageFrame: imageFrame, selected: false)
            }
        }
    }

    private func drawSimple(_ a: Annotation, in context: GraphicsContext, imageFrame: CGRect, opacity: Double) {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let color = a.color.opacity(opacity)
        let scale = imageFrame.width / max(1, videoSize.width)
        let lw = a.strokeWidth * scale
        let r = rectFromPoints(s, e)
        switch a.type {
        case .rectangle: context.stroke(Path(r), with: .color(color), lineWidth: lw)
        case .ellipse: context.stroke(Path(ellipseIn: r), with: .color(color), lineWidth: lw)
        case .line:
            var p = Path(); p.move(to: s); p.addLine(to: e)
            context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        case .brush:
            guard a.points.count > 1 else { break }
            var p = Path()
            p.move(to: toViewPoint(a.points[0], imageFrame: imageFrame))
            for pt in a.points.dropFirst() { p.addLine(to: toViewPoint(pt, imageFrame: imageFrame)) }
            context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        case .arrow: break
        case .text:
            if !a.text.isEmpty {
                let fs = a.fontSize * scale
                let tw = a.textWidth * scale
                let resolved = Text(a.text).font(.system(size: fs, weight: .semibold)).foregroundStyle(color)
                context.draw(resolved, in: CGRect(x: s.x, y: s.y, width: tw, height: .greatestFiniteMagnitude))
            }
        case .blur:
            if let img = mosaicImages[a.id] {
                context.draw(Image(decorative: img, scale: 1), in: r)
            } else {
                // Frame not sampled yet — opaque cover so nothing leaks meanwhile.
                context.fill(Path(r), with: .color(Color.gray.opacity(0.6 * opacity)))
            }
        }
    }

    /// Draws the arrow shaft (line only). Intended to be called inside a shadow layer.
    private func drawArrowBody(_ a: Annotation, in context: GraphicsContext, imageFrame: CGRect, opacity: Double) {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let color = a.color.opacity(opacity)
        let scale = imageFrame.width / max(1, videoSize.width)
        let lw = a.strokeWidth * scale
        let dx = e.x - s.x, dy = e.y - s.y
        guard dx * dx + dy * dy > 0 else { return }
        let hl = arrowHeadLength(strokeWidth: lw, arrowLength: hypot(dx, dy))
        let angle = atan2(dy, dx)
        let shortenedEnd = CGPoint(x: e.x - hl * 0.5 * cos(angle), y: e.y - hl * 0.5 * sin(angle))
        var line = Path(); line.move(to: s); line.addLine(to: shortenedEnd)
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
    }

    /// Draws the arrow head (triangle). Called outside the shadow layer.
    private func drawArrowHead(_ a: Annotation, in context: GraphicsContext, imageFrame: CGRect, opacity: Double) {
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let color = a.color.opacity(opacity)
        let scale = imageFrame.width / max(1, videoSize.width)
        let lw = a.strokeWidth * scale
        let dx = e.x - s.x, dy = e.y - s.y
        guard dx * dx + dy * dy > 0 else { return }
        let hl = arrowHeadLength(strokeWidth: lw, arrowLength: hypot(dx, dy))
        let angle = atan2(dy, dx)
        let ha = arrowHeadHalfAngle
        let p1 = CGPoint(x: e.x - hl * cos(angle - ha), y: e.y - hl * sin(angle - ha))
        let p2 = CGPoint(x: e.x - hl * cos(angle + ha), y: e.y - hl * sin(angle + ha))
        var head = Path(); head.move(to: e); head.addLine(to: p1); head.addLine(to: p2); head.closeSubpath()
        context.fill(head, with: .color(color))
    }

    private func drawHighlight(for id: UUID, in context: GraphicsContext, imageFrame: CGRect, selected: Bool) {
        guard let a = annotations.first(where: { $0.id == id }) else { return }
        let s = toViewPoint(a.startPoint, imageFrame: imageFrame)
        let e = toViewPoint(a.endPoint, imageFrame: imageFrame)
        let scale = imageFrame.width / max(1, videoSize.width)
        let pad = a.strokeWidth * scale / 2 + 2
        let selectionPath: Path
        switch a.type {
        case .rectangle, .blur: selectionPath = Path(rectFromPoints(s, e).insetBy(dx: -pad, dy: -pad))
        case .ellipse: selectionPath = Path(ellipseIn: rectFromPoints(s, e).insetBy(dx: -pad, dy: -pad))
        case .arrow:
            let headLen = arrowHeadLength(strokeWidth: a.strokeWidth * scale, arrowLength: hypot(e.x - s.x, e.y - s.y))
            selectionPath = Path(rectFromPoints(s, e).insetBy(dx: -headLen - pad, dy: -pad))
        case .line: selectionPath = Path(rectFromPoints(s, e).insetBy(dx: -pad, dy: -pad))
        case .brush:
            let vpts = a.points.map { toViewPoint($0, imageFrame: imageFrame) }
            selectionPath = Path(pathBounds(vpts).insetBy(dx: -pad, dy: -pad))
        case .text:
            let tw = a.textWidth * scale; let th = a.estimatedTextHeight * scale
            selectionPath = Path(CGRect(x: s.x - 2, y: s.y - 2, width: tw + 4, height: th + 4))
        }
        let opacity: Double = selected ? 1.0 : 0.6
        context.stroke(selectionPath, with: .color(Color.accentColor.opacity(opacity)),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        if selected {
            for (handle, pos) in resizeHandlePositions(for: a, imageFrame: imageFrame) {
                let isActive = handle == activeResizeHandle
                let isHovered = handle == hoveredResizeHandle
                let dotRect = CGRect(x: pos.x - 4, y: pos.y - 4, width: 8, height: 8)
                let fillColor: Color = isActive ? .accentColor : isHovered ? Color.accentColor.opacity(0.15) : .white
                let strokeColor: Color = isActive ? .white : .accentColor
                let ellipse = Path(ellipseIn: dotRect)
                context.fill(ellipse, with: .color(fillColor))
                context.stroke(ellipse, with: .color(strokeColor), lineWidth: 1.5)
            }
        }
    }

    // MARK: - Coordinate mapping

    func toImagePoint(_ viewPoint: CGPoint, imageFrame: CGRect) -> CGPoint {
        guard imageFrame.width > 0, imageFrame.height > 0 else { return viewPoint }
        return CGPoint(x: (viewPoint.x - imageFrame.minX) * (videoSize.width / imageFrame.width),
                       y: (viewPoint.y - imageFrame.minY) * (videoSize.height / imageFrame.height))
    }

    func toViewPoint(_ ip: CGPoint, imageFrame: CGRect) -> CGPoint {
        guard videoSize.width > 0, videoSize.height > 0 else { return ip }
        return CGPoint(x: imageFrame.minX + ip.x * (imageFrame.width / videoSize.width),
                       y: imageFrame.minY + ip.y * (imageFrame.height / videoSize.height))
    }

    /// Clamp a point to stay within the video bounds (0,0)-(videoSize).
    private func clampToVideo(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(videoSize.width, pt.x)),
                y: max(0, min(videoSize.height, pt.y)))
    }
}
