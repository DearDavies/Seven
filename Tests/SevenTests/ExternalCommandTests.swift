import Foundation
import XCTest
@testable import Seven

final class ExternalCommandTests: XCTestCase {
    private let parser = ExternalCommandURLParser(scheme: "seven")

    func testRoutesAllSupportedActions() throws {
        let routes: [(String, ExternalCommand)] = [
            ("translate", .translate(text: nil, from: nil, to: nil)),
            ("translate-selection", .translateSelection),
            ("translate-screenshot", .translateScreenshot),
            ("ocr", .ocr),
            ("screenshot", .screenshot),
            ("long-screenshot", .longScreenshot),
            ("pin-clipboard", .pinClipboard),
            ("settings", .settings)
        ]
        for (action, command) in routes {
            let url = try XCTUnwrap(URL(string: "seven://\(action)"))
            XCTAssertEqual(parser.parse(url), command)
        }
    }

    func testDecodesTextOnceAndAcceptsOptionalLanguages() throws {
        let url = try XCTUnwrap(URL(string: "SEVEN://TRANSLATE?to=zh-Hant&text=A%2BB%20%26%20%2525%0A%E4%B8%83&from=en"))
        XCTAssertEqual(parser.parse(url), .translate(text: "A+B & %25\n七", from: "en", to: "zh-Hant"))

        let textOnly = try XCTUnwrap(URL(string: "seven://translate?text=Hello"))
        XCTAssertEqual(parser.parse(textOnly), .translate(text: "Hello", from: nil, to: nil))
        let languageOnly = try XCTUnwrap(URL(string: "seven://translate?to=auto"))
        XCTAssertEqual(parser.parse(languageOnly), .translate(text: nil, from: nil, to: "auto"))
    }

    func testRejectsUnknownRoutesAndUnexpectedURLComponents() throws {
        for invalid in [
            "seven://unknown", "https://settings", "seven-urlscheme://settings", "seven:settings",
            "seven://settings:", "seven://settings:80", "seven://user:secret@settings",
            "seven://settings/", "seven://settings#section", "seven://settings?tab=general",
            "seven://%73ettings", "seven://ocr?file=example.png", "file:///example.png",
            "seven://translate?text=abc#fragment"
        ] {
            let url = try XCTUnwrap(URL(string: invalid))
            XCTAssertNil(parser.parse(url), invalid)
        }
    }

    func testRejectsInvalidTranslationParameters() throws {
        for invalid in [
            "text", "text=", "text=%20%0A", "text=%FF", "text=a%00b", "text=a%1Bb",
            "text=a&text=b", "text=a&%74ext=b", "text=a&from=en&from=fr",
            "text=a&to=", "text=a&from=invalid", "text=a&service=google", "text=a&"
        ] {
            let url = try XCTUnwrap(URL(string: "seven://translate?" + invalid))
            XCTAssertNil(parser.parse(url), invalid)
        }
    }

    func testLimitsDecodedUTF8BytesIncludingHighlyEncodedText() throws {
        let limit = ExternalCommandURLParser.maximumTextBytes
        let boundaryText = String(repeating: "🙂", count: limit / 4)
        let encoded = String(repeating: "%F0%9F%99%82", count: limit / 4)
        let boundary = try XCTUnwrap(URL(string: "seven://translate?text=" + encoded))
        XCTAssertEqual(parser.parse(boundary), .translate(text: boundaryText, from: nil, to: nil))

        let overLimit = try XCTUnwrap(URL(string: "seven://translate?text=" + encoded + "a"))
        XCTAssertNil(parser.parse(overLimit))
        let overWireLimit = try XCTUnwrap(URL(string: "seven://translate?text=" + encoded + encoded))
        XCTAssertNil(parser.parse(overWireLimit))
    }

    func testVariantOnlyAcceptsItsRegisteredScheme() throws {
        let trial = ExternalCommandURLParser(scheme: "seven-urlscheme")
        let trialURL = try XCTUnwrap(URL(string: "seven-urlscheme://settings"))
        let releaseURL = try XCTUnwrap(URL(string: "seven://settings"))
        XCTAssertEqual(trial.parse(trialURL), .settings)
        XCTAssertNil(trial.parse(releaseURL))
        XCTAssertNil(parser.parse(trialURL))
    }

    @MainActor
    func testExternalLanguagesUseCurrentValueWhenOmittedAndKeepSavedPreferences() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let settings = SettingsStore(defaults: defaults)
        settings.sourceLanguage = "en"
        settings.targetLanguage = "ja"
        let model = TranslationModel(settings: settings)

        model.prepareExternalTranslation(text: "Seven", from: nil, to: "zh-Hant")
        XCTAssertEqual(model.input, "Seven")
        XCTAssertEqual(model.source, "en")
        XCTAssertEqual(model.target, "zh-Hant")

        model.prepareExternalTranslation(text: nil, from: "fr", to: nil)
        XCTAssertEqual(model.input, "Seven")
        XCTAssertEqual(model.source, "fr")
        XCTAssertEqual(model.target, "zh-Hant")
        XCTAssertEqual(settings.sourceLanguage, "en")
        XCTAssertEqual(settings.targetLanguage, "ja")

        model.clear()
        model.setSource("fr")
        model.setTarget("zh-Hant")
        XCTAssertEqual(settings.sourceLanguage, "fr")
        XCTAssertEqual(settings.targetLanguage, "zh-Hant")
    }
}
