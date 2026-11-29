import AppKit
import Vision
import CoreImage

/// Screenshot OCR: prioritizes local QR detection; uses Vision accurate mode for text while preserving line boxes for smart layout.
struct ScreenshotImageTextRecognizer: TextRecognizing {
    var language: String = LanguageCatalog.automatic
    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.001
        request.automaticallyDetectsLanguage = language == LanguageCatalog.automatic
        if language != LanguageCatalog.automatic { request.recognitionLanguages = [language] }
        request.usesLanguageCorrection = false
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let input = CIImage(cgImage: image)
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(), options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            let codes = detector?.features(in: input).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
            try Task.checkCancellation()
            if !codes.isEmpty { return RecognizedOCRText(text: codes.joined(separator: "\n"), averageConfidence: 1) }
            do {
                let recognitionImage = Self.imageForRecognition(image)
                try Task.checkCancellation()
                try VNImageRequestHandler(cgImage: recognitionImage, orientation: .up).perform([request])
            } catch {
                try Task.checkCancellation()
                throw error
            }
            try Task.checkCancellation()
            let lines = (request.results ?? []).compactMap { observation -> OCRTextLine? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                return OCRTextLine(text: candidate.string, boundingBox: observation.boundingBox, confidence: candidate.confidence)
            }
            let text = lines.map(\.text).joined(separator: "\n")
            guard !text.isEmpty else { throw ScreenshotTranslationError.noText }
            return RecognizedOCRText(text: text, averageConfidence: lines.reduce(0) { $0 + $1.confidence } / Float(lines.count), lines: lines)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            request.cancel()
        }
    }

    static func imageForRecognition(_ image: CGImage) -> CGImage {
        // Keep the extra raster bounded and preserve the original normalized coordinates.
        guard min(image.width, image.height) <= 320, max(image.width, image.height) <= 640,
              image.bitsPerComponent == 8, let colorSpace = image.colorSpace,
              colorSpace.model == .rgb, !CGColorSpaceUsesExtendedRange(colorSpace) else { return image }
        if #available(macOS 15, *), image.contentHeadroom > 1 { return image }

        let width = image.width * 2
        let height = image.height * 2
        let alpha: CGImageAlphaInfo
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: alpha = .noneSkipLast
        default: alpha = .premultipliedLast
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

/// Snapshots OCR preferences when starting a task so silent capture and the result window share the same recognition languages.
struct OCRPreferredTextRecognizer: TextRecognizing {
    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        let language = UserDefaults.standard.string(forKey: OCRRecognitionLanguages.preferenceKey) ?? LanguageCatalog.automatic
        let supported = OCRRecognitionLanguages.supported()
        return try await ScreenshotImageTextRecognizer(language: supported.contains(language) ? language : LanguageCatalog.automatic).recognizeText(in: image)
    }
}
