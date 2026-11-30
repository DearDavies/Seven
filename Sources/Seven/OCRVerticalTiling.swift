import CoreGraphics
import Foundation

enum OCRVerticalTiling {
    enum Strategy: String {
        case whole, long, dense
        var tileHeight: Int {
            switch self {
            case .whole: return 0
            case .long: return 1_280
            case .dense: return 768
            }
        }
    }

    static let overlap = 96
    static let maximumTileCount = 16

    enum Retry: String {
        case none, keptFirstPass, accepted
    }

    struct SmallTextResult {
        let lines: [OCRTextLine]
        let retry: Retry
        let tileCount: Int
    }

    static func strategy(for image: CGImage) throws -> Strategy {
        try Task.checkCancellation()
        let height = image.height
        if height >= 3_000, Double(height) >= Double(image.width) * 1.5 { return .long }
        guard height >= 1_800 else { return .whole }
        let bands = try projectedTextBands(image)
        return bands?.isRegular(minimumCount: 120, maximumPitch: 15) == true ? .dense : .whole
    }

    static func retrySmallText(
        in image: CGImage,
        firstPass: [OCRTextLine],
        using recognizeSlice: (CGImage) async throws -> [OCRTextLine]
    ) async throws -> SmallTextResult {
        try Task.checkCancellation()
        guard (480...1_600).contains(image.width), (900..<1_800).contains(image.height),
              let bands = try projectedTextBands(image),
              bands.isRegular(minimumCount: 70, maximumPitch: 12),
              let glyphHeight = median(bands.rows.map { CGFloat($0.count) }), glyphHeight <= 9 else {
            return SmallTextResult(lines: firstPass, retry: .none, tileCount: 0)
        }
        let covered = bands.coveredRows(by: firstPass)
        guard covered.count * 100 <= bands.rows.count * 85 else {
            return SmallTextResult(lines: firstPass, retry: .none, tileCount: 0)
        }
        let plan = slices(for: .dense, height: image.height)
        var attemptedTiles = 0
        do {
            let retry = try await recognize(in: image, slices: plan) { tile in
                guard let enlarged = resampled(tile, scale: 1.5) else { throw OCRFailure.imageUnavailable }
                try Task.checkCancellation()
                attemptedTiles += 1
                return try await recognizeSlice(enlarged)
            }
            let newCoverage = bands.coveredRows(by: retry)
            // Count distinct image bands so additional fragments from the same line cannot win.
            let minimumGain = max(5, (bands.rows.count + 9) / 10)
            let maximumLoss = max(2, bands.rows.count / 20)
            if newCoverage.count - covered.count >= minimumGain,
               covered.subtracting(newCoverage).count <= maximumLoss {
                return SmallTextResult(lines: retry, retry: .accepted, tileCount: attemptedTiles)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }
        return SmallTextResult(lines: firstPass, retry: .keptFirstPass, tileCount: attemptedTiles)
    }

    static func resampled(_ image: CGImage, scale: CGFloat) -> CGImage? {
        if #available(macOS 15, *), image.contentHeadroom > 1 { return nil }
        guard image.bitsPerComponent == 8, let originalColor = image.colorSpace,
              !CGColorSpaceUsesExtendedRange(originalColor),
              originalColor.model == .rgb || originalColor.model == .monochrome else { return nil }
        let colorSpace = originalColor.model == .rgb ? originalColor : CGColorSpaceCreateDeviceRGB()
        let width = Int((CGFloat(image.width) * scale).rounded())
        let height = Int((CGFloat(image.height) * scale).rounded())
        let alpha: CGImageAlphaInfo
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: alpha = .noneSkipLast
        default: alpha = .premultipliedLast
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func slices(for strategy: Strategy, height: Int) -> [Range<Int>] {
        guard strategy != .whole, height > strategy.tileHeight else { return [0..<height] }
        // Increase the step for extreme input heights so the final slice always reaches the bottom.
        let minimumStep = (height - overlap + maximumTileCount - 1) / maximumTileCount
        let step = max(strategy.tileHeight - overlap, minimumStep)
        var ranges: [Range<Int>] = []
        var start = 0
        while true {
            let end = min(height, start + step + overlap)
            ranges.append(start..<end)
            if end == height { return ranges }
            start += step
        }
    }

    static func recognize(
        in image: CGImage,
        slices: [Range<Int>],
        using recognizeSlice: (CGImage) async throws -> [OCRTextLine]
    ) async throws -> [OCRTextLine] {
        var observations: [[OCRTextLine]] = []
        for slice in slices {
            try Task.checkCancellation()
            guard let bitmap = image.cropping(to: CGRect(x: 0, y: slice.lowerBound, width: image.width, height: slice.count)) else {
                throw OCRFailure.imageUnavailable
            }
            let lines = try await recognizeSlice(bitmap)
            try Task.checkCancellation()
            observations.append(lines)
        }
        let result = merge(observations, slices: slices, height: image.height)
        try Task.checkCancellation()
        return result
    }

    static func originalBox(_ box: CGRect, slice: Range<Int>, height: Int) -> CGRect {
        let scale = CGFloat(slice.count) / CGFloat(height)
        let bottom = CGFloat(height - slice.upperBound) / CGFloat(height)
        return CGRect(x: box.minX, y: bottom + box.minY * scale, width: box.width, height: box.height * scale)
    }

    static func merge(_ observations: [[OCRTextLine]], slices: [Range<Int>], height: Int) -> [OCRTextLine] {
        let mapped = zip(observations, slices).map { lines, slice in
            lines.map { OCRTextLine(text: $0.text, boundingBox: originalBox($0.boundingBox, slice: slice, height: height),
                                    confidence: $0.confidence) }
        }
        var removed = mapped.map { _ in Set<Int>() }
        for index in mapped.indices.dropFirst() {
            let upper = slices[index - 1], lower = slices[index]
            let seamMin = CGFloat(height - upper.upperBound) / CGFloat(height)
            let seamMax = CGFloat(height - lower.lowerBound) / CGFloat(height)
            guard seamMin < seamMax else { continue }
            func touchesSeam(_ line: OCRTextLine) -> Bool {
                line.boundingBox.maxY > seamMin && line.boundingBox.minY < seamMax
            }
            let previous = mapped[index - 1].indices.filter {
                !removed[index - 1].contains($0) && touchesSeam(mapped[index - 1][$0])
            }
            var matchedPrevious: Set<Int> = []
            for rightIndex in mapped[index].indices where touchesSeam(mapped[index][rightIndex]) {
                let right = mapped[index][rightIndex]
                let match = previous.lazy.filter { !matchedPrevious.contains($0) }
                    .compactMap { leftIndex -> (Int, CGFloat)? in
                        duplicateScore(mapped[index - 1][leftIndex], right).map { (leftIndex, $0) }
                    }.max { $0.1 < $1.1 }
                guard let (leftIndex, _) = match else { continue }
                matchedPrevious.insert(leftIndex)
                let left = mapped[index - 1][leftIndex]
                if prefersUpper(left, to: right, seamMin: seamMin, seamMax: seamMax) {
                    removed[index].insert(rightIndex)
                } else {
                    removed[index - 1].insert(leftIndex)
                }
            }
        }

        // Stabilize the order of neighboring fragments without joining their text.
        let lines = mapped.indices.flatMap { index in
            mapped[index].enumerated().compactMap { removed[index].contains($0.offset) ? nil : $0.element }
        }.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        let tolerance = (median(lines.map { $0.boundingBox.height }) ?? 0) * 0.35
        var rows: [[OCRTextLine]] = []
        for line in lines {
            if let anchor = rows.last?.first, anchor.boundingBox.midY - line.boundingBox.midY <= tolerance {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
    }

    private static func duplicateScore(_ a: OCRTextLine, _ b: OCRTextLine) -> CGFloat? {
        let first = a.boundingBox, second = b.boundingBox
        let intersection = first.intersection(second)
        let minHeight = min(first.height, second.height)
        let minWidth = min(first.width, second.width)
        guard minHeight > 0, minWidth > 0, !intersection.isNull,
              abs(first.midY - second.midY) < minHeight * 0.5,
              intersection.height >= minHeight * 0.60,
              intersection.width >= minWidth * 0.72 else { return nil }
        let area = intersection.width * intersection.height
        let iou = area / (first.width * first.height + second.width * second.height - area)
        let sameText = a.text == b.text
        guard iou >= 0.48 || sameText else { return nil }
        return iou + (sameText ? 0.25 : 0)
    }

    private static func prefersUpper(_ upper: OCRTextLine, to lower: OCRTextLine, seamMin: CGFloat, seamMax: CGFloat) -> Bool {
        let a = upper.boundingBox, b = lower.boundingBox
        let upperClearance = a.minY - seamMin
        let lowerClearance = seamMax - b.maxY
        let edgeTolerance = min(a.height, b.height) * 0.25
        let upperClipped = upperClearance <= edgeTolerance
        let lowerClipped = lowerClearance <= edgeTolerance
        if upperClipped != lowerClipped { return !upperClipped }
        if a.width > b.width * 1.15 { return true }
        if b.width > a.width * 1.15 { return false }
        if abs(upperClearance - lowerClearance) > edgeTolerance { return upperClearance > lowerClearance }
        return upper.confidence >= lower.confidence
    }

    private struct TextBands {
        let rows: [Range<Int>]
        let height: Int
        let sourceScale: CGFloat

        func isRegular(minimumCount: Int, maximumPitch: CGFloat) -> Bool {
            guard rows.count >= minimumCount else { return false }
            let pitches = zip(rows, rows.dropFirst()).map { CGFloat($1.lowerBound - $0.lowerBound) * sourceScale }
            guard let pitch = median(pitches), (4...maximumPitch).contains(pitch) else { return false }
            let tolerance = max(1, pitch * 0.2)
            return pitches.filter { abs($0 - pitch) <= tolerance }.count * 10 >= pitches.count * 7
        }

        func coveredRows(by lines: [OCRTextLine]) -> Set<Int> {
            var covered: Set<Int> = []
            let rasterHeight = CGFloat(height)
            for line in lines {
                let box = line.boundingBox
                let center = (1 - box.midY) * rasterHeight
                guard center.isFinite, box.height > 0, box.height * rasterHeight <= 24 else { continue }
                if let index = rows.firstIndex(where: { center >= CGFloat($0.lowerBound) - 1
                    && center <= CGFloat($0.upperBound) + 1 }) {
                    covered.insert(index)
                }
            }
            return covered
        }
    }

    private static func projectedTextBands(_ image: CGImage) throws -> TextBands? {
        // Limit the probe's memory and preserve vertical detail on normal screenshot sizes.
        let width = min(image.width, 768), height = min(image.height, 4_096)
        guard width >= 32, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                                   bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .low
        context.draw(image, in: bounds)
        let scale = CGFloat(image.height) / CGFloat(height)
        let minimumBandHeight = max(2, Int(ceil(3 / scale)))
        let minimumInk = max(3, width / 660)
        var rows: [Range<Int>] = []
        var start: Int?
        for y in 0...height {
            if y.isMultiple(of: 64) { try Task.checkCancellation() }
            var ink = 0
            if y < height {
                let row = pixels + y * context.bytesPerRow
                let left = Int(row[1]), right = Int(row[width - 2])
                if abs(left - right) <= 24 {
                    let background = (left + right) / 2
                    var x = 2
                    while x < width - 2 {
                        if abs(Int(row[x]) - background) > 30 { ink += 1 }
                        x += 3
                    }
                }
            }
            if ink >= minimumInk && ink < width / 4 {
                if start == nil { start = y }
            } else if let first = start {
                if y - first >= minimumBandHeight { rows.append(first..<y) }
                start = nil
            }
        }
        return TextBands(rows: rows, height: height, sourceScale: scale)
    }

    private static func median<T: Comparable>(_ values: [T]) -> T? {
        guard !values.isEmpty else { return nil }
        let ordered = values.sorted()
        return ordered[ordered.count / 2]
    }
}
