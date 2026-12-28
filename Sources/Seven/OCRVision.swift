import CoreImage
import Vision

/// How one Vision text request reads an image. Each entry point keeps its own settings.
struct OCRTextRequest: Codable, Sendable {
    /// `nil` detects the language automatically.
    var language: String?
    /// `nil` keeps Vision's own default.
    var minimumTextHeight: Float?
    var usesLanguageCorrection = false
}

enum OCROperation: Codable, Sendable {
    case qrCodes
    case lines(OCRTextRequest, separatesImageMetadata: Bool)
    case lineBounds(OCRTextRequest)
    case redaction(OCRTextRequest, tile: ScreenshotRedactionTile, imageHeight: Int)
}

enum OCRReply: Codable, Sendable {
    case qrCodes([String])
    case lines([OCRTextLine])
    case lineBounds([CGRect])
    case redaction(ScreenshotRedactionScanner.TileResult)
}

/// The only code that loads recognition models. The models stay resident in whichever process runs it,
/// so the app reaches it through `OCRWorkerClient` and never calls it directly.
enum OCRVision {
    /// `willPerform` receives the request before it runs, so another thread can cancel it.
    static func perform(_ operation: OCROperation, on image: CGImage,
                        willPerform: (VNRequest) throws -> Void = { _ in }) throws -> OCRReply {
        func observations(_ options: OCRTextRequest) throws -> [VNRecognizedTextObservation] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            if let height = options.minimumTextHeight { request.minimumTextHeight = height }
            request.automaticallyDetectsLanguage = options.language == nil
            if let language = options.language { request.recognitionLanguages = [language] }
            request.usesLanguageCorrection = options.usesLanguageCorrection
            try willPerform(request)
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
            return request.results ?? []
        }
        switch operation {
        case .qrCodes:
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(),
                                      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            return .qrCodes(detector?.features(in: CIImage(cgImage: image))
                .compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? [])
        case .lines(let options, let separatesImageMetadata):
            return .lines(try observations(options).flatMap { lines(in: $0, separatesImageMetadata: separatesImageMetadata) })
        case .lineBounds(let options):
            return .lineBounds(try observations(options).map(\.boundingBox))
        case .redaction(let options, let tile, let imageHeight):
            return .redaction(ScreenshotRedactionScanner.sensitiveContent(in: try observations(options), tile: tile,
                                                                         imageHeight: imageHeight))
        }
    }

    private static func lines(in observation: VNRecognizedTextObservation, separatesImageMetadata: Bool) -> [OCRTextLine] {
        guard let candidate = observation.topCandidates(1).first else { return [] }
        let text = candidate.string
        let original = OCRTextLine(text: text, boundingBox: observation.boundingBox, confidence: candidate.confidence)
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

/// Runs one recognition on one image. The app uses the worker process.
protocol OCRPerforming: Sendable {
    func perform(_ operation: OCROperation, on image: CGImage) async throws -> OCRReply
}

extension OCRPerforming {
    func qrCodes(in image: CGImage) async throws -> [String] {
        guard case .qrCodes(let codes) = try await perform(.qrCodes, on: image) else { throw OCRFailure.recognitionFailed }
        return codes
    }

    func lines(in image: CGImage, _ options: OCRTextRequest, separatesImageMetadata: Bool = false) async throws -> [OCRTextLine] {
        guard case .lines(let lines) = try await perform(.lines(options, separatesImageMetadata: separatesImageMetadata), on: image)
        else { throw OCRFailure.recognitionFailed }
        return lines
    }

    func lineBounds(in image: CGImage, _ options: OCRTextRequest) async throws -> [CGRect] {
        guard case .lineBounds(let bounds) = try await perform(.lineBounds(options), on: image) else { throw OCRFailure.recognitionFailed }
        return bounds
    }
}
