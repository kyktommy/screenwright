import AVFoundation
import AppKit
import SwiftUI

enum VideoExportFormat: String, CaseIterable {
    case mp4 = "MP4"
    case mov = "MOV"
}

enum VideoExportQuality: String, CaseIterable {
    case low = "Low"
    case medium = "Medium"
    case high = "High"
    case max = "Max"

    var exportPreset: String {
        switch self {
        case .low: AVAssetExportPreset640x480
        case .medium: AVAssetExportPreset1280x720
        case .high: AVAssetExportPreset1920x1080
        case .max: AVAssetExportPresetHighestQuality
        }
    }
}

actor ExportService {
    func exportVideo(
        project: VideoProject,
        to url: URL,
        format: VideoExportFormat,
        quality: VideoExportQuality
    ) async throws {
        let asset = AVURLAsset(url: project.fileURL)
        let duration = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(duration)

        // Frame source for baking the Mosaic tool's redaction (oriented to the
        // original video; sampled per blur annotation at its mosaicTime).
        let frameGenerator = AVAssetImageGenerator(asset: asset)
        frameGenerator.appliesPreferredTrackTransform = true
        frameGenerator.requestedTimeToleranceBefore = .zero
        frameGenerator.requestedTimeToleranceAfter = .zero

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ExportError.compositionFailed }

        async let videoTracksLoad = asset.loadTracks(withMediaType: .video)
        async let audioTracksLoad = asset.loadTracks(withMediaType: .audio)
        let (videoTracks, audioTracks) = try await (videoTracksLoad, audioTracksLoad)

        guard let sourceVideoTrack = videoTracks.first else { throw ExportError.noVideoTrack }

        let startClamped = max(0, project.trimStart)
        let endClamped = min(project.trimEnd, totalSeconds)
        guard endClamped > startClamped else { throw ExportError.invalidTrimRange }

        let timeRange = CMTimeRange(
            start: CMTime(seconds: startClamped, preferredTimescale: 600),
            duration: CMTime(seconds: endClamped - startClamped, preferredTimescale: 600)
        )
        try compVideoTrack.insertTimeRange(timeRange, of: sourceVideoTrack, at: .zero)

        if let sourceAudioTrack = audioTracks.first,
           let compAudioTrack = composition.addMutableTrack(
               withMediaType: .audio,
               preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            try? compAudioTrack.insertTimeRange(timeRange, of: sourceAudioTrack, at: .zero)
        }

        // Determine original video size (with transform applied) for annotation coordinate mapping
        let naturalSize = try await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        let transformedSize = naturalSize.applying(preferredTransform)
        let origVideoSize = CGSize(width: abs(transformedSize.width), height: abs(transformedSize.height))

        // Video composition for overlays, annotations, and/or crop
        let clickEvents = project.showClickRipples ? project.clickEvents : []
        let videoComposition = try await buildVideoComposition(
            for: composition,
            overlays: project.textOverlays,
            annotations: project.annotations,
            clickEvents: clickEvents,
            trimStart: startClamped,
            cropRect: project.cropRect,
            originalVideoSize: origVideoSize,
            frameGenerator: frameGenerator
        )

        let fileType: AVFileType = format == .mov ? .mov : .mp4
        // Fixed-resolution presets (640x480, 1280x720, etc.) ignore videoComposition.renderSize,
        // so when a crop is active, force highest quality to preserve exact crop dimensions.
        let hasCrop = project.cropRect?.isCropApplied ?? false
        let preset = hasCrop ? AVAssetExportPresetHighestQuality : quality.exportPreset

        guard let exportSession = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw ExportError.exportSessionFailed
        }
        exportSession.outputURL = url
        exportSession.outputFileType = fileType
        let hasRipples = project.showClickRipples && !project.clickEvents.isEmpty
        let hasOverlayContent = !project.textOverlays.isEmpty || !project.annotations.isEmpty || project.cropRect != nil || hasRipples
        if hasOverlayContent {
            exportSession.videoComposition = videoComposition
        }

        await exportSession.export()

        if let error = exportSession.error {
            throw error
        }
        guard exportSession.status == .completed else {
            throw ExportError.exportFailed
        }
    }

    private func buildVideoComposition(
        for composition: AVMutableComposition,
        overlays: [TextOverlay],
        annotations: [Annotation],
        clickEvents: [RecordedClick] = [],
        trimStart: Double,
        cropRect: CGRect?,
        originalVideoSize: CGSize? = nil,
        frameGenerator: AVAssetImageGenerator? = nil
    ) async throws -> AVMutableVideoComposition {
        let videoComposition = try await AVMutableVideoComposition.videoComposition(
            withPropertiesOf: composition
        )

        // Apply crop (skip if full-frame)
        if let crop = cropRect, crop.isCropApplied {
            let origSize = videoComposition.renderSize
            let cropPixel = CGRect(
                x: crop.minX * origSize.width,
                y: crop.minY * origSize.height,
                width: crop.width * origSize.width,
                height: crop.height * origSize.height
            )
            let croppedSize = CGSize(
                width: floor(cropPixel.width / 2) * 2,
                height: floor(cropPixel.height / 2) * 2
            )
            videoComposition.renderSize = croppedSize

            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)

            if let compTrack = composition.tracks(withMediaType: .video).first {
                let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
                // Preserve the track's preferred transform (handles rotation) and add crop offset
                let trackTransform = compTrack.preferredTransform
                let cropOffset = CGAffineTransform(translationX: -cropPixel.minX, y: -cropPixel.minY)
                layerInstruction.setTransform(trackTransform.concatenating(cropOffset), at: .zero)
                instruction.layerInstructions = [layerInstruction]
            }
            videoComposition.instructions = [instruction]
        }

        let videoSize = videoComposition.renderSize

        guard !overlays.isEmpty || !annotations.isEmpty || !clickEvents.isEmpty else { return videoComposition }
        let exportDuration = CMTimeGetSeconds(composition.duration)

        let parentLayer = CALayer()
        parentLayer.frame = CGRect(origin: .zero, size: videoSize)

        let videoLayer = CALayer()
        videoLayer.frame = CGRect(origin: .zero, size: videoSize)
        parentLayer.addSublayer(videoLayer)

        // Compute crop offset for annotation coordinates.
        // Annotations are stored in original video space; if cropped, shift them.
        let cropPixelOrigin: CGPoint
        if let crop = cropRect, let origSize = originalVideoSize, crop.isCropApplied {
            cropPixelOrigin = CGPoint(x: crop.minX * origSize.width, y: crop.minY * origSize.height)
        } else {
            cropPixelOrigin = .zero
        }

        // Add annotation layers (rendered in array order — first = back, last = front)
        for annotation in annotations {
            let ts = annotation.timeStart ?? 0
            let te = annotation.timeEnd ?? (trimStart + exportDuration)
            let adjustedStart = ts - trimStart
            let adjustedEnd = te - trimStart
            guard adjustedEnd > 0, adjustedStart < exportDuration else { continue }

            // Offset annotation to cropped coordinate space
            var adjusted = annotation
            adjusted.startPoint = CGPoint(x: annotation.startPoint.x - cropPixelOrigin.x, y: annotation.startPoint.y - cropPixelOrigin.y)
            adjusted.endPoint = CGPoint(x: annotation.endPoint.x - cropPixelOrigin.x, y: annotation.endPoint.y - cropPixelOrigin.y)

            // Bake the Mosaic tool: sample the source frame at the annotation's
            // mosaicTime and pixelate the redacted region (original coordinates).
            var mosaicContent: CGImage? = nil
            if annotation.type == .blur, let gen = frameGenerator {
                let t = annotation.mosaicTime ?? ts
                let cm = CMTime(seconds: t, preferredTimescale: 600)
                if let frame = try? await gen.image(at: cm).image {
                    mosaicContent = makeMosaicImage(from: frame, rect: annotation.boundingRect,
                                                    blockSize: max(8, annotation.strokeWidth * 2))
                }
            }

            let layer = makeAnnotationLayer(adjusted, videoSize: videoSize, mosaicContent: mosaicContent)
            addVisibilityAnimation(to: layer, start: max(0, adjustedStart), end: min(exportDuration, adjustedEnd), duration: exportDuration)
            parentLayer.addSublayer(layer)
        }

        // Add text overlay layers
        for overlay in overlays {
            let adjustedStart = overlay.startTime - trimStart
            guard adjustedStart + overlay.duration > 0, adjustedStart < exportDuration else { continue }

            let textLayer = CATextLayer()
            textLayer.string = overlay.text
            textLayer.fontSize = 32
            textLayer.foregroundColor = CGColor.white
            textLayer.alignmentMode = .center
            textLayer.contentsScale = 2.0
            textLayer.shadowOpacity = 0.8
            textLayer.shadowRadius = 4

            let layerWidth = videoSize.width * 0.8
            let layerHeight: CGFloat = 60
            let posX = overlay.position.x * videoSize.width - layerWidth / 2
            let posY = (1 - overlay.position.y) * videoSize.height - layerHeight / 2
            textLayer.frame = CGRect(x: posX, y: posY, width: layerWidth, height: layerHeight)

            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0; fadeIn.toValue = 1; fadeIn.duration = 0.2
            fadeIn.beginTime = max(0, adjustedStart)

            let fadeOut = CABasicAnimation(keyPath: "opacity")
            fadeOut.fromValue = 1; fadeOut.toValue = 0; fadeOut.duration = 0.2
            fadeOut.beginTime = max(0, adjustedStart) + overlay.duration - 0.2

            let group = CAAnimationGroup()
            group.animations = [fadeIn, fadeOut]
            group.duration = overlay.duration
            group.beginTime = AVCoreAnimationBeginTimeAtZero + max(0, adjustedStart)
            group.isRemovedOnCompletion = false
            group.fillMode = .both
            textLayer.opacity = 0
            textLayer.add(group, forKey: "visibility")
            parentLayer.addSublayer(textLayer)
        }

        // Add click-ripple layers. Clicks are stored normalized (0-1) in original
        // video space; convert to pixels, shift for crop, then flip into Core
        // Animation's bottom-left origin — same pipeline as annotations.
        let origSize = originalVideoSize ?? videoSize
        let rippleDuration = ClickRippleStyle.duration
        let rippleDiameter = max(48, videoSize.height * 0.06)
        for click in clickEvents {
            let adjustedTime = click.time - trimStart
            guard adjustedTime >= 0, adjustedTime < exportDuration else { continue }

            let px = click.position.x * origSize.width - cropPixelOrigin.x
            let py = click.position.y * origSize.height - cropPixelOrigin.y
            let center = CGPoint(x: px, y: videoSize.height - py)  // flip Y

            let layer = CAShapeLayer()
            layer.frame = CGRect(x: center.x - rippleDiameter / 2, y: center.y - rippleDiameter / 2, width: rippleDiameter, height: rippleDiameter)
            layer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: rippleDiameter, height: rippleDiameter), transform: nil)
            layer.fillColor = ClickRippleStyle.cgColor.copy(alpha: 0.28)
            layer.strokeColor = ClickRippleStyle.cgColor
            layer.lineWidth = 2
            layer.opacity = 0

            // Opacity: quick appear then fade out over the ripple's lifetime.
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0; appear.toValue = 0.9; appear.duration = 0.05; appear.beginTime = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.9; fade.toValue = 0; fade.duration = rippleDuration - 0.05; fade.beginTime = 0.05
            // Scale: grow from small to full over the lifetime.
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.3; scale.toValue = 1.0; scale.duration = rippleDuration; scale.beginTime = 0

            let group = CAAnimationGroup()
            group.animations = [appear, fade, scale]
            group.duration = rippleDuration
            group.beginTime = AVCoreAnimationBeginTimeAtZero + adjustedTime
            group.isRemovedOnCompletion = false
            group.fillMode = .both
            layer.add(group, forKey: "ripple")
            parentLayer.addSublayer(layer)
        }

        videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer,
            in: parentLayer
        )

        return videoComposition
    }

    // MARK: - Annotation Layer Creation

    private func makeAnnotationLayer(_ a: Annotation, videoSize: CGSize, mosaicContent: CGImage? = nil) -> CALayer {
        let h = videoSize.height

        switch a.type {
        case .arrow:
            return makeArrowLayer(a, videoHeight: h)
        case .line:
            return makeLineLayer(a, videoHeight: h)
        case .brush:
            return makeBrushLayer(a, videoHeight: h)
        case .rectangle:
            return makeRectangleLayer(a, videoHeight: h)
        case .ellipse:
            return makeEllipseLayer(a, videoHeight: h)
        case .blur:
            return makeBlurLayer(a, videoHeight: h, content: mosaicContent)
        case .text:
            return makeTextAnnotationLayer(a, videoHeight: h)
        }
    }

    private func makeArrowLayer(_ a: Annotation, videoHeight: CGFloat) -> CALayer {
        let container = CALayer()
        container.frame = CGRect(origin: .zero, size: CGSize(width: 10000, height: 10000))
        container.shadowColor = CGColor.black
        container.shadowOpacity = 0.45
        container.shadowRadius = 3
        container.shadowOffset = CGSize(width: 1, height: -1)

        let s = flipY(a.startPoint, h: videoHeight)
        let e = flipY(a.endPoint, h: videoHeight)
        let dx = e.x - s.x, dy = e.y - s.y
        guard dx * dx + dy * dy > 0 else { return container }

        let lw = a.strokeWidth
        let headLen = arrowHeadLength(strokeWidth: lw, arrowLength: hypot(dx, dy))
        let halfAngle = arrowHeadHalfAngle
        let angle = atan2(dy, dx)
        let color = NSColor(a.color).cgColor

        // Shaft
        let shortenedEnd = CGPoint(x: e.x - headLen * 0.5 * cos(angle), y: e.y - headLen * 0.5 * sin(angle))
        let linePath = CGMutablePath()
        linePath.move(to: s)
        linePath.addLine(to: shortenedEnd)

        let lineLayer = CAShapeLayer()
        lineLayer.path = linePath
        lineLayer.strokeColor = color
        lineLayer.fillColor = nil
        lineLayer.lineWidth = lw
        lineLayer.lineCap = .round
        container.addSublayer(lineLayer)

        // Arrowhead
        let p1 = CGPoint(x: e.x - headLen * cos(angle - halfAngle), y: e.y - headLen * sin(angle - halfAngle))
        let p2 = CGPoint(x: e.x - headLen * cos(angle + halfAngle), y: e.y - headLen * sin(angle + halfAngle))
        let headPath = CGMutablePath()
        headPath.move(to: e)
        headPath.addLine(to: p1)
        headPath.addLine(to: p2)
        headPath.closeSubpath()

        let headLayer = CAShapeLayer()
        headLayer.path = headPath
        headLayer.fillColor = color
        headLayer.strokeColor = nil
        container.addSublayer(headLayer)

        return container
    }

    private func makeLineLayer(_ a: Annotation, videoHeight: CGFloat) -> CALayer {
        let s = flipY(a.startPoint, h: videoHeight)
        let e = flipY(a.endPoint, h: videoHeight)
        let path = CGMutablePath()
        path.move(to: s)
        path.addLine(to: e)

        let layer = CAShapeLayer()
        layer.path = path
        layer.strokeColor = NSColor(a.color).cgColor
        layer.fillColor = nil
        layer.lineWidth = a.strokeWidth
        layer.lineCap = .round
        layer.shadowColor = CGColor.black
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 1, height: -1)
        return layer
    }

    private func makeBrushLayer(_ a: Annotation, videoHeight: CGFloat) -> CALayer {
        guard let first = a.points.first else { return CALayer() }
        let path = CGMutablePath()
        path.move(to: flipY(first, h: videoHeight))
        for pt in a.points.dropFirst() { path.addLine(to: flipY(pt, h: videoHeight)) }

        let layer = CAShapeLayer()
        layer.path = path
        layer.strokeColor = NSColor(a.color).cgColor
        layer.fillColor = nil
        layer.lineWidth = a.strokeWidth
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.shadowColor = CGColor.black
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 1, height: -1)
        return layer
    }

    private func makeRectangleLayer(_ a: Annotation, videoHeight: CGFloat) -> CALayer {
        let rect = flippedRect(a.boundingRect, h: videoHeight)
        let layer = CAShapeLayer()
        layer.path = CGPath(rect: rect, transform: nil)
        layer.strokeColor = NSColor(a.color).cgColor
        layer.fillColor = nil
        layer.lineWidth = a.strokeWidth
        layer.shadowColor = CGColor.black
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 1, height: -1)
        return layer
    }

    private func makeEllipseLayer(_ a: Annotation, videoHeight: CGFloat) -> CALayer {
        let rect = flippedRect(a.boundingRect, h: videoHeight)
        let layer = CAShapeLayer()
        layer.path = CGPath(ellipseIn: rect, transform: nil)
        layer.strokeColor = NSColor(a.color).cgColor
        layer.fillColor = nil
        layer.lineWidth = a.strokeWidth
        layer.shadowColor = CGColor.black
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 1, height: -1)
        return layer
    }

    private func makeBlurLayer(_ a: Annotation, videoHeight: CGFloat, content: CGImage?) -> CALayer {
        let rect = flippedRect(a.boundingRect, h: videoHeight)
        let layer = CALayer()
        layer.frame = rect
        if let content {
            layer.contents = content
            layer.contentsGravity = .resize
            layer.masksToBounds = true
        } else {
            // Frame sampling unavailable — fall back to an opaque cover (still redacts).
            layer.backgroundColor = CGColor(gray: 0.5, alpha: 1.0)
        }
        return layer
    }

    private func makeTextAnnotationLayer(_ a: Annotation, videoHeight: CGFloat) -> CALayer {
        guard !a.text.isEmpty else { return CALayer() }
        let layer = CATextLayer()
        layer.string = a.text
        layer.fontSize = a.fontSize
        layer.foregroundColor = NSColor(a.color).cgColor
        layer.contentsScale = 2.0
        layer.isWrapped = true

        let estH = a.estimatedTextHeight
        let flipped = flipY(a.startPoint, h: videoHeight)
        layer.frame = CGRect(x: flipped.x, y: flipped.y - estH, width: a.textWidth, height: estH)

        let font = NSFont.systemFont(ofSize: a.fontSize, weight: .semibold)
        layer.font = font
        layer.shadowColor = CGColor.black
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 1, height: -1)
        return layer
    }

    // MARK: - Visibility Animation

    private func addVisibilityAnimation(to layer: CALayer, start: Double, end: Double, duration: Double) {
        // Use opacity keyframes: hidden before start, visible during, hidden after end
        let anim = CAKeyframeAnimation(keyPath: "opacity")
        let epsilon = 0.001 / max(1, duration)
        anim.keyTimes = [
            0 as NSNumber,
            NSNumber(value: max(0, start / duration - epsilon)),
            NSNumber(value: start / duration),
            NSNumber(value: min(1, end / duration)),
            NSNumber(value: min(1, end / duration + epsilon)),
            1 as NSNumber
        ]
        anim.values = [0, 0, 1, 1, 0, 0]
        anim.duration = duration
        anim.beginTime = AVCoreAnimationBeginTimeAtZero
        anim.isRemovedOnCompletion = false
        anim.fillMode = .both
        layer.opacity = 0
        layer.add(anim, forKey: "visibility")
    }

    // MARK: - Coordinate Helpers

    /// Flip Y from top-left origin (SwiftUI) to bottom-left origin (Core Animation).
    private func flipY(_ pt: CGPoint, h: CGFloat) -> CGPoint {
        CGPoint(x: pt.x, y: h - pt.y)
    }

    /// Flip a rect from top-left origin to bottom-left origin.
    private func flippedRect(_ rect: CGRect, h: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: h - rect.maxY, width: rect.width, height: rect.height)
    }

    enum ExportError: LocalizedError {
        case compositionFailed
        case noVideoTrack
        case invalidTrimRange
        case exportSessionFailed
        case exportFailed

        var errorDescription: String? {
            switch self {
            case .compositionFailed: "Failed to create video composition."
            case .noVideoTrack: "No video track found in the file."
            case .invalidTrimRange: "Invalid trim range."
            case .exportSessionFailed: "Failed to create export session."
            case .exportFailed: "Export failed."
            }
        }
    }
}
