import CoreGraphics
import CoreText
import Foundation

enum ImageTranslationRenderer {
    struct Note: Equatable, Sendable {
        let blockIndex: Int
        let text: String

        static func text(for notes: [Self]) -> String {
            notes.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n\n")
        }
    }

    struct Output: Sendable {
        let image: CGImage
        let issues: [Int: ImageTranslationBlock.Issue]
        let replacedCount: Int
        let notes: [Note]
    }

    static func render(_ image: CGImage, blocks: [ImageTranslationBlock]) throws -> Output {
        guard let colors = CGColorSpace(name: CGColorSpace.sRGB),
              let context = bitmap(width: image.width, height: image.height, colors: colors),
              let sampler = Sampler(image, colors: colors) else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        let size = CGSize(width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: size)
        context.draw(image, in: bounds)
        var issues: [Int: ImageTranslationBlock.Issue] = [:]
        var placed: [CGRect] = []
        var notes: [Note] = []
        let boxes = blocks.map { pixelRect($0.rect, size: size) }
        for (index, block) in blocks.enumerated() {
            try Task.checkCancellation()
            issues[index] = block.issue
            guard let text = block.translation, text != block.original else { continue }
            let original = boxes[index]
            let margin = min(2, original.height * 0.12)
            let obstacles = boxes.enumerated().compactMap { $0.offset == index ? nil : $0.element } + placed
            let padded = original.insetBy(dx: -margin, dy: -margin).integral.intersection(bounds)
            let box = obstacles.contains(where: { $0.intersects(padded) }) ? original : padded
            let lineHeight = (block.lineHeight ?? block.rect.height) * size.height
            guard !box.isEmpty, !obstacles.contains(where: { $0.intersects(box) }),
                  let background = sampler.background(around: box, imageSize: size),
                  let fit = placement(of: text, in: box, lineHeight: lineHeight, bounds: bounds,
                                      obstacles: obstacles, background: background, sampler: sampler) else {
                notes.append(.init(blockIndex: index, text: text))
                continue
            }
            let rows = block.lineRects.isEmpty ? [original] : block.lineRects.map { pixelRect($0, size: size) }
            context.saveGState()
            for row in rows {
                let wipe = row.insetBy(dx: -margin, dy: -margin).integral.intersection(box)
                context.saveGState()
                context.clip(to: wipe)
                background.draw(in: context, rect: box, colors: colors)
                context.restoreGState()
            }
            context.clip(to: fit.box)
            context.textMatrix = .identity
            CTFrameDraw(fit.frame, context)
            context.restoreGState()
            placed.append(fit.box)
        }
        for (index, note) in notes.enumerated() {
            drawMarker(index + 1, at: boxes[note.blockIndex], in: bounds, context: context)
        }
        guard let output = context.makeImage() else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        return Output(image: output, issues: issues, replacedCount: placed.count, notes: notes)
    }

    static func export(_ image: CGImage, notes: [Note]) throws -> CGImage {
        guard !notes.isEmpty else { return image }
        let width = max(480, image.width)
        let fontSize = CGFloat(min(30, max(16, width / 48)))
        let inset = fontSize
        let text = Note.text(for: notes)
        let foreground = CGColor(gray: 0.09, alpha: 1)
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let richText = NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): foreground
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(richText)
        let textWidth = CGFloat(width) - 2 * inset
        let height = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude), nil
        ).height
        let availableHeight = max(0, 64_000_000 / width - image.height)
        let footer = ceil(height + 3 * inset)
        guard footer.isFinite, footer > 0, footer <= CGFloat(availableHeight),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = bitmap(width: width, height: image.height + Int(footer), colors: colorSpace) else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        let textBox = CGRect(x: inset, y: inset, width: textWidth, height: footer - 2 * inset)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                            CGPath(rect: textBox, transform: nil), nil)
        guard CTFrameGetVisibleStringRange(frame).length == richText.length else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        context.draw(image, in: CGRect(origin: CGPoint(x: 0, y: footer), size: CGSize(width: image.width, height: image.height)))
        context.setFillColor(CGColor(gray: 0.99, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: footer))
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        guard let result = context.makeImage() else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        return result
    }

    private static func placement(of text: String, in box: CGRect, lineHeight: CGFloat, bounds: CGRect,
                                  obstacles: [CGRect], background: Background, sampler: Sampler) -> (box: CGRect, frame: CTFrame)? {
        if let frame = fittedText(text, box: box, lineHeight: lineHeight, color: background.textColor) {
            return (box, frame)
        }
        guard background.start.distance(from: background.end) <= 0.025 else { return nil }
        let extraWidth = min(box.width, lineHeight * 8)
        let extraHeight = lineHeight * 2.5
        for expansion in [
            CGRect(x: box.maxX, y: box.minY, width: extraWidth, height: box.height),
            CGRect(x: box.minX, y: box.minY - extraHeight, width: box.width, height: extraHeight)
        ] {
            let strip = expansion.intersection(bounds)
            guard !strip.isNull, !strip.isEmpty, !obstacles.contains(where: { $0.intersects(strip) }),
                  sampler.matches(background.start, in: strip, imageSize: bounds.size) else { continue }
            let candidate = box.union(strip)
            if let frame = fittedText(text, box: candidate, lineHeight: lineHeight, color: background.textColor) {
                return (candidate, frame)
            }
        }
        return nil
    }

    private static func drawMarker(_ number: Int, at box: CGRect, in bounds: CGRect, context: CGContext) {
        let fontSize = min(22, max(10, box.height * 0.65))
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: attributes))
        let width = ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))) + 8
        let height = fontSize + 6
        let x = min(max(bounds.minX, box.minX - width - 2), max(bounds.minX, bounds.maxX - width))
        let y = min(max(bounds.minY, box.maxY - height), max(bounds.minY, bounds.maxY - height))
        let marker = CGRect(x: x, y: y, width: width, height: height)
        context.setFillColor(CGColor(red: 0.13, green: 0.31, blue: 0.59, alpha: 1))
        context.addPath(CGPath(roundedRect: marker, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.fillPath()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x + 4, y: y + 3)
        CTLineDraw(line, context)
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

        func matches(_ color: RGB, in rect: CGRect, imageSize: CGSize) -> Bool {
            let stepX = imageSize.width / CGFloat(context.width)
            let stepY = imageSize.height / CGFloat(context.height)
            for y in stride(from: rect.minY, to: rect.maxY, by: stepY) {
                for x in stride(from: rect.minX, to: rect.maxX, by: stepX) {
                    guard let pixel = sample(x, y, imageSize: imageSize), pixel.distance(from: color) <= 0.035 else { return false }
                }
            }
            return true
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
