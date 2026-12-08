import CoreGraphics
import Foundation

enum ImageTranslationRenderer {
    struct Output: Sendable {
        let image: CGImage
        let issues: [Int: ImageTranslationBlock.Issue]
        let replacedCount: Int
    }

    struct Layout: @unchecked Sendable {
        // The Core Text lines are immutable after shaping. No CGContext crosses this boundary.
        let source: CGImage
        fileprivate var sampler: Sampler?
        var retainsSamplingBuffer: Bool { sampler != nil }
        fileprivate var pieces: [Int: Piece] = [:]
        fileprivate(set) var issues: [Int: ImageTranslationBlock.Issue] = [:]
        fileprivate var processed: Set<Int> = []
        fileprivate var sourceBoxes: [CGRect] = []
        var replacedCount: Int { pieces.count }
        var pixelSize: CGSize { CGSize(width: source.width, height: source.height) }

        func draw(in context: CGContext, selection: ImageTranslationSelection? = nil, highlight: CGColor? = nil) {
            context.draw(source, in: CGRect(origin: .zero, size: pixelSize))
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            for index in pieces.keys.sorted() {
                guard let piece = pieces[index] else { continue }
                for wipe in piece.wipes {
                    if let patch = wipe.patch {
                        context.draw(patch, in: wipe.rect)
                        continue
                    }
                    context.saveGState()
                    context.clip(to: wipe.rect)
                    piece.background.draw(in: context, rect: piece.backgroundRect, colors: colorSpace)
                    context.restoreGState()
                }
                context.saveGState()
                context.clip(to: piece.box)
                piece.text.draw(in: context, selected: selection.flatMap { range(in: index, selection: $0) }, highlight: highlight)
                context.restoreGState()
            }
        }

        func rendersBlock(_ index: Int) -> Bool { pieces[index] != nil }

        func hit(_ point: CGPoint, nearest: Bool = false) -> ImageTranslationSelection.Position? {
            pieces.keys.sorted().compactMap { index -> (position: ImageTranslationSelection.Position, distance: CGFloat)? in
                guard let hit = pieces[index]?.text.hit(point, nearest: nearest) else { return nil }
                return (ImageTranslationSelection.Position(block: index, offset: hit.index), hit.distance)
            }.min(by: { $0.distance < $1.distance })?.position
        }

        func selectedText(_ selection: ImageTranslationSelection) -> String {
            pieces.keys.sorted().compactMap { index in
                guard let range = range(in: index, selection: selection), !range.isEmpty else { return nil }
                return pieces[index]?.text.selectedText(range)
            }.joined(separator: "\n")
        }

        private func range(in index: Int, selection: ImageTranslationSelection) -> Range<Int>? {
            let start = min(selection.anchor, selection.focus)
            let end = max(selection.anchor, selection.focus)
            guard index >= start.block, index <= end.block, let text = pieces[index]?.text else { return nil }
            let lower = index == start.block ? start.offset : 0
            let upper = index == end.block ? end.offset : text.length
            return lower..<max(lower, upper)
        }
    }

    fileprivate struct Piece {
        let box: CGRect
        let backgroundRect: CGRect
        let background: Background
        let wipes: [Wipe]
        let text: ImageTranslationTextFit
    }

    fileprivate struct Wipe {
        let rect: CGRect
        let patch: CGImage?
    }

    static func render(_ image: CGImage, blocks: [ImageTranslationBlock]) throws -> Output {
        let layout = try prepare(image, blocks: blocks, retainsSampler: false)
        return Output(image: try materialize(layout), issues: layout.issues, replacedCount: layout.replacedCount)
    }

    static func materialize(_ layout: Layout) throws -> CGImage {
        guard let colors = CGColorSpace(name: CGColorSpace.sRGB),
              let context = bitmap(width: layout.source.width, height: layout.source.height, colors: colors) else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        layout.draw(in: context)
        guard let output = context.makeImage() else {
            throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
        }
        return output
    }

    static func prepare(_ image: CGImage, blocks: [ImageTranslationBlock], previous: Layout? = nil,
                        retainsSampler: Bool = true) throws -> Layout {
        let size = CGSize(width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: size)
        let boxes = blocks.map { pixelRect($0.rect, size: size) }
        var layout: Layout
        let sampler: Sampler
        if let previous, previous.source === image, previous.sourceBoxes == boxes, let existing = previous.sampler {
            layout = previous
            sampler = existing
        } else {
            guard let colors = CGColorSpace(name: CGColorSpace.sRGB), let initial = Sampler(image, colors: colors) else {
                throw TranslationError.configuration(.key("imageTranslation.renderFailed"))
            }
            sampler = initial
            layout = Layout(source: image, sampler: initial, sourceBoxes: boxes)
        }
        var placed = layout.pieces.values.map(\.box)
        for (index, block) in blocks.enumerated() {
            try Task.checkCancellation()
            layout.issues[index] = block.issue
            guard let text = block.translation, text != block.original else { continue }
            guard layout.processed.insert(index).inserted else { continue }
            let original = boxes[index]
            let margin = min(2, original.height * 0.12)
            let obstacles = boxes.enumerated().compactMap { $0.offset == index ? nil : $0.element } + placed
            let textBounds = block.sourceLines.count <= 1 ? sampler.excludingLeadingGraphic(in: original, imageSize: size) : original
            let padded = textBounds.insetBy(dx: -margin, dy: -margin).integral.intersection(bounds)
            let lineHeight = (block.lineHeight ?? block.rect.height) * size.height
            let preferred = obstacles.contains(where: { $0.intersects(padded) }) ? textBounds : padded
            if block.sourceLines.count <= 1,
               let button = sampler.buttonPiece(for: text, source: textBounds, imageSize: size, obstacles: obstacles) {
                layout.pieces[index] = button
                placed.append(button.box)
                continue
            }
            guard let box = resolveMinorOverlap(preferred, obstacles: obstacles, lineHeight: lineHeight),
                  let background = sampler.background(around: box, imageSize: size),
                  let fit = placement(of: text, in: box, lineHeight: lineHeight, sourceGap: lineGap(block, size: size), bounds: bounds,
                                      obstacles: obstacles, background: background, sampler: sampler) else {
                continue
            }
            let rows = block.lineRects.isEmpty ? [original] : block.lineRects.map { pixelRect($0, size: size) }
            var wipes: [Wipe] = []
            for row in rows {
                let wipe = row.insetBy(dx: -margin, dy: -margin).integral.intersection(box)
                guard !wipe.isEmpty, !wipe.isNull else { continue }
                if background.isUniform {
                    wipes.append(Wipe(rect: wipe, patch: nil))
                } else if let patch = sampler.inkPatch(in: wipe, reference: box, imageSize: size, background: background) {
                    wipes.append(Wipe(rect: wipe, patch: patch))
                }
            }
            guard wipes.count == rows.count else {
                continue
            }
            layout.pieces[index] = Piece(box: fit.box, backgroundRect: box, background: background, wipes: wipes, text: fit.text)
            placed.append(fit.box)
        }
        if !retainsSampler { layout.sampler = nil }
        return layout
    }

    private static func resolveMinorOverlap(_ initial: CGRect, obstacles: [CGRect], lineHeight: CGFloat) -> CGRect? {
        var box = initial
        let tolerance = max(1, lineHeight * 0.18)
        for other in obstacles {
            let overlap = box.intersection(other)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            if overlap.height <= tolerance, abs(box.midY - other.midY) >= min(box.height, other.height) * 0.55 {
                let bottom = box.midY > other.midY ? other.maxY : box.minY
                let top = box.midY > other.midY ? box.maxY : other.minY
                guard top > bottom else { return nil }
                box = CGRect(x: box.minX, y: bottom, width: box.width, height: top - bottom)
            } else if overlap.width <= tolerance, abs(box.midX - other.midX) >= min(box.width, other.width) * 0.55 {
                let left = box.midX > other.midX ? other.maxX : box.minX
                let right = box.midX > other.midX ? box.maxX : other.minX
                guard right > left else { return nil }
                box = CGRect(x: left, y: box.minY, width: right - left, height: box.height)
            } else {
                return nil
            }
        }
        return box.isEmpty || box.isNull ? nil : box
    }

    private static func lineGap(_ block: ImageTranslationBlock, size: CGSize) -> CGFloat? {
        let lines = block.lineRects.map { pixelRect($0, size: size) }.sorted { $0.midY > $1.midY }
        let gaps = zip(lines, lines.dropFirst()).map { max(0, $0.minY - $1.maxY) }.sorted()
        return gaps.isEmpty ? nil : gaps[gaps.count / 2]
    }

    private static func placement(of text: String, in box: CGRect, lineHeight: CGFloat, sourceGap: CGFloat?, bounds: CGRect,
                                  obstacles: [CGRect], background: Background, sampler: Sampler) -> (box: CGRect, text: ImageTranslationTextFit)? {
        func fit(_ area: CGRect, allowsShrinking: Bool) -> ImageTranslationTextFit? {
            ImageTranslationTextFit.fit(text, in: area, sourceLineHeight: lineHeight, color: background.textColor,
                                        sourceLineGap: sourceGap, allowsShrinking: allowsShrinking)
        }

        if let original = fit(box, allowsShrinking: false) { return (box, original) }
        var candidates = [box]
        if background.isUniform, background.start.distance(from: background.end) <= 0.025 {
            let extraWidth = min(box.width, lineHeight * 8)
            let extraHeight = lineHeight * 2.5
            for horizontal in [true, false] {
                let width = horizontal ? min(extraWidth, bounds.maxX - box.maxX) : box.width
                let height = horizontal ? box.height : min(extraHeight, box.minY - bounds.minY)
                guard width > 0, height > 0 else { continue }
                // Try shorter strips when a neighbor limits the available space.
                for fraction: CGFloat in [1, 0.75, 0.5, 0.25] {
                    let strip = horizontal
                        ? CGRect(x: box.maxX, y: box.minY, width: width * fraction, height: height)
                        : CGRect(x: box.minX, y: box.minY - height * fraction, width: width, height: height * fraction)
                    guard !obstacles.contains(where: { $0.intersects(strip) }),
                          sampler.matches(background.start, in: strip, imageSize: bounds.size) else { continue }
                    let area = box.union(strip)
                    if let original = fit(area, allowsShrinking: false) { return (area, original) }
                    candidates.append(area)
                    break
                }
            }
        }
        for area in candidates {
            if let reduced = fit(area, allowsShrinking: true) { return (area, reduced) }
        }
        return nil
    }

    static func pixelRect(_ rect: CGRect, size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
               width: rect.width * size.width, height: rect.height * size.height)
    }

    static func textBoundsExcludingLeadingGraphics(in image: CGImage, boxes: [CGRect]) -> [CGRect] {
        guard boxes.contains(where: { $0.height >= 12 && $0.width >= $0.height * 3 }),
              let colors = CGColorSpace(name: CGColorSpace.sRGB),
              let sampler = Sampler(image, colors: colors) else { return boxes }
        let size = CGSize(width: image.width, height: image.height)
        return boxes.map { sampler.excludingLeadingGraphic(in: $0, imageSize: size) }
    }

    private static func bitmap(width: Int, height: Int, colors: CGColorSpace) -> CGContext? {
        guard width > 0, height > 0, width <= 64_000_000 / height else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: width * 4, space: colors,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    fileprivate struct RGB {
        var r: CGFloat
        var g: CGFloat
        var b: CGFloat

        var color: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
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

    fileprivate struct Background {
        let start: RGB
        let end: RGB
        let horizontal: Bool
        let ink: RGB?
        let isUniform: Bool

        func color(at point: CGPoint, in rect: CGRect) -> RGB {
            let factor = horizontal ? (point.x - rect.minX) / rect.width : (point.y - rect.minY) / rect.height
            let t = min(1, max(0, factor))
            return RGB(r: start.r + (end.r - start.r) * t, g: start.g + (end.g - start.g) * t,
                       b: start.b + (end.b - start.b) * t)
        }

        var textColor: CGColor {
            if let ink { return ink.color }
            return (start.brightness + end.brightness) * 0.5 >= 0.49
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

    fileprivate struct Sampler {
        private let source: CGImage
        private let colors: CGColorSpace
        private let pixels: Data
        private let width: Int
        private let height: Int
        private let rowBytes: Int

        init?(_ image: CGImage, colors: CGColorSpace) {
            let scale = min(1, 1_024 / CGFloat(max(image.width, image.height)))
            let width = max(1, Int(CGFloat(image.width) * scale))
            let height = max(1, Int(CGFloat(image.height) * scale))
            guard let context = bitmap(width: width, height: height, colors: colors) else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let pointer = context.data else { return nil }
            source = image
            self.colors = colors
            self.width = width
            self.height = height
            rowBytes = context.bytesPerRow
            pixels = Data(bytes: pointer, count: rowBytes * height)
        }

        private func sample(_ x: CGFloat, _ y: CGFloat, imageSize: CGSize) -> RGB? {
            guard x >= 0, y >= 0, x < imageSize.width, y < imageSize.height else { return nil }
            let column = min(width - 1, Int(x / imageSize.width * CGFloat(width)))
            let row = height - 1 - min(height - 1, Int(y / imageSize.height * CGFloat(height)))
            let index = row * rowBytes + column * 4
            guard pixels[index + 3] >= 250 else { return nil }
            return RGB(r: CGFloat(pixels[index]) / 255, g: CGFloat(pixels[index + 1]) / 255, b: CGFloat(pixels[index + 2]) / 255)
        }

        func matches(_ color: RGB, in rect: CGRect, imageSize: CGSize) -> Bool {
            let stepX = imageSize.width / CGFloat(width)
            let stepY = imageSize.height / CGFloat(height)
            for y in stride(from: rect.minY, to: rect.maxY, by: stepY) {
                for x in stride(from: rect.minX, to: rect.maxX, by: stepX) {
                    guard let pixel = sample(x, y, imageSize: imageSize), pixel.distance(from: color) <= 0.035 else { return false }
                }
            }
            return true
        }

        /// Recover a short label's surrounding surface from its two side edges and its top and bottom edges.
        func buttonPiece(for text: String, source: CGRect, imageSize: CGSize, obstacles: [CGRect]) -> Piece? {
            let h = source.height
            let dx = imageSize.width / CGFloat(width), dy = imageSize.height / CGFloat(height)
            guard h >= 9, source.width >= h * 0.8, source.width <= h * 8 else { return nil }

            let leftProbe = source.minX - dx * 0.5
            let rightProbe = source.maxX + dx * 0.5
            func profile(at y: CGFloat) -> RGB? {
                guard let left = sample(leftProbe, y, imageSize: imageSize),
                      let right = sample(rightProbe, y, imageSize: imageSize),
                      left.distance(from: right) <= 0.095 else { return nil }
                return RGB.average([left, right])
            }

            func horizontalEdge(at y: CGFloat, from x: CGFloat, direction: CGFloat, fill: RGB) -> CGFloat? {
                let limit = max(dx, h * 2.4)
                for offset in stride(from: dx, through: limit, by: dx) {
                    guard let color = sample(x + direction * offset, y, imageSize: imageSize) else { return nil }
                    if color.distance(from: fill) >= 0.13 { return x + direction * (offset - dx / 2) }
                }
                return nil
            }

            func verticalEdge(from y: CGFloat, direction: CGFloat, fill: RGB) -> CGFloat? {
                var previous = fill
                for offset in stride(from: dy, through: h * 2.5, by: dy) {
                    let row = y + direction * offset
                    guard let color = profile(at: row), color.distance(from: previous) <= 0.10 else {
                        return row - direction * dy / 2
                    }
                    previous = color
                }
                return nil
            }

            let imageBounds = CGRect(origin: .zero, size: imageSize)
            for fraction: CGFloat in [0.75, 0.95, 0.55] {
                let y = source.minY + h * fraction
                guard let color = profile(at: y),
                      let left = horizontalEdge(at: y, from: leftProbe, direction: -1, fill: color),
                      let right = horizontalEdge(at: y, from: rightProbe, direction: 1, fill: color),
                      let bottom = verticalEdge(from: y, direction: -1, fill: color),
                      let top = verticalEdge(from: y, direction: 1, fill: color),
                      top >= source.maxY - dy, bottom <= source.midY,
                      top - bottom >= h * 1.15, top - bottom <= h * 3.2 else { continue }
                // Confirm that the two side edges describe a surface and not a pair of isolated marks.
                let checkY = y + min(h * 0.27, (top - y) * 0.45)
                guard let check = profile(at: checkY),
                      let checkLeft = horizontalEdge(at: checkY, from: leftProbe, direction: -1, fill: check),
                      let checkRight = horizontalEdge(at: checkY, from: rightProbe, direction: 1, fill: check),
                      abs(left - checkLeft) <= h * 0.2, abs(right - checkRight) <= h * 0.2 else { continue }
                let x = ceil(max(left, checkLeft))
                let lowerEdge = ceil(bottom)
                let surface = CGRect(x: x, y: lowerEdge, width: floor(min(right, checkRight)) - x,
                                     height: floor(top) - lowerEdge).intersection(imageBounds)
                let textBox = surface.insetBy(dx: h * 0.2, dy: min(2, h * 0.09))
                let wipe = surface.intersection(source.insetBy(dx: -min(2, h * 0.1), dy: -min(2, h * 0.1)).integral)
                guard !textBox.isEmpty, !wipe.isEmpty,
                      !obstacles.contains(where: { $0.intersects(textBox) || $0.intersects(wipe) }),
                      let colors = CGColorSpace(name: CGColorSpace.sRGB),
                      let patch = bitmap(width: Int(ceil(wipe.width)), height: Int(ceil(wipe.height)), colors: colors) else { continue }
                let backdrop = Background(start: color, end: color, horizontal: false, ink: nil, isUniform: false)
                guard let fit = ImageTranslationTextFit.fit(text, in: textBox, sourceLineHeight: h,
                                                            color: backdrop.textColor, centered: true) else { continue }
                for row in 0..<patch.height {
                    let sampleY = wipe.minY + (CGFloat(row) + 0.5) / CGFloat(patch.height) * wipe.height
                    // The last sampled row can touch the antialiased edge.
                    let innerY = min(top - dy, max(bottom + dy, sampleY))
                    patch.setFillColor((profile(at: innerY) ?? color).color)
                    patch.fill(CGRect(x: 0, y: row, width: patch.width, height: 1))
                }
                if let image = patch.makeImage() {
                    return Piece(box: textBox, backgroundRect: wipe, background: backdrop,
                                 wipes: [Wipe(rect: wipe, patch: image)], text: fit)
                }
            }
            return nil
        }

        /// Separate a graphic that extends outside a single-line OCR box from glyphs on a flat backdrop.
        func excludingLeadingGraphic(in rect: CGRect, imageSize: CGSize) -> CGRect {
            guard rect.height >= 12, rect.width >= rect.height * 3 else { return rect }
            let dx = imageSize.width / CGFloat(width)
            let dy = imageSize.height / CGFloat(height)
            let leading = rect.minX + dx / 2
            let outside = max(2 * dx, rect.height * 0.08)
            let probes: [CGFloat] = [0.15, 0.32, 0.5, 0.68, 0.85]
            let backdrop = probes.compactMap { sample(rect.maxX + outside, rect.minY + rect.height * $0, imageSize: imageSize) }
            guard let base = dominant(backdrop, tolerance: 0.045),
                  backdrop.filter({ $0.distance(from: base) <= 0.045 }).count >= 4 else { return rect }

            func hasInk(_ x: CGFloat, _ y: CGFloat) -> Bool {
                sample(x, y, imageSize: imageSize).map { $0.distance(from: base) >= 0.3 } ?? false
            }
            let rows = stride(from: rect.minY + dy / 2, to: rect.maxY, by: dy)
            guard rows.contains(where: { hasInk(leading, $0) && hasInk(rect.minX - outside, $0) }) else { return rect }

            let limit = rect.minX + min(rect.width / 3, rect.height * 1.45)
            let gapWidth = max(4 * dx, rect.height * 0.2)
            let beyondRow = max(dy * 1.5, rect.height * 0.04)
            var crossesRowEdge = false
            var gapStart: CGFloat?
            for x in stride(from: leading, to: limit, by: dx) {
                let isClear = rows.allSatisfy { y in
                    sample(x, y, imageSize: imageSize).map { $0.distance(from: base) <= 0.065 } ?? false
                }
                if isClear {
                    if gapStart == nil { gapStart = x }
                    continue
                }
                if let start = gapStart, x - start >= 2 * dx, crossesRowEdge {
                    guard x - start >= gapWidth,
                          rows.contains(where: { hasInk(x, $0) || hasInk(x + dx, $0) }) else { return rect }
                    let left = x - dx
                    return CGRect(x: left, y: rect.minY, width: rect.maxX - left, height: rect.height)
                }
                gapStart = nil
                crossesRowEdge = crossesRowEdge
                    || (hasInk(x, rect.minY + dy / 2) && hasInk(x, rect.minY - beyondRow))
                    || (hasInk(x, rect.maxY - dy / 2) && hasInk(x, rect.maxY + beyondRow))
            }
            return rect
        }

        func background(around rect: CGRect, imageSize: CGSize) -> Background? {
            let inset = max(1, min(4, rect.height * 0.11))
            let offsets: [CGFloat] = [0.15, 0.32, 0.5, 0.68, 0.85]
            let leftSamples = offsets.compactMap { sample(rect.minX - inset, rect.minY + rect.height * $0, imageSize: imageSize) }
            let rightSamples = offsets.compactMap { sample(rect.maxX + inset, rect.minY + rect.height * $0, imageSize: imageSize) }
            let bottomSamples = offsets.compactMap { sample(rect.minX + rect.width * $0, rect.minY - inset, imageSize: imageSize) }
            let topSamples = offsets.compactMap { sample(rect.minX + rect.width * $0, rect.maxY + inset, imageSize: imageSize) }
            let left = dominant(leftSamples, tolerance: 0.065)
            let right = dominant(rightSamples, tolerance: 0.065)
            let bottom = dominant(bottomSamples, tolerance: 0.065)
            let top = dominant(topSamples, tolerance: 0.065)
            guard let average = RGB.average([left, right, bottom, top].compactMap { $0 }) else { return nil }
            let x = (left ?? average, right ?? average)
            let y = (bottom ?? average, top ?? average)
            let horizontal = x.0.distance(from: x.1) > y.0.distance(from: y.1)
            let endpoints = horizontal ? x : y
            let perimeter = leftSamples + rightSamples + bottomSamples + topSamples
            let uniform = perimeter.count >= 8 && perimeter.filter { $0.distance(from: average) <= 0.075 }.count * 10 >= perimeter.count * 9
            let base = Background(start: endpoints.0, end: endpoints.1, horizontal: horizontal, ink: nil, isUniform: uniform)
            if uniform {
                let ink = uniformBackgroundInk(in: rect, background: base)
                return Background(start: base.start, end: base.end, horizontal: horizontal, ink: ink, isUniform: true)
            }

            let offsetsX = (0..<32).map { (CGFloat($0) + 0.5) / 32 }
            let offsetsY = (0..<12).map { (CGFloat($0) + 0.5) / 12 }
            var contrasting: [RGB] = []
            var strokeColors: [RGB] = []
            let reach = min(6, max(2, rect.height * 0.18))
            for y in offsetsY {
                for x in offsetsX {
                    let point = CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
                    guard let pixel = sample(point.x, point.y, imageSize: imageSize) else { continue }
                    let background = base.color(at: point, in: rect)
                    let contrast = abs(pixel.brightness - background.brightness)
                    guard contrast >= 0.18 else { continue }
                    contrasting.append(pixel)
                    if isStroke(pixel, at: point, reach: reach, imageSize: imageSize) {
                        strokeColors.append(pixel)
                    }
                }
            }
            let inkSamples = strokeColors.count >= 4 ? strokeColors : contrasting
            let ink = inkSamples.count >= 4 ? dominant(inkSamples, tolerance: 0.09) : nil
            return Background(start: base.start, end: base.end, horizontal: horizontal, ink: ink, isUniform: false)
        }

        private func uniformBackgroundInk(in rect: CGRect, background: Background) -> RGB? {
            let imageRect = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            let cropRect = CGRect(x: rect.minX, y: imageRect.height - rect.maxY, width: rect.width, height: rect.height)
                .integral.intersection(imageRect)
            guard !cropRect.isEmpty, let crop = source.cropping(to: cropRect) else { return nil }

            // Keep the crop at its original resolution for ordinary text blocks. Blending while sampling
            // can turn the small dark centers of thin strokes into the much more common edge color.
            let pixelBudget = 160_000
            let area = cropRect.width * cropRect.height
            let scale = min(1, sqrt(CGFloat(pixelBudget) / area))
            let width = min(pixelBudget, max(1, Int(cropRect.width * scale)))
            let height = min(pixelBudget / width, max(1, Int(cropRect.height * scale)))
            guard let context = bitmap(width: width, height: height, colors: colors) else { return nil }
            context.interpolationQuality = .none
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

            let sampleStep = max(1, Int(ceil(sqrt(Double(width * height) / 6_000))))
            let sourceStepX = cropRect.width / CGFloat(width)
            let sourceStepY = cropRect.height / CGFloat(height)
            var samples: [(color: RGB, contrast: CGFloat)] = []
            for row in stride(from: 0, to: height, by: sampleStep) {
                if Task.isCancelled { return nil }
                let y = imageRect.height - cropRect.minY - (CGFloat(row) + 0.5) * sourceStepY
                let phase = row / sampleStep % sampleStep
                for column in stride(from: phase, to: width, by: sampleStep) {
                    let offset = row * context.bytesPerRow + column * 4
                    guard data[offset + 3] >= 250 else { continue }
                    let color = RGB(r: CGFloat(data[offset]) / 255, g: CGFloat(data[offset + 1]) / 255,
                                    b: CGFloat(data[offset + 2]) / 255)
                    let x = cropRect.minX + (CGFloat(column) + 0.5) * sourceStepX
                    let backdrop = background.color(at: CGPoint(x: x, y: y), in: rect).brightness
                    let contrast = abs(color.brightness - backdrop)
                    if contrast >= 0.035 { samples.append((color, contrast)) }
                }
            }
            guard samples.count >= 4 else { return nil }

            // Require repeated high-contrast samples to exclude isolated noise and favor glyph interiors.
            let rank = max(4, samples.count / 8) - 1
            let contrastFloor = samples.map(\.contrast).sorted(by: >)[rank] - 0.035
            let strokeInteriors = samples.filter { $0.contrast >= contrastFloor }.map(\.color)
            return dominant(strokeInteriors, tolerance: 0.045)
        }

        private func isStroke(_ pixel: RGB, at point: CGPoint, reach: CGFloat, imageSize: CGSize) -> Bool {
            for (dx, dy) in [(reach, 0), (0, reach)] {
                guard let before = sample(point.x - dx, point.y - dy, imageSize: imageSize),
                      let after = sample(point.x + dx, point.y + dy, imageSize: imageSize),
                      before.distance(from: after) <= 0.16 else { continue }
                let leading = pixel.brightness - before.brightness
                let trailing = pixel.brightness - after.brightness
                if (leading >= 0.22 && trailing >= 0.22) || (leading <= -0.22 && trailing <= -0.22) {
                    return true
                }
            }
            return false
        }

        func inkPatch(in rect: CGRect, reference: CGRect, imageSize: CGSize, background: Background) -> CGImage? {
            let width = Int(rect.width.rounded(.up)), height = Int(rect.height.rounded(.up))
            guard width > 0, height > 0, width <= 250_000 / height else { return nil }
            guard let foreground = background.ink else { return nil }
            var mask = [Bool](repeating: false, count: width * height)
            var source = [RGB?](repeating: nil, count: width * height)
            let stepX = rect.width / CGFloat(width)
            let stepY = rect.height / CGFloat(height)
            func location(row: Int, column: Int) -> CGPoint {
                CGPoint(x: rect.minX + (CGFloat(column) + 0.5) * stepX,
                        y: rect.maxY - (CGFloat(row) + 0.5) * stepY)
            }
            var samples = 0
            for row in 0..<height {
                if Task.isCancelled { return nil }
                for column in 0..<width {
                    let point = location(row: row, column: column)
                    guard let pixel = sample(point.x, point.y, imageSize: imageSize) else { continue }
                    let index = row * width + column
                    source[index] = pixel
                    let backdrop = background.color(at: point, in: reference)
                    let contrast = abs(foreground.brightness - backdrop.brightness)
                    if contrast >= 0.2, pixel.distance(from: foreground) < 0.27,
                       (pixel.brightness - backdrop.brightness) * (foreground.brightness - backdrop.brightness) >= contrast * contrast * 0.40 {
                        mask[index] = true
                        samples += 1
                    }
                }
            }
            guard samples > 0, samples * 4 < mask.count * 3 else { return nil }

            let radius = min(20, max(5, height / 2))
            func boundary(row: Int, column: Int, dr: Int, dc: Int) -> (RGB, Int)? {
                for step in 1...radius {
                    let y = row + dr * step
                    let x = column + dc * step
                    guard y >= 0, y < height, x >= 0, x < width else { return nil }
                    let index = y * width + x
                    if !mask[index], let value = source[index], value.distance(from: foreground) >= 0.25 {
                        return (value, step)
                    }
                }
                return nil
            }
            func interpolate(_ a: (RGB, Int)?, _ b: (RGB, Int)?) -> (RGB, CGFloat)? {
                if let a, let b {
                    let length = CGFloat(a.1 + b.1)
                    let t = CGFloat(a.1) / length
                    let color = RGB(r: a.0.r + (b.0.r - a.0.r) * t, g: a.0.g + (b.0.g - a.0.g) * t,
                                    b: a.0.b + (b.0.b - a.0.b) * t)
                    // Prefer interpolation within the same surface over crossing a sharp edge.
                    return (color, length / 2 + a.0.distance(from: b.0) * 12)
                }
                guard let candidate = a ?? b else { return nil }
                return (candidate.0, CGFloat(candidate.1) + 2)
            }
            var bytes = [UInt8](repeating: 0, count: mask.count * 4)
            for index in mask.indices where mask[index] {
                if index % width == 0, Task.isCancelled { return nil }
                let row = index / width, column = index % width
                let horizontal = interpolate(boundary(row: row, column: column, dr: 0, dc: -1),
                                             boundary(row: row, column: column, dr: 0, dc: 1))
                let vertical = interpolate(boundary(row: row, column: column, dr: -1, dc: 0),
                                           boundary(row: row, column: column, dr: 1, dc: 0))
                let point = location(row: row, column: column)
                let estimated = (vertical?.1 ?? .infinity) <= (horizontal?.1 ?? .infinity) ? vertical : horizontal
                let color = estimated?.0 ?? background.color(at: point, in: reference)
                bytes[index * 4] = UInt8((color.r * 255).rounded())
                bytes[index * 4 + 1] = UInt8((color.g * 255).rounded())
                bytes[index * 4 + 2] = UInt8((color.b * 255).rounded())
                bytes[index * 4 + 3] = 255
            }
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: space, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }

        private func dominant(_ pixels: [RGB], tolerance: CGFloat) -> RGB? {
            guard !pixels.isEmpty else { return nil }
            let count = min(40, pixels.count)
            let candidates = (0..<count).map { pixels[$0 * pixels.count / count] }
            let seed = candidates.max { a, b in
                pixels.filter { $0.distance(from: a) <= tolerance }.count < pixels.filter { $0.distance(from: b) <= tolerance }.count
            } ?? pixels[0]
            return RGB.average(pixels.filter { $0.distance(from: seed) <= tolerance })
        }
    }
}
