import CoreGraphics
import CoreText
import Foundation

enum ImageTranslationRenderer {
    struct Output: Sendable {
        let image: CGImage
        let issues: [Int: ImageTranslationBlock.Issue]
        let replacedCount: Int
    }

    static func render(_ image: CGImage, blocks: [ImageTranslationBlock]) throws -> Output {
        guard let colors = CGColorSpace(name: CGColorSpace.sRGB),
              let context = bitmap(width: image.width, height: image.height, colors: colors),
              let sampler = Sampler(image, colors: colors) else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        let size = CGSize(width: image.width, height: image.height)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        var issues: [Int: ImageTranslationBlock.Issue] = [:]
        var replacedCount = 0
        let boxes = blocks.map { pixelRect($0.rect, size: size) }
        for (index, block) in blocks.enumerated() {
            try Task.checkCancellation()
            issues[index] = block.issue
            guard let text = block.translation, text != block.original else { continue }
            let box = boxes[index]
            let expanded = box.insetBy(dx: -min(2, box.height * 0.12), dy: -min(2, box.height * 0.12))
                .integral.intersection(CGRect(origin: .zero, size: size))
            let neighbors = boxes.enumerated().filter { $0.offset != index && $0.element.intersects(expanded) }
            let padded = neighbors.isEmpty ? expanded : box
            guard !padded.isEmpty,
                  !neighbors.contains(where: { $0.element.intersects(box) }),
                  let background = sampler.background(around: padded, imageSize: size),
                  let frame = fittedText(text, box: padded,
                                         lineHeight: (block.lineHeight ?? block.rect.height) * size.height,
                                         color: background.textColor) else {
                issues[index] = .cannotPlaceTranslation
                continue
            }
            context.saveGState()
            context.clip(to: padded)
            background.draw(in: context, rect: padded, colors: colors)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.restoreGState()
            replacedCount += 1
        }
        guard let output = context.makeImage() else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        return Output(image: output, issues: issues, replacedCount: replacedCount)
    }

    static func pixelRect(_ rect: CGRect, size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
               width: rect.width * size.width, height: rect.height * size.height)
    }

    private static func bitmap(width: Int, height: Int, colors: CGColorSpace) -> CGContext? {
        guard width > 0, height > 0, width <= 64_000_000 / height else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: width * 4, space: colors,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func fittedText(_ text: String, box: CGRect, lineHeight: CGFloat, color: CGColor) -> CTFrame? {
        let firstSize = min(186, max(8, lineHeight * 0.92))
        let minimumSize = max(8, firstSize * 0.58)
        var fontSize = firstSize
        repeat {
            let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): color
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let textBox = box.insetBy(dx: min(1, box.width * 0.025), dy: 0)
            let bounds = CGSize(width: textBox.width, height: textBox.height)
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRange(location: 0, length: 0), nil, bounds, nil
            )
            let centered = textBox.offsetBy(dx: 0, dy: -(box.height - min(box.height, suggested.height)) * 0.5)
            let path = CGPath(rect: centered, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            if CTFrameGetVisibleStringRange(frame).length == attributed.length { return frame }
            let smallerSize = max(minimumSize, fontSize * 0.86)
            if smallerSize == fontSize { return nil }
            fontSize = smallerSize
        } while true
    }

    private struct RGB {
        var r: CGFloat
        var g: CGFloat
        var b: CGFloat

        var color: CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        var brightness: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        func distance(from other: Self) -> CGFloat { max(abs(r - other.r), abs(g - other.g), abs(b - other.b)) }
        static func average(_ samples: [Self]) -> Self? {
            guard !samples.isEmpty else { return nil }
            let count = CGFloat(samples.count)
            return Self(r: samples.map(\.r).reduce(0, +) / count,
                        g: samples.map(\.g).reduce(0, +) / count,
                        b: samples.map(\.b).reduce(0, +) / count)
        }
    }

    private struct Background {
        let start: RGB
        let end: RGB
        let horizontal: Bool

        var textColor: CGColor {
            (start.brightness + end.brightness) * 0.5 >= 0.49
                ? CGColor(gray: 0.08, alpha: 1) : CGColor(gray: 0.98, alpha: 1)
        }

        func draw(in context: CGContext, rect: CGRect, colors: CGColorSpace) {
            if start.distance(from: end) > 0.02,
               let gradient = CGGradient(colorsSpace: colors, colors: [start.color, end.color] as CFArray, locations: [0, 1]) {
                let a = CGPoint(x: rect.minX, y: rect.minY)
                let b = horizontal ? CGPoint(x: rect.maxX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.maxY)
                context.drawLinearGradient(gradient, start: a, end: b, options: [])
            } else {
                context.setFillColor(start.color)
                context.fill(rect)
            }
        }
    }

    private struct Sampler {
        let context: CGContext

        init?(_ image: CGImage, colors: CGColorSpace) {
            let scale = min(1, 1_024 / CGFloat(max(image.width, image.height)))
            let width = max(1, Int(CGFloat(image.width) * scale))
            let height = max(1, Int(CGFloat(image.height) * scale))
            guard let context = bitmap(width: width, height: height, colors: colors) else { return nil }
            self.context = context
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        private func sample(_ x: CGFloat, _ y: CGFloat, imageSize: CGSize) -> RGB? {
            guard x >= 0, y >= 0, x < imageSize.width, y < imageSize.height,
                  let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let column = min(context.width - 1, Int(x / imageSize.width * CGFloat(context.width)))
            let row = context.height - 1 - min(context.height - 1, Int(y / imageSize.height * CGFloat(context.height)))
            let index = row * context.bytesPerRow + column * 4
            guard data[index + 3] >= 250 else { return nil }
            return RGB(r: CGFloat(data[index]) / 255, g: CGFloat(data[index + 1]) / 255, b: CGFloat(data[index + 2]) / 255)
        }

        func background(around rect: CGRect, imageSize: CGSize) -> Background? {
            let inset = max(1, min(4, rect.height * 0.11))
            let offsets: [CGFloat] = [0.15, 0.32, 0.5, 0.68, 0.85]
            let left = RGB.average(offsets.compactMap { sample(rect.minX - inset, rect.minY + rect.height * $0, imageSize: imageSize) })
            let right = RGB.average(offsets.compactMap { sample(rect.maxX + inset, rect.minY + rect.height * $0, imageSize: imageSize) })
            let bottom = RGB.average(offsets.compactMap { sample(rect.minX + rect.width * $0, rect.minY - inset, imageSize: imageSize) })
            let top = RGB.average(offsets.compactMap { sample(rect.minX + rect.width * $0, rect.maxY + inset, imageSize: imageSize) })
            guard let average = RGB.average([left, right, bottom, top].compactMap { $0 }) else { return nil }
            let x = (left ?? average, right ?? average)
            let y = (bottom ?? average, top ?? average)
            if x.0.distance(from: x.1) > y.0.distance(from: y.1) {
                return Background(start: x.0, end: x.1, horizontal: true)
            }
            return Background(start: y.0, end: y.1, horizontal: false)
        }
    }
}
