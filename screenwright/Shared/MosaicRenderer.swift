import CoreGraphics

/// Produces a hard-edged block mosaic (pixelation) of `image` within `rect`
/// (image-space, top-left origin). Used for video redaction on both the editor
/// canvas and the export pipeline so the two render identically (WYSIWYG).
///
/// `blockSize` is the size of one mosaic block in image-space pixels — the same
/// `max(8, strokeWidth * 2)` rule the screenshot mosaic uses.
func makeMosaicImage(from image: CGImage, rect: CGRect, blockSize: CGFloat) -> CGImage? {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let r = rect.integral.intersection(bounds)
    guard r.width >= 2, r.height >= 2, let cropped = image.cropping(to: r) else { return nil }

    let cols = max(1, Int(r.width / blockSize))
    let rows = max(1, Int(r.height / blockSize))
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.noneSkipLast.rawValue

    // Downsample to one pixel per block — each pixel is the block's average color.
    guard let small = CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8,
                                bytesPerRow: 0, space: cs, bitmapInfo: info) else { return nil }
    small.interpolationQuality = .medium
    small.draw(cropped, in: CGRect(x: 0, y: 0, width: cols, height: rows))
    guard let smallImage = small.makeImage() else { return nil }

    // Upsample with no interpolation to get the blocky mosaic look.
    let w = Int(r.width), h = Int(r.height)
    guard let big = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs, bitmapInfo: info) else { return nil }
    big.interpolationQuality = .none
    big.draw(smallImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    return big.makeImage()
}
