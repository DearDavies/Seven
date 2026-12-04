import Foundation

struct ImageTranslationBlock: Equatable, Sendable {
    enum Issue: Equatable, Sendable {
        case uncertainRecognition
        case translationFailed(LocalizedMessage)

        var message: LocalizedMessage {
            switch self {
            case .uncertainRecognition: return .key("imageTranslation.uncertainRecognition")
            case .translationFailed(let cause): return .key("imageTranslation.blockTranslationFailed", .message(cause))
            }
        }
    }

    let original: String
    var rect: CGRect
    let confidence: Float
    var translation: String?
    var issue: Issue?
    var lineHeight: CGFloat? = nil
    var sourceLines: [OCRTextLine] = []
    var lineRects: [CGRect] { sourceLines.map(\.boundingBox) }

    /// Merge soft wraps conservatively. A single label, table cell, or gutter must keep its own location.
    static func group(_ lines: [OCRTextLine]) -> [Self] {
        let image = CGRect(x: 0, y: 0, width: 1, height: 1)
        let lines = lines.compactMap { line -> OCRTextLine? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let box = line.boundingBox.intersection(image)
            guard !text.isEmpty, !box.isNull, !box.isEmpty else { return nil }
            return OCRTextLine(text: text, boundingBox: box, confidence: line.confidence)
        }
        return OCRResultLayout.geometricColumns(lines).flatMap(groupColumn)
    }

    private static func groupColumn(_ column: [OCRTextLine]) -> [Self] {
        let lines = column.sorted { lhs, rhs in
            if lhs.boundingBox.midY == rhs.boundingBox.midY { return lhs.boundingBox.minX < rhs.boundingBox.minX }
            return lhs.boundingBox.midY > rhs.boundingBox.midY
        }

        var blocks: [Self] = []
        var active: [OCRTextLine] = []
        func commit() {
            guard let first = active.first else { return }
            var text = first.text
            for line in active.dropFirst() {
                let joinsWithoutSpace = text.last.map { hasUnspacedScript($0) } == true
                    && line.text.first.map { hasUnspacedScript($0) } == true
                text += (joinsWithoutSpace ? "" : " ") + line.text
            }
            blocks.append(Self(
                original: text, rect: active.reduce(.null) { $0.union($1.boundingBox) },
                confidence: active.map(\.confidence).min() ?? 0,
                lineHeight: active.map(\.boundingBox.height).min(),
                sourceLines: active
            ))
            active.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if let previous = active.last, !isSoftWrap(previous, line, lines: lines) { commit() }
            active.append(line)
        }
        commit()
        return blocks
    }

    private static func isSoftWrap(_ upper: OCRTextLine, _ lower: OCRTextLine, lines: [OCRTextLine]) -> Bool {
        let a = upper.boundingBox, b = lower.boundingBox
        let height = max(a.height, b.height)
        let gap = a.minY - b.maxY
        let closelyAligned = abs(a.minX - b.minX) <= height * 0.2
        let isShortContinuation = b.width <= a.width * 0.7
        let minimumHeightRatio: CGFloat = closelyAligned && isShortContinuation ? 0.62 : 0.78
        let unspacedContinuation = upper.text.count >= 8 && lower.text.count >= 4 && closelyAligned
            && upper.text.last.map(hasUnspacedScript) == true && lower.text.first.map(hasUnspacedScript) == true
        let commaContinuation = closelyAligned && upper.text.count >= 36 && lower.text.count >= 12
            && b.width <= a.width * 0.95 && upper.text.last.map { ",，".contains($0) } == true
            && ImageTranslationRecognitionQuality.canTranslate(upper.text, confidence: upper.confidence)
            && ImageTranslationRecognitionQuality.canTranslate(lower.text, confidence: lower.confidence)
        guard (upper.text.count >= 22 && lower.text.count >= 10) || unspacedContinuation,
              commaContinuation || (upper.confidence >= ImageTranslationRecognitionQuality.reviewThreshold
                  && lower.confidence >= ImageTranslationRecognitionQuality.reviewThreshold),
              !OCRResultLayout.preservesPhysicalLine(upper.text), !OCRResultLayout.preservesPhysicalLine(lower.text),
              !ImageTranslationTextPolicy.isSourceCode(upper.text), !ImageTranslationTextPolicy.isSourceCode(lower.text),
              upper.text.last.map({ !".!?。！？:：".contains($0) }) == true,
              gap >= -height * 0.1, gap <= height * (commaContinuation ? 0.95 : 0.62),
              min(a.height, b.height) >= height * minimumHeightRatio,
              abs(a.minX - b.minX) <= height * 0.65,
              b.width <= a.width + height else { return false }
        let combined = a.union(b)
        return !lines.contains { other in
            other != upper && other != lower && other.boundingBox.intersects(combined)
        }
    }

    private static func hasUnspacedScript(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
    }
}
