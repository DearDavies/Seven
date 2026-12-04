import CoreGraphics
import Foundation

/// Vision supplies positions. The remote recognizer only reads pixels inside individual text regions.
struct ImageTranslationRegionRecognizer: TextRecognizing {
    let local: any TextRecognizing
    let remote: any TextRecognizing
    let redactions: [CGRect]

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        let result = try await local.recognizeText(in: image)
        var lines = result.lines.filter { line in
            !redactions.contains { $0.intersects(line.boundingBox) }
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // Limit concurrency across all crops for this image.
        try await withThrowingTaskGroup(of: (Int, OCRTextLine).self) { group in
            var remaining = lines.enumerated().makeIterator()
            func enqueue() {
                guard let (index, line) = remaining.next() else { return }
                group.addTask {
                    try Task.checkCancellation()
                    let box = line.boundingBox
                    let area = CGRect(x: box.minX * bounds.width, y: (1 - box.maxY) * bounds.height,
                                      width: box.width * bounds.width, height: box.height * bounds.height)
                        .integral.intersection(bounds)
                    guard !area.isEmpty, !area.isNull, let crop = image.cropping(to: area) else {
                        return (index, line)
                    }
                    let normalized = CGRect(x: area.minX / bounds.width, y: 1 - area.maxY / bounds.height,
                                            width: area.width / bounds.width, height: area.height / bounds.height)
                    guard !redactions.contains(where: { $0.intersects(normalized) }) else { return (index, line) }
                    let output = try await remote.recognizeText(in: crop)
                    let text = output.text.split(whereSeparator: \.isNewline).joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { throw TranslationError.empty }
                    return (index, OCRTextLine(text: text, boundingBox: box, confidence: 1))
                }
            }
            for _ in 0..<min(4, lines.count) { enqueue() }
            while let (index, line) = try await group.next() {
                try Task.checkCancellation()
                lines[index] = line
                enqueue()
            }
        }
        return RecognizedOCRText(text: OCRTextLayout.text(from: lines), averageConfidence: result.averageConfidence, lines: lines)
    }
}
