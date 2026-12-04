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

/// Double-check a bounded number of uncertain lines locally while retaining their original geometry.
struct ImageTranslationLocalRecognizer: TextRecognizing {
    var primary: any TextRecognizing = ScreenshotImageTextRecognizer(prioritizesQRCode: false)
    var retry: any TextRecognizing = ScreenshotImageTextRecognizer(prioritizesQRCode: false, usesLanguageCorrection: true)
    var redactions: [CGRect] = []

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        let first = try await primary.recognizeText(in: image)
        var lines = first.lines
        let candidates = lines.indices.lazy.filter {
            lines[$0].confidence < ImageTranslationRecognitionQuality.reviewThreshold
                && lines[$0].text.unicodeScalars.contains(where: CharacterSet.letters.contains)
        }.prefix(12)
        for index in Array(candidates) {
            try Task.checkCancellation()
            let line = lines[index]
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let box = CGRect(x: line.boundingBox.minX * bounds.width, y: (1 - line.boundingBox.maxY) * bounds.height,
                             width: line.boundingBox.width * bounds.width, height: line.boundingBox.height * bounds.height)
            let margin = max(2, min(12, box.height * 0.18))
            let region = box.insetBy(dx: -margin, dy: -margin).integral.intersection(bounds)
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
                return candidate.confidence >= 0.6
                    || ImageTranslationRecognitionQuality.comparableText(candidate.text) == firstText
            }.max(by: { $0.confidence < $1.confidence })
            if let matched {
                lines[index] = OCRTextLine(text: matched.text, boundingBox: line.boundingBox,
                                           confidence: max(line.confidence, matched.confidence))
            }
        }
        guard lines != first.lines else { return first }
        return RecognizedOCRText(text: OCRTextLayout.text(from: lines),
                                 averageConfidence: lines.reduce(0) { $0 + $1.confidence } / Float(lines.count), lines: lines)
    }
}
