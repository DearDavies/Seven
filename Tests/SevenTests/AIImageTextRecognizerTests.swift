import AppKit
import ImageIO
import os
import XCTest
@testable import Seven

private final class AIImageFixtureProtocol: URLProtocol {
    static let first = "    items <- c(\"一\")\n\n"
    static let second = #"    grep("\\[a-z]", items)"# + "\n"
    static let hooks = OSAllocatedUnfairLock(initialState: (started: XCTestExpectation?.none, stopped: XCTestExpectation?.none))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let fixture = url.host?.split(separator: ".").first
        if fixture == "held" {
            Self.hooks.withLock { $0.started?.fulfill() }
            return
        }
        do {
            let result: [String: Any]
            var status = 200
            switch fixture {
            case "chat", "responses", "anthropic", "gemini":
                try verifyRequest(style: String(fixture ?? ""))
                switch fixture {
                case "chat":
                    result = ["choices": [["finish_reason": "stop", "message": ["content": Self.first + Self.second]]]]
                case "responses":
                    result = ["status": "completed", "output": [
                        ["type": "reasoning", "content": [["type": "output_text", "text": "ignore"]]],
                        ["type": "message", "content": [["type": "output_text", "text": Self.first],
                                                        ["type": "output_text", "text": Self.second]]]
                    ]]
                case "anthropic":
                    result = ["stop_reason": "end_turn", "content": [
                        ["type": "thinking", "thinking": "ignore"],
                        ["type": "text", "text": Self.first], ["type": "text", "text": Self.second]
                    ]]
                default:
                    result = ["candidates": [["finishReason": "STOP", "content": ["parts": [
                        ["thought": true, "text": "ignore"], ["text": Self.first], ["text": Self.second]
                    ]]]]]
                }
            case "localhost", "remote-keyless":
                if fixture == "remote-keyless" { XCTFail("A remote request was sent without a key.") }
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                if url.path.hasSuffix("/responses") {
                    result = ["status": "completed", "output": [
                        ["type": "message", "content": [["type": "output_text", "text": "OK"]]]
                    ]]
                } else {
                    result = ["choices": [["finish_reason": "stop", "message": ["content": "OK"]]]]
                }
            case "verify-ok", "verify-wrong":
                let object = try ServiceWire.object(requestBody())
                let message = try XCTUnwrap((object["messages"] as? [[String: Any]])?.first)
                let content = try XCTUnwrap(message["content"] as? [[String: Any]])
                let url = try XCTUnwrap((content.last?["image_url"] as? [String: String])?["url"])
                let encoded = try XCTUnwrap(url.split(separator: ",").last)
                let data = try XCTUnwrap(Data(base64Encoded: String(encoded)))
                let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(image.width, 256)
                XCTAssertEqual(image.height, 160)
                let pixels = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
                pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                let bytes = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
                let count = pixels.bytesPerRow * pixels.height
                XCTAssertTrue(UnsafeBufferPointer(start: bytes, count: count).contains { $0 < 32 })
                XCTAssertTrue(UnsafeBufferPointer(start: bytes, count: count).contains { $0 > 245 })
                result = ["choices": [["finish_reason": "stop", "message": ["content": fixture == "verify-ok" ? " OK\n" : "Unknown"]]]]
            case "verify-text-only":
                status = 400
                result = ["error": ["message": "This model does not support image input: fixture-private-data"]]
            case "http-error":
                status = 401
                result = ["error": ["message": "private-image-or-key"]]
            case "api-error":
                result = ["error": ["code": "model_not_found", "message": "private-image-or-key"]]
            case "chat-truncated":
                result = ["choices": [["finish_reason": "length", "message": ["content": "partial"]]]]
            case "response-refusal":
                result = ["status": "completed", "output": [["type": "message", "content": [["type": "refusal", "refusal": "private"]]]]]
            case "anthropic-truncated":
                result = ["stop_reason": "max_tokens", "content": [["type": "text", "text": "partial"]]]
            case "gemini-blocked":
                result = ["promptFeedback": ["blockReason": "SAFETY"]]
            default:
                result = ["choices": [["finish_reason": "stop", "message": ["content": " \n"]]]]
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            let data = try JSONSerialization.data(withJSONObject: result)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        if request.url?.host?.hasPrefix("held.") == true { Self.hooks.withLock { $0.stopped?.fulfill() } }
    }

    private func requestBody() throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
            if count == 0 { return body }
            body.append(contentsOf: buffer.prefix(count))
        }
    }

    private func verifyRequest(style: String) throws {
        let object = try ServiceWire.object(requestBody())
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(request.url?.query)
        let parts: [[String: Any]]
        let prompt: String?
        let image: String?
        switch style {
        case "chat", "responses":
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
            let isResponses = style == "responses"
            XCTAssertTrue(request.url?.path.hasSuffix(isResponses ? "/responses" : "/chat/completions") == true)
            if isResponses { XCTAssertEqual(object["store"] as? Bool, false) }
            let entry = try XCTUnwrap((object[isResponses ? "input" : "messages"] as? [[String: Any]])?.first)
            parts = try XCTUnwrap(entry["content"] as? [[String: Any]])
            XCTAssertEqual(parts.last?["type"] as? String, isResponses ? "input_image" : "image_url")
            prompt = parts.first?["text"] as? String
            let url = try XCTUnwrap(isResponses ? parts.last?["image_url"] as? String
                                    : (parts.last?["image_url"] as? [String: String])?["url"])
            XCTAssertTrue(url.hasPrefix("data:image/png;base64,"))
            image = url.split(separator: ",", maxSplits: 1).last.map(String.init)
        case "anthropic":
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            XCTAssertTrue(request.url?.path.hasSuffix("/messages") == true)
            let entry = try XCTUnwrap((object["messages"] as? [[String: Any]])?.first)
            parts = try XCTUnwrap(entry["content"] as? [[String: Any]])
            XCTAssertEqual(parts.first?["type"] as? String, "image")
            let source = parts.first?["source"] as? [String: String]
            XCTAssertEqual(source?["type"], "base64")
            XCTAssertEqual(source?["media_type"], "image/png")
            image = source?["data"]; prompt = parts.last?["text"] as? String
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fixture-key")
            XCTAssertTrue(request.url?.path.hasSuffix("/models/fixture-model:generateContent") == true)
            let entry = try XCTUnwrap((object["contents"] as? [[String: Any]])?.first)
            parts = try XCTUnwrap(entry["parts"] as? [[String: Any]])
            let inline = parts.last?["inline_data"] as? [String: String]
            XCTAssertEqual(inline?["mime_type"], "image/png")
            image = inline?["data"]; prompt = parts.first?["text"] as? String
        }
        if style != "gemini" {
            XCTAssertEqual(object["model"] as? String, "fixture-model")
            XCTAssertEqual(object["stream"] as? Bool, false)
        }
        for word in ["verbatim", "indentation", "backslash", "regular-expression", "Markdown"] {
            XCTAssertTrue(prompt?.contains(word) == true)
        }
        let bytes = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(image)))
        XCTAssertNotNil(CGImageSourceCreateWithData(bytes as CFData, nil))
    }
}

final class AIImageTextRecognizerTests: XCTestCase {
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AIImageFixtureProtocol.self]
        return URLSession(configuration: config)
    }

    private func recognizer(_ style: ServiceAPIStyle, fixture: String, session: URLSession) -> AIImageTextRecognizer {
        let endpoint = ServiceEndpoint.requestAddress(base: "https://\(fixture).fixture.invalid/v1", style: style, model: "fixture-model")
        // A missing translation prompt does not affect a transcription request.
        return AIImageTextRecognizer(configuration: .init(endpoint: endpoint, model: "fixture-model", mode: .custom,
                                                          apiStyle: style), apiKey: "fixture-key", session: session)
    }

    func testVerificationSendsSyntheticImageAndRejectsTextOnlyModel() async throws {
        try await OCRAIServiceVerification.verify(recognizer(.openAICompatible, fixture: "verify-ok", session: session()))
        for (host, expected) in [("verify-wrong", "ocr.verifyUnexpectedText"),
                                 ("verify-text-only", "ocr.imageInputUnsupported")] {
            do {
                try await OCRAIServiceVerification.verify(recognizer(.openAICompatible, fixture: host, session: session()))
                XCTFail("Verification accepted a response without the expected transcription.")
            } catch let error as TranslationError {
                XCTAssertEqual(error, .configuration(.key(expected)))
                XCTAssertFalse(error.localizedDescription.contains("fixture-private-data"))
            }
        }
    }

    func testDirectRecognizerRejectsKeylessRemoteCustomEndpointBeforeSending() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let configuration = ServiceConfiguration(endpoint: "https://remote-keyless.fixture.invalid/v1/chat/completions",
                                                 model: "fixture-model", apiStyle: .openAICompatible)
        let worker = AIImageTextRecognizer(configuration: configuration, apiKey: "", session: session)
        do {
            try await OCRAIServiceVerification.verify(worker)
            XCTFail("A remote endpoint was allowed without a key.")
        } catch let error as TranslationError {
            XCTAssertEqual(error, .configuration(.key("enterAnAPIKey")))
        }
    }

    func testDirectRecognizerAllowsKeylessLoopbackCompatibleEndpoints() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        for style in [ServiceAPIStyle.openAICompatible, .openAIResponses] {
            let endpoint = ServiceEndpoint.requestAddress(base: "http://localhost:11434/v1", style: style, model: "fixture-model")
            let configuration = ServiceConfiguration(endpoint: endpoint, model: "fixture-model", apiStyle: style)
            let worker = AIImageTextRecognizer(configuration: configuration, apiKey: "", session: session)
            try await OCRAIServiceVerification.verify(worker)
        }
    }

    func testDeepSeekProVerificationExplainsUnsupportedImageInput() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let endpoint = "https://verify-ok.fixture.invalid/v1/chat/completions"
        var configuration = ServiceConfiguration(endpoint: endpoint, model: "deepseek-v4-pro", apiStyle: .openAICompatible)
        configuration.reasoningProvider = .deepSeek
        let pro = AIImageTextRecognizer(configuration: configuration, apiKey: "fixture-key", session: session)
        do {
            try await OCRAIServiceVerification.verify(pro)
            XCTFail("A known text-only model must fail even if its endpoint returns OK.")
        } catch let error as TranslationError {
            XCTAssertEqual(error, .configuration(.key("ocr.modelDoesNotSupportImages")))
        }

        configuration.model = "deepseek-flash"
        try await OCRAIServiceVerification.verify(AIImageTextRecognizer(
            configuration: configuration, apiKey: "fixture-key", session: session))
        configuration.reasoningProvider = .custom
        configuration.model = "deepseek-v4-pro"
        try await OCRAIServiceVerification.verify(AIImageTextRecognizer(
            configuration: configuration, apiKey: "fixture-key", session: session))
    }

    func testFourImageProtocolsPreserveExactWhitespaceAndSymbols() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let image = try raster(width: 24, height: 14)
        for (style, fixture) in [(ServiceAPIStyle.openAICompatible, "chat"), (.openAIResponses, "responses"),
                                 (.anthropic, "anthropic"), (.gemini, "gemini")] {
            let result = try await recognizer(style, fixture: fixture, session: session).recognizeText(in: image)
            XCTAssertEqual(result.text, AIImageFixtureProtocol.first + AIImageFixtureProtocol.second)
            XCTAssertTrue(result.lines.isEmpty)
        }
    }

    func testHTTPErrorsAndIncompleteOrBlockedResponsesNeverReturnPartialText() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let image = try raster(width: 24, height: 14)
        let blocked = TranslationError.transport(.key("theServiceCouldNotProcessThisContent"))
        let cases: [(ServiceAPIStyle, String, TranslationError)] = [
            (.openAICompatible, "http-error", .http(401)),
            (.openAIResponses, "api-error", .modelUnavailable),
            (.openAICompatible, "chat-truncated", .incomplete),
            (.openAIResponses, "response-refusal", blocked),
            (.anthropic, "anthropic-truncated", .incomplete),
            (.gemini, "gemini-blocked", blocked),
            (.openAICompatible, "empty", .empty)
        ]
        for (style, fixture, expected) in cases {
            do {
                _ = try await recognizer(style, fixture: fixture, session: session).recognizeText(in: image)
                XCTFail("Failure fixture succeeded: \(fixture)")
            } catch {
                XCTAssertEqual(error as? TranslationError, expected)
                XCTAssertFalse(error.localizedDescription.contains("private"))
            }
        }
    }

    func testCancellationStopsAnInFlightUploadRequest() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let started = expectation(description: "request started")
        let stopped = expectation(description: "request stopped")
        AIImageFixtureProtocol.hooks.withLock { $0 = (started, stopped) }
        defer { AIImageFixtureProtocol.hooks.withLock { $0 = (nil, nil) } }
        let service = recognizer(.openAIResponses, fixture: "held", session: session)
        let image = try raster(width: 24, height: 14)
        let task = Task { try await service.recognizeText(in: image) }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        await fulfillment(of: [stopped], timeout: 3)
        do {
            _ = try await task.value
            XCTFail("Cancelled request returned")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testPNGDimensionsAndBoundedJPEGFallback() throws {
        let small = try EncodedOCRImage(raster(width: 24, height: 14))
        XCTAssertEqual(small.mimeType, "image/png")
        let smallImage = try decode(small)
        XCTAssertEqual(smallImage.width, 48)
        XCTAssertEqual(smallImage.height, 28)

        let large = try decode(EncodedOCRImage(raster(width: 3072, height: 192)))
        XCTAssertEqual(large.width, 2048)
        XCTAssertEqual(large.height, 128)

        let noisy = try raster(width: 768, height: 300, noise: true)
        let full = try EncodedOCRImage(noisy)
        let limit = full.data.count / 2
        let jpeg = try EncodedOCRImage(noisy, byteLimit: limit)
        XCTAssertEqual(jpeg.mimeType, "image/jpeg")
        XCTAssertLessThanOrEqual(jpeg.data.count, limit)
        XCTAssertEqual(try decode(jpeg).width, noisy.width)
        XCTAssertThrowsError(try EncodedOCRImage(noisy, byteLimit: 1))
    }

    func testOptInLiveTranscription() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["SEVEN_LIVE_AI_OCR_TESTS"] == "1", "AI OCR live requests are opt-in.")
        let endpoint = try XCTUnwrap(env["SEVEN_LIVE_AI_OCR_ENDPOINT"])
        let model = try XCTUnwrap(env["SEVEN_LIVE_AI_OCR_MODEL"])
        let style = try XCTUnwrap(env["SEVEN_LIVE_AI_OCR_STYLE"].flatMap(ServiceAPIStyle.init(rawValue:)))
        let imagePath = try XCTUnwrap(env["SEVEN_LIVE_AI_OCR_IMAGE"])
        let outputPath = try XCTUnwrap(env["SEVEN_LIVE_AI_OCR_OUTPUT"])
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(URL(fileURLWithPath: imagePath) as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let worker = AIImageTextRecognizer(configuration: .init(endpoint: endpoint, model: model, apiStyle: style),
                                           apiKey: env["SEVEN_LIVE_AI_OCR_KEY"] ?? "")
        let result = try await worker.recognizeText(in: image)
        do {
            try Data(result.text.utf8).write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        } catch {
            XCTFail("Could not write the opted-in OCR output.")
        }
    }

    private func decode(_ encoded: EncodedOCRImage) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func raster(width: Int, height: Int, noise: Bool = false) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if noise {
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            var state: UInt32 = 17
            for row in 0..<height {
                for component in 0..<(width * 4) {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    pixels[row * context.bytesPerRow + component] = UInt8(state >> 24)
                }
            }
        }
        return try XCTUnwrap(context.makeImage())
    }
}
