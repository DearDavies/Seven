import Foundation
import XCTest
@testable import Seven

private final class LocalOCRCatalogProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "localhost", url.path == "/v1/models",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"fixture-vision"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AIModelCatalogTests: XCTestCase {
    func testOCRCatalogOptInAllowsKeylessLocalEndpointOnly() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LocalOCRCatalogProtocol.self]
        let catalog = AIModelCatalogService(session: URLSession(configuration: configuration))
        let local = ServiceConfiguration(endpoint: "http://localhost:11434/v1/chat/completions", model: "")
        let remote = ServiceConfiguration(endpoint: "https://fixture.invalid/v1/chat/completions", model: "")

        let loaded = try await catalog.fetchModels(configuration: local, apiKey: "", allowsKeylessLoopback: true)
        XCTAssertEqual(loaded.models, ["fixture-vision"])
        let rejectedFetches: [() async throws -> AIModelCatalog] = [
            { try await catalog.fetchModels(configuration: local, apiKey: "") },
            { try await catalog.fetchModels(configuration: remote, apiKey: "", allowsKeylessLoopback: true) }
        ]
        for fetch in rejectedFetches {
            do {
                _ = try await fetch()
                XCTFail("Keyless configuration was accepted unexpectedly")
            } catch let error as TranslationError {
                guard case .configuration = error else { return XCTFail("Expected a configuration error: \(error)") }
            }
        }
    }

    func testModelsURLForEachFormatUsesBaseAddress() throws {
        for (style, endpoint, expected) in [
            (ServiceAPIStyle.openAICompatible, "https://api.example.com/v1/chat/completions", "https://api.example.com/v1/models"),
            (.openAIResponses, "https://api.example.com/v1/responses", "https://api.example.com/v1/models"),
            (.anthropic, "https://api.example.com/v1/messages", "https://api.example.com/v1/models"),
            (.gemini, "https://api.example.com/v1beta/models/example:generateContent", "https://api.example.com/v1beta/models")
        ] {
            XCTAssertEqual(try AIModelCatalogService.modelsURL(for: .init(endpoint: endpoint, model: "example", apiStyle: style)).absoluteString, expected)
        }
    }
    func testOpenAICatalogPreservesModelIDsWithoutFreeAliases() throws {
        let data = Data(#"{"data":[{"id":"glm-5.3"},{"id":"glm-5.3"},{"id":"glm-4.7-flash"}]}"#.utf8)
        let response = try XCTUnwrap(HTTPURLResponse(url: URL(string:"https://api.example.com/v1/models")!, statusCode:200,httpVersion:nil,headerFields:nil))
        XCTAssertEqual(try AIModelCatalogService.parse(data,response:response).models,["glm-4.7-flash","glm-5.3"])
    }
    func testModelsCanBeFetchedBeforeChoosingModelOrWritingPrompt() throws {
        let c=ServiceConfiguration(endpoint:"https://api.example.com/v1/responses",model:"",mode:.custom,apiStyle:.openAIResponses)
        XCTAssertEqual(try AIModelCatalogService.modelsURL(for:c).absoluteString,"https://api.example.com/v1/models")
    }
    func testModelListIgnoresTranslationTimeout() throws {
        var config = ServiceConfiguration(endpoint: "https://example.com/v1/messages", model: "", apiStyle: .anthropic)
        config.timeoutSeconds = -1
        XCTAssertEqual(try AIModelCatalogService.modelsURL(for: config).absoluteString, "https://example.com/v1/models")
    }
    func testGeminiCatalogStripsModelPrefix() throws {
        let data = Data(#"{"models":[{"name":"models/gemini-3.8-flash"}]}"#.utf8)
        let response = try XCTUnwrap(HTTPURLResponse(url: URL(string:"https://api.example.com/v1beta/models")!,statusCode:200,httpVersion:nil,headerFields:nil))
        XCTAssertEqual(try AIModelCatalogService.parse(data,response:response).models,["gemini-3.8-flash"])
    }
}
