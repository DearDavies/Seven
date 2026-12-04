import Foundation
import XCTest
@testable import Seven

final class FreeModelsGuideTests: XCTestCase {
    private let labels: [InterfaceLanguage: String] = [
        .simplifiedChinese: "免费模型指南",
        .traditionalChinese: "免費模型指南",
        .english: "Free Models Guide",
        .japanese: "無料モデルガイド",
        .korean: "무료 모델 가이드",
        .spanish: "Guía de modelos gratuitos"
    ]

    func testGuideURLsUseTheSixEffectiveInterfaceLocalizations() {
        XCTAssertEqual(Set(labels.keys), Set(InterfaceLanguage.allCases.filter { $0 != .system }))
        for language in labels.keys {
            L10n.$languageOverride.withValue(language) {
                let url = FreeModelsGuide.url(for: L10n.language)
                XCTAssertEqual(url.absoluteString, "https://crismakes.github.io/Seven/free-models/?lang=\(language.rawValue)")
            }
        }
        XCTAssertEqual(FreeModelsGuide.url(for: .system), FreeModelsGuide.url(for: .english))
    }

    func testGuideButtonHasAnExplicitTranslationInEveryResourceBundle() throws {
        for (language, label) in labels {
            let bundle = try XCTUnwrap(L10n.resourceBundle(for: language), language.rawValue)
            XCTAssertEqual(bundle.localizedString(forKey: "freeModelsGuide", value: nil, table: nil), label)
        }
    }

    func testStaticGuideIncludesEveryLanguageAndProviderConfiguration() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let site = root.appendingPathComponent("Site", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: site.appendingPathComponent(".nojekyll").path))
        let html = try String(contentsOf: site.appendingPathComponent("free-models/index.html"), encoding: .utf8)
        for landmark in ["<main", "<nav id=\"languages\"", "<div id=\"groups\"", "<footer", "role=\"status\""] {
            XCTAssertTrue(html.contains(landmark), landmark)
        }
        let start = try XCTUnwrap(html.range(of: #"<script type="application/json" id="guide-data">"#))
        let end = try XCTUnwrap(html.range(of: "</script>", range: start.upperBound..<html.endIndex))
        let guide = try JSONDecoder().decode(Guide.self, from: Data(html[start.upperBound..<end.lowerBound].utf8))
        XCTAssertEqual(Set(guide.languages.keys), Set(labels.keys.map(\.rawValue)))

        let groups: [String: Set<String>] = [
            "china": ["zhipu", "siliconflow", "qwen", "ark"],
            "global": ["gemini", "groq", "cerebras", "openrouter"],
            "local": ["ollama", "lmstudio"]
        ]
        let providers = Set(groups.values.flatMap { $0 })
        XCTAssertEqual(guide.providers.count, providers.count)
        XCTAssertEqual(Set(guide.providers.map(\.id)), providers)
        for provider in guide.providers {
            XCTAssertTrue(groups[provider.group]?.contains(provider.id) == true, provider.id)
            let model = try XCTUnwrap(provider.models.first, provider.id)
            XCTAssertEqual(provider.url.scheme, "https", provider.id)
            XCTAssertEqual(provider.docs.scheme, "https", provider.id)
            if provider.preset == "custom" {
                let base = try XCTUnwrap(provider.baseURL, provider.id)
                let address = ServiceEndpoint.requestAddress(base: base, style: .openAICompatible, model: model)
                XCTAssertEqual(address, base + "/chat/completions", provider.id)
            } else {
                XCTAssertNotNil(ServiceProvider(rawValue: provider.preset), provider.id)
            }
        }

        for (language, copy) in guide.languages {
            XCTAssertEqual(Set(copy.groups.keys), Set(groups.keys), language)
            XCTAssertEqual(Set(copy.providers.keys), providers, language)
            XCTAssertTrue(copy.providers.values.allSatisfy { !$0.isEmpty }, language)
            XCTAssertEqual(Set(copy.presets.keys), Set(guide.providers.map(\.preset)), language)
            XCTAssertTrue(copy.groups.values.allSatisfy { !$0.title.isEmpty && !$0.description.isEmpty }, language)
            XCTAssertFalse(copy.name.isEmpty, language)
            XCTAssertFalse(copy.title.isEmpty, language)
            XCTAssertFalse(copy.retired.isEmpty, language)
        }
    }

    private struct Guide: Decodable {
        let providers: [Provider]
        let languages: [String: Copy]

        struct Provider: Decodable {
            let id: String
            let group: String
            let preset: String
            let models: [String]
            let baseURL: String?
            let url: URL
            let docs: URL
        }

        struct Copy: Decodable {
            let name: String
            let title: String
            let retired: String
            let groups: [String: Group]
            let presets: [String: String]
            let providers: [String: String]

            struct Group: Decodable {
                let title: String
                let description: String
            }
        }
    }
}
