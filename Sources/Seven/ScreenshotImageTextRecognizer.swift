import AppKit
import Vision
import CoreImage
import os

/// Screenshot OCR: prioritizes local QR detection; uses Vision accurate mode for text while preserving line boxes for smart layout.
struct ScreenshotImageTextRecognizer: TextRecognizing {
    private static let diagnostics = Logger(subsystem: "com.crissun.seven", category: "ocr")
    var language: String = LanguageCatalog.automatic
    var prioritizesQRCode = true
    var usesLanguageCorrection = false
    var separatesImageMetadata = false
    var detectQRCodes: @Sendable (CGImage) -> [String] = { image in
        let input = CIImage(cgImage: image)
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(),
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return detector?.features(in: input).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
    }

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            if prioritizesQRCode {
                let codes = autoreleasepool { detectQRCodes(image) }
                try Task.checkCancellation()
                if !codes.isEmpty { return RecognizedOCRText(text: codes.joined(separator: "\n"), averageConfidence: 1) }
            }
            let started = ProcessInfo.processInfo.systemUptime
            let strategy = try OCRVerticalTiling.strategy(for: image)
            let slices = OCRVerticalTiling.slices(for: strategy, height: image.height)
            var retryDisposition = OCRVerticalTiling.Retry.none
            var retryTiles = 0
            let lines: [OCRTextLine]
            if strategy == .whole {
                let firstPass = try await recognizeLines(in: Self.imageForRecognition(image))
                let result = try await OCRVerticalTiling.retrySmallText(in: image, firstPass: firstPass, using: recognizeLines)
                lines = result.lines
                retryDisposition = result.retry
                retryTiles = result.tileCount
            } else {
                lines = try await OCRVerticalTiling.recognize(in: image, slices: slices, using: recognizeLines)
            }
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            Self.diagnostics.info("vision_ocr strategy=\(strategy.rawValue, privacy: .public) slices=\(slices.count, privacy: .public) retry=\(retryDisposition.rawValue, privacy: .public) retry_slices=\(retryTiles, privacy: .public) width=\(image.width, privacy: .public) height=\(image.height, privacy: .public) elapsed_ms=\(elapsed, privacy: .public)")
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

    @MainActor func recognizeText(in bands: ScreenshotBandImage) async throws -> RecognizedOCRText {
        if bands.width * bands.height <= 8_388_608 {
            guard let raster = bands.bitmap(rows: 0..<bands.height)?.makeImage() else { throw OCRFailure.imageUnavailable }
            return try await recognizeText(in: raster)
        }
        let slices = OCRVerticalTiling.slices(for: .long, height: bands.height)
        if prioritizesQRCode {
            var detected: [String] = []
            // Each band retains source resolution and overlaps the next. Also try a bounded
            // overview for large codes extending across band boundaries.
            if let overview = bands.scaledRaster(by: min(1, 4_096 / CGFloat(max(bands.width, bands.height)))) {
                detected = try await scanQRCode(in: overview)
            }
            for slice in slices {
                try Task.checkCancellation()
                guard let bitmap = bands.bitmap(rows: slice)?.makeImage() else { throw OCRFailure.imageUnavailable }
                for code in try await scanQRCode(in: bitmap) where !detected.contains(code) { detected.append(code) }
            }
            if !detected.isEmpty {
                return RecognizedOCRText(text: detected.joined(separator: "\n"), averageConfidence: 1)
            }
        }
        var observations: [[OCRTextLine]] = []
        for slice in slices {
            try Task.checkCancellation()
            guard let bitmap = bands.bitmap(rows: slice)?.makeImage() else { throw OCRFailure.imageUnavailable }
            let task = Task.detached(priority: .userInitiated) { try await recognizeLines(in: bitmap) }
            observations.append(try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() })
        }
        try Task.checkCancellation()
        let lines = OCRVerticalTiling.merge(observations, slices: slices, height: bands.height)
        guard !lines.isEmpty else { throw ScreenshotTranslationError.noText }
        return RecognizedOCRText(text: lines.map(\.text).joined(separator: "\n"),
                                 averageConfidence: lines.reduce(0) { $0 + $1.confidence } / Float(lines.count), lines: lines)
    }

    private func scanQRCode(in image: CGImage) async throws -> [String] {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return autoreleasepool { detectQRCodes(image) }
        }
        return try await withTaskCancellationHandler {
            let codes = try await task.value
            try Task.checkCancellation()
            return codes
        } onCancel: { task.cancel() }
    }

    private func recognizeLines(in image: CGImage) async throws -> [OCRTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.001
        request.automaticallyDetectsLanguage = language == LanguageCatalog.automatic
        if language != LanguageCatalog.automatic { request.recognitionLanguages = [language] }
        request.usesLanguageCorrection = usesLanguageCorrection
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let lines = try autoreleasepool {
                try OCRPreparation.shared.track { try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request]) }
                return (request.results ?? []).flatMap { observation -> [OCRTextLine] in
                    guard let candidate = observation.topCandidates(1).first else { return [] }
                    let original = OCRTextLine(text: candidate.string, boundingBox: observation.boundingBox, confidence: candidate.confidence)
                    let text = candidate.string
                    guard separatesImageMetadata, let time = ImageTranslationTextPolicy.relativeTimeRange(in: text),
                          let bounds = try? candidate.boundingBox(for: time) else { return [original] }
                    let prefix = text.startIndex..<time.lowerBound
                    guard let base = try? candidate.boundingBox(for: prefix) else { return [original] }
                    return [
                        OCRTextLine(text: String(text[prefix]), boundingBox: base.boundingBox, confidence: candidate.confidence),
                        OCRTextLine(text: String(text[time]), boundingBox: bounds.boundingBox, confidence: candidate.confidence)
                    ]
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
              image.colorSpace?.model == .rgb else { return image }
        return OCRVerticalTiling.resampled(image, scale: 2) ?? image
    }
}

/// Snapshots OCR preferences when starting a task so silent capture and the result window share the same recognition languages.
struct OCRPreferredTextRecognizer: TextRecognizing {
    var prioritizesQRCode = true
    var usesLanguageCorrection = false
    var separatesImageMetadata = false

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        let language = UserDefaults.standard.string(forKey: OCRRecognitionLanguages.preferenceKey) ?? LanguageCatalog.automatic
        let supported = OCRRecognitionLanguages.supported()
        return try await ScreenshotImageTextRecognizer(
            language: supported.contains(language) ? language : LanguageCatalog.automatic,
            prioritizesQRCode: prioritizesQRCode && OCRPreferences.recognizeQR.isEnabled(in: .standard),
            usesLanguageCorrection: usesLanguageCorrection,
            separatesImageMetadata: separatesImageMetadata
        ).recognizeText(in: image)
    }
}
