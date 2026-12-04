import CoreGraphics
import Foundation

enum ImageTranslationRecognitionQuality {
    static let reviewThreshold: Float = 0.45

    static func canTranslate(_ text: String, confidence: Float) -> Bool {
        guard !text.contains("\u{FFFD}"), confidence.isFinite, confidence > 0 else { return false }
        return text.unicodeScalars.contains(where: CharacterSet.letters.contains)
    }

    static func comparableText(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
    }
}

/// Double-check uncertain text or a line that crosses into an adjacent graphic.
struct ImageTranslationLocalRecognizer: TextRecognizing {
    var primary: any TextRecognizing = ScreenshotImageTextRecognizer(prioritizesQRCode: false)
    var retry: any TextRecognizing = ScreenshotImageTextRecognizer(prioritizesQRCode: false, usesLanguageCorrection: true)
    var redactions: [CGRect] = []

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        let first = try await primary.recognizeText(in: image)
        try Task.checkCancellation()
        var lines = first.lines
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let boxes = lines.map { ImageTranslationRenderer.pixelRect($0.boundingBox, size: bounds.size) }
        let textBoxes = ImageTranslationRenderer.textBoundsExcludingLeadingGraphics(in: image, boxes: boxes)
        let separated = lines.indices.filter { textBoxes[$0] != boxes[$0] }
        let uncertain = lines.indices.lazy.filter { index in
            let line = lines[index]
            return textBoxes[index] == boxes[index]
                && line.confidence < ImageTranslationRecognitionQuality.reviewThreshold
                && line.text.unicodeScalars.contains(where: CharacterSet.letters.contains)
        }
        for index in (separated + uncertain.prefix(12)).prefix(12) {
            try Task.checkCancellation()
            let line = lines[index]
            guard !redactions.contains(where: { $0.intersects(line.boundingBox) }) else { continue }
            let textBox = textBoxes[index]
            let excludesGraphic = textBox != boxes[index]
            let box = CGRect(x: textBox.minX, y: bounds.height - textBox.maxY, width: textBox.width, height: textBox.height)
            let margin = max(2, min(12, box.height * 0.18))
            var padded = box.insetBy(dx: -margin, dy: -margin)
            if excludesGraphic {
                padded.size.width = padded.maxX - box.minX
                padded.origin.x = box.minX
            }
            let region = padded.integral.intersection(bounds)
            guard !region.isNull, !region.isEmpty, region.width * region.height <= 350_000 else { continue }
            let normalized = CGRect(x: region.minX / bounds.width, y: 1 - region.maxY / bounds.height,
                                    width: region.width / bounds.width, height: region.height / bounds.height)
            guard !redactions.contains(where: { $0.intersects(normalized) }),
                  let imageCrop = image.cropping(to: region) else { continue }
            let sample = imageCrop.width > 640 && imageCrop.width <= 1_200
                ? OCRVerticalTiling.resampled(imageCrop, scale: 1.5) ?? imageCrop : imageCrop
            let second: RecognizedOCRText
            do {
                second = try await retry.recognizeText(in: sample)
                try Task.checkCancellation()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                continue
            }
            let firstText = ImageTranslationRecognitionQuality.comparableText(line.text)
            let matched = second.lines.filter { candidate in
                guard ImageTranslationRecognitionQuality.canTranslate(candidate.text, confidence: candidate.confidence) else { return false }
                let rect = candidate.boundingBox
                let location = CGRect(x: region.minX + rect.minX * region.width, y: region.minY + (1 - rect.maxY) * region.height,
                                      width: rect.width * region.width, height: rect.height * region.height)
                let shared = box.intersection(location)
                guard shared.width >= box.width * 0.62, shared.height >= box.height * 0.4,
                      abs(location.midY - box.midY) <= box.height * 0.35 else { return false }
                let text = ImageTranslationRecognitionQuality.comparableText(candidate.text)
                if excludesGraphic {
                    // A crop with an isolated leading graphic can only remove a short prefix.
                    return candidate.confidence >= 0.6 && firstText.hasSuffix(text) && firstText.count - text.count <= 3
                }
                return candidate.confidence >= 0.6 || text == firstText
            }.max(by: { $0.confidence < $1.confidence })
            if let matched {
                let trimmed = CGRect(x: textBox.minX / bounds.width, y: line.boundingBox.minY,
                                     width: textBox.width / bounds.width, height: line.boundingBox.height)
                lines[index] = OCRTextLine(text: matched.text, boundingBox: excludesGraphic ? trimmed : line.boundingBox,
                                           confidence: max(line.confidence, matched.confidence))
            }
        }
        guard lines != first.lines else { return first }
        return RecognizedOCRText(text: OCRTextLayout.text(from: lines),
                                 averageConfidence: lines.reduce(0) { $0 + $1.confidence } / Float(lines.count), lines: lines)
    }
}
