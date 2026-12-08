import Foundation

enum OCRPreferences: String {
    case recognizeQR = "ocr.recognizeQR.v1"
    case autoCopyResult = "ocr.autoCopyResult.v1"
    case selectOriginalText = "ocr.selectOriginalText.v1"

    static let defaultEnabled = true

    func isEnabled(in defaults: UserDefaults?) -> Bool {
        guard let defaults, defaults.object(forKey: rawValue) != nil else { return Self.defaultEnabled }
        return defaults.bool(forKey: rawValue)
    }
}
