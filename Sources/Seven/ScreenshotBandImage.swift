import AppKit

/// A pixel-aligned drawing source. Consumers can render a viewport or an export band without flattening the document.
struct ScreenshotBandImage {
    let width: Int
    let height: Int
    let size: CGSize
    let colorSpace: CGColorSpace
    let drawMargin: Int
    /// Every pixel is opaque, so PNG export can drop the alpha channel; a wrong claim costs a re-encode, never pixels.
    let isOpaque: Bool
    /// True when `drawPixels` touches only Core Graphics state and immutable inputs, so export can encode off the main actor.
    let rendersOffMainActor: Bool
    let drawPixels: (CGContext) -> Void

    var pixelBounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    init(width: Int, height: Int, size: CGSize, colorSpace: CGColorSpace = ScreenshotColorSpace.sRGB,
         drawMargin: Int = 0, isOpaque: Bool = false, rendersOffMainActor: Bool = false,
         drawPixels: @escaping (CGContext) -> Void) {
        self.width = width
        self.height = height
        self.size = size
        self.colorSpace = colorSpace
        self.drawMargin = drawMargin
        self.isOpaque = isOpaque
        self.rendersOffMainActor = rendersOffMainActor
        self.drawPixels = drawPixels
    }

    init(_ content: ScreenshotScrollPreviewContent, scale: CGFloat) {
        self.init(width: Int(content.size.width), height: Int(content.size.height),
                  size: CGSize(width: content.size.width / scale, height: content.size.height / scale),
                  colorSpace: content.colorSpace, isOpaque: true, rendersOffMainActor: true) { context in
            let visible = context.boundingBoxOfClipPath.intersection(CGRect(origin: .zero, size: content.size))
            guard !visible.isNull else { return }
            content.draw(in: context, rows: (content.size.height - visible.maxY)..<(content.size.height - visible.minY))
        }
    }

    @MainActor static func rasterSource(_ image: NSImage, minimumPixels: Int = 12_000_000) -> Self? {
        if let existing = image.screenshotBands { return existing }
        guard let raster = ScreenshotSaving.cgImage(image), raster.width * raster.height >= minimumPixels else { return nil }
        return Self(width: raster.width, height: raster.height, size: image.size,
                    colorSpace: ScreenshotColorSpace.output(for: raster), isOpaque: ScreenshotStreamingPNG.isOpaque(raster),
                    rendersOffMainActor: true) { context in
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

    func bitmap(rows: Range<Int>, columns: Range<Int>? = nil) -> CGContext? {
        let columns = columns ?? 0..<width
        guard !rows.isEmpty, rows.lowerBound >= 0, rows.upperBound <= height,
              !columns.isEmpty, columns.lowerBound >= 0, columns.upperBound <= width,
              let context = CGContext(data: nil, width: columns.count, height: rows.count, bitsPerComponent: 8,
                                      bytesPerRow: columns.count * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: -CGFloat(columns.lowerBound), y: CGFloat(rows.upperBound - height))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }
        drawPixels(context)
        return context
    }

    /// Resamples across the original tile boundaries with neighboring rows available to the filter.
    func drawResampled(in context: CGContext, to destination: CGRect) {
        guard width > 0, height > 0, destination.size.width > 0, destination.size.height > 0,
              destination.size.width.isFinite, destination.size.height.isFinite else { return }
        let scaleY = destination.height / CGFloat(height)
        guard let halo = Int(exactly: ceil(4 / scaleY)) else { return }
        let step = max(1, min(128, (4 * 1024 * 1024) / max(1, width * 4)))
        for top in stride(from: 0, to: height, by: step) {
            autoreleasepool {
                let end = min(height, top + step)
                let first = max(0, top - halo), last = end + min(halo, height - end)
                guard let raster = bitmap(rows: first..<last)?.makeImage() else { return }
                // Clip on output pixel boundaries while preserving the global resampling transform.
                let bottom = floor(CGFloat(height - end) * scaleY)
                let upper = end == height && top == 0 ? destination.height : floor(CGFloat(height - top) * scaleY)
                let viewport = CGRect(x: destination.minX, y: destination.minY + bottom,
                                      width: destination.width, height: upper - bottom)
                context.saveGState()
                defer { context.restoreGState() }
                context.clip(to: viewport)
                context.draw(raster, in: CGRect(x: destination.minX, y: destination.minY + CGFloat(height - last) * scaleY,
                                                width: destination.width, height: CGFloat(last - first) * scaleY))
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

    @MainActor func makeImage() -> NSImage {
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
