import AppKit

/// A pixel-aligned drawing source. Consumers can render a viewport, a crop, or an export band without flattening the document.
@MainActor struct ScreenshotBandImage {
    let width: Int
    let height: Int
    let size: CGSize
    let colorSpace: CGColorSpace
    let drawMargin: Int
    let drawPixels: (CGContext) -> Void

    var pixelBounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    init(width: Int, height: Int, size: CGSize, colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
         drawMargin: Int = 0, drawPixels: @escaping (CGContext) -> Void) {
        self.width = width
        self.height = height
        self.size = size
        self.colorSpace = colorSpace
        self.drawMargin = drawMargin
        self.drawPixels = drawPixels
    }

    init(_ content: ScreenshotScrollPreviewContent, scale: CGFloat) {
        self.init(width: Int(content.size.width), height: Int(content.size.height),
                  size: CGSize(width: content.size.width / scale, height: content.size.height / scale)) { context in
            let visible = context.boundingBoxOfClipPath.intersection(CGRect(origin: .zero, size: content.size))
            guard !visible.isNull else { return }
            content.draw(in: context, rows: (content.size.height - visible.maxY)..<(content.size.height - visible.minY))
        }
    }

    static func rasterSource(_ image: NSImage, minimumPixels: Int = 12_000_000) -> Self? {
        if let existing = image.screenshotBands { return existing }
        guard let raster = ScreenshotSaving.cgImage(image), raster.width * raster.height >= minimumPixels else { return nil }
        return Self(width: raster.width, height: raster.height, size: image.size,
                    colorSpace: raster.colorSpace ?? CGColorSpaceCreateDeviceRGB()) { context in
            context.draw(raster, in: CGRect(x: 0, y: 0, width: raster.width, height: raster.height))
        }
    }

    func draw(in context: CGContext, rect: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / CGFloat(width), y: rect.height / CGFloat(height))
        let previous = NSGraphicsContext.current
        if previous?.cgContext !== context { NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false) }
        defer { NSGraphicsContext.current = previous }
        drawPixels(context)
    }

    /// Crop coordinates use the original image's bottom-left pixel origin.
    func cropped(to requested: CGRect) -> Self? {
        let crop = requested.integral.intersection(pixelBounds)
        guard !crop.isNull, !crop.isEmpty else { return nil }
        // Tiny rendered snapshots can be cropped after compositing to preserve edge antialiasing.
        let smallRenderedCrop = drawMargin > 0 && width * height <= 1_048_576
            ? bitmap(rows: 0..<height)?.makeImage()?.cropping(
                to: CGRect(x: crop.minX, y: CGFloat(height) - crop.maxY, width: crop.width, height: crop.height))
            : nil
        return Self(width: Int(crop.width), height: Int(crop.height),
                    size: CGSize(width: size.width * crop.width / CGFloat(width),
                                 height: size.height * crop.height / CGFloat(height)), colorSpace: colorSpace, drawMargin: drawMargin) { context in
            if let smallRenderedCrop {
                context.draw(smallRenderedCrop, in: CGRect(origin: .zero, size: crop.size))
                return
            }
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: CGRect(origin: .zero, size: crop.size))
            context.translateBy(x: -crop.minX, y: -crop.minY)
            drawPixels(context)
        }
    }

    func bitmap(rows: Range<Int>) -> CGContext? {
        guard !rows.isEmpty, rows.lowerBound >= 0, rows.upperBound <= height,
              let context = CGContext(data: nil, width: width, height: rows.count, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(rows.upperBound - height))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }
        drawPixels(context)
        return context
    }

    /// Resamples across the original tile boundaries with neighboring rows available to the filter.
    func drawResampled(in context: CGContext, scale: CGFloat) {
        let step = max(1, min(128, (4 * 1024 * 1024) / max(1, width * 4)))
        for top in stride(from: 0, to: height, by: step) {
            autoreleasepool {
                let end = min(height, top + step)
                let halo = Int(ceil(4 / scale))
                let first = max(0, top - halo), last = min(height, end + halo)
                guard let raster = bitmap(rows: first..<last)?.makeImage() else { return }
                // Clip on output pixel boundaries while preserving the global resampling transform.
                let bottom = floor(CGFloat(height - end) * scale)
                let upper = end == height && top == 0 ? CGFloat(height) * scale : floor(CGFloat(height - top) * scale)
                let viewport = CGRect(x: 0, y: bottom, width: CGFloat(width) * scale, height: upper - bottom)
                context.saveGState()
                defer { context.restoreGState() }
                context.clip(to: viewport)
                context.draw(raster, in: CGRect(x: 0, y: CGFloat(height - last) * scale,
                    width: CGFloat(width) * scale, height: CGFloat(last - first) * scale))
            }
        }
    }

    func scaledRaster(by factor: CGFloat) -> CGImage? {
        let width = max(1, Int(CGFloat(width) * factor))
        let height = max(1, Int(CGFloat(height) * factor))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        draw(in: context, rect: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    func makeImage() -> NSImage {
        let image = NSImage(size: size)
        image.cacheMode = .never
        image.addRepresentation(ScreenshotBandImageRep(source: self))
        return image
    }
}

@MainActor private final class ScreenshotBandImageRep: NSImageRep {
    let source: ScreenshotBandImage
    init(source: ScreenshotBandImage) {
        self.source = source
        super.init()
        size = source.size
        pixelsWide = source.width
        pixelsHigh = source.height
        bitsPerSample = 8
        hasAlpha = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw() -> Bool {
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        source.draw(in: context, rect: CGRect(origin: .zero, size: size))
        return true
    }

    override func cgImage(forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?,
                          context: NSGraphicsContext?, hints: [NSImageRep.HintKey: Any]?) -> CGImage? {
        source.bitmap(rows: 0..<source.height)?.makeImage()
    }
}

extension NSImage {
    @MainActor var screenshotBands: ScreenshotBandImage? {
        representations.compactMap { ($0 as? ScreenshotBandImageRep)?.source }.first
    }
}
