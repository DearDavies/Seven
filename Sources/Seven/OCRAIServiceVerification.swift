import CoreText
import Foundation

enum OCRAIServiceVerification {
    static func verify(_ recognizer: AIImageTextRecognizer) async throws {
        let result: RecognizedOCRText
        do { result = try await recognizer.recognizeText(in: fixture()) }
        catch TranslationError.empty {
            throw TranslationError.configuration(.key("ocr.verifyUnexpectedText"))
        }
        guard result.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "OK" else {
            throw TranslationError.configuration(.key("ocr.verifyUnexpectedText"))
        }
    }

    private static func fixture() throws -> CGImage {
        let width = 128, height = 80
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw OCRFailure.imageUnavailable
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 34, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ] as [NSAttributedString.Key: Any]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "OK", attributes: attributes))
        context.textPosition = CGPoint(x: 39, y: 28)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { throw OCRFailure.imageUnavailable }
        return image
    }
}
