import AppKit
import Vision
import CoreImage
import os

/// Screenshot OCR: prioritizes local QR detection; uses Vision accurate mode for text while preserving line boxes for smart layout.
struct ScreenshotImageTextRecognizer: TextRecognizing {
    private static let diagnostics = Logger(subsystem: "com.crissun.seven", category: "ocr")
    var language: String = LanguageCatalog.automatic
    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let input = CIImage(cgImage: image)
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(), options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            let codes = detector?.features(in: input).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
            try Task.checkCancellation()
            if !codes.isEmpty { return RecognizedOCRText(text: codes.joined(separator: "\n"), averageConfidence: 1) }
            let started = ProcessInfo.processInfo.systemUptime
            let strategy = try OCRVerticalTiling.strategy(for: image)
            let slices = OCRVerticalTiling.slices(for: strategy, height: image.height)
            defer {
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
                Self.diagnostics.info("vision_ocr strategy=\(strategy.rawValue, privacy: .public) slices=\(slices.count, privacy: .public) width=\(image.width, privacy: .public) height=\(image.height, privacy: .public) elapsed_ms=\(elapsed, privacy: .public)")
            }
            let lines: [OCRTextLine]
            if strategy == .whole {
                lines = try await recognizeLines(in: Self.imageForRecognition(image))
            } else {
                lines = try await OCRVerticalTiling.recognize(in: image, slices: slices, using: recognizeLines)
            }
            let text = lines.map(\.text).joined(separator: "\n")
            guard !text.isEmpty else { throw ScreenshotTranslationError.noText }
            return RecognizedOCRText(text: text, averageConfidence: lines.reduce(0) { $0 + $1.confidence } / Float(lines.count), lines: lines)
        }
        return try await withTaskCancellationHandler {
            do {
                let result = try await worker.value
                try Task.checkCancellation()
                return result
            } catch {
                try Task.checkCancellation()
                throw error
            }
        } onCancel: {
            worker.cancel()
        }
    }

    private func recognizeLines(in image: CGImage) async throws -> [OCRTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.001
        request.automaticallyDetectsLanguage = language == LanguageCatalog.automatic
        if language != LanguageCatalog.automatic { request.recognitionLanguages = [language] }
        request.usesLanguageCorrection = false
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let lines = try autoreleasepool {
                try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
                return (request.results ?? []).compactMap { observation -> OCRTextLine? in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    return OCRTextLine(text: candidate.string, boundingBox: observation.boundingBox, confidence: candidate.confidence)
                }
            }
            try Task.checkCancellation()
            return lines
        } onCancel: {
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
