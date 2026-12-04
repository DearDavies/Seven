import Foundation
import os
import XCTest
@testable import Seven

final class GoogleRedirectRecoveryTests: XCTestCase {
    private let input = OnlineTranslationRequest(text: "Hello", source: "auto", target: "zh-Hans")

    func testGoogleTranslationRetries302OnNewSession() async throws {
        let fixture = GoogleSessionFixture([.restricted, .success])
        let service = GoogleTranslationService(sessionFactory: { fixture.makeSession() })

        let output = try await service.translate(input)
        XCTAssertEqual(output.text, "你好")
        XCTAssertEqual(fixture.sessionsCreated, 2)
        await fulfillment(of: [fixture.invalidations[0]], timeout: 2)
    }

    func testGoogleTranslationReportsRestrictionAndDiscardsBoth302Sessions() async throws {
        let fixture = GoogleSessionFixture([.restricted, .restricted, .success])
        let service = GoogleTranslationService(sessionFactory: { fixture.makeSession() })

        do {
            _ = try await service.translate(input)
            XCTFail("Expected Google access restriction")
        } catch {
            let issue = LocalizedMessage.forError(error)
            XCTAssertEqual(issue, .key("service.googleAccessRestricted"))
            L10n.$languageOverride.withValue(.simplifiedChinese) {
                XCTAssertEqual(issue.text, "触发 Google 访问限制，请切换网络节点")
            }
        }
        XCTAssertEqual(fixture.sessionsCreated, 2)
        await fulfillment(of: Array(fixture.invalidations.prefix(2)), timeout: 2)

        let output = try await service.translate(input)
        XCTAssertEqual(output.text, "你好")
        XCTAssertEqual(fixture.sessionsCreated, 3)
    }

    func testGoogleTranslationKeepsGenericHTTPErrorForOther302Redirects() async {
        let fixture = GoogleSessionFixture([.restricted, .otherRedirect])
        let service = GoogleTranslationService(sessionFactory: { fixture.makeSession() })

        do {
            _ = try await service.translate(input)
            XCTFail("Expected a generic HTTP 302 error")
        } catch {
            XCTAssertEqual(error as? TranslationError, .http(302))
        }
        XCTAssertEqual(fixture.sessionsCreated, 2)
        await fulfillment(of: fixture.invalidations, timeout: 2)
    }

    func testLate302KeepsTheReplacementSessionAvailable() async throws {
        let fixture = GoogleSessionFixture([.restricted, .success])
        let session = GoogleTranslationSession(makeSession: { fixture.makeSession() })
        let redirect = HeldGoogleRedirect()
        GoogleRedirectFixtureProtocol.heldRedirect.withLock { $0 = redirect }
        defer { GoogleRedirectFixtureProtocol.heldRedirect.withLock { $0 = nil } }

        let url = GoogleTranslationService.endpoint
        var heldRequest = URLRequest(url: url)
        heldRequest.setValue("hold", forHTTPHeaderField: "X-Fixture-Redirect")
        let request = heldRequest
        let earlier = Task { try await session.data(for: request) }
        defer { earlier.cancel() }
        await fulfillment(of: [redirect.started], timeout: 2)

        let (_, laterResponse) = try await session.data(for: URLRequest(url: url))
        XCTAssertEqual((laterResponse as? HTTPURLResponse)?.statusCode, 200)

        let send = redirect.reply.withLockUnchecked { reply in
            defer { reply = nil }
            return reply
        }
        try XCTUnwrap(send)()
        let (_, earlierResponse) = try await earlier.value
        XCTAssertEqual((earlierResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fixture.sessionsCreated, 2)
        await fulfillment(of: [fixture.invalidations[0]], timeout: 2)
    }

    func testGoogleLanguageDetectionRetries302OnNewSession() async throws {
        let fixture = GoogleSessionFixture([.restricted, .success])
        let detector = GoogleLanguageDetector(sessionFactory: { fixture.makeSession() })

        let code = try await detector.detect(input.text)
        XCTAssertEqual(code, "en")
        XCTAssertEqual(fixture.sessionsCreated, 2)
        await fulfillment(of: [fixture.invalidations[0]], timeout: 2)
    }

    func testGoogleLanguageDetectionDiscardsBoth302SessionsWithoutFurtherRetries() async throws {
        let fixture = GoogleSessionFixture([.restricted, .restricted, .success])
        let detector = GoogleLanguageDetector(sessionFactory: { fixture.makeSession() })

        do {
            _ = try await detector.detect(input.text)
            XCTFail("Expected detection to fail after one retry")
        } catch {
            XCTAssertEqual(error as? TranslationError, .malformed)
        }
        XCTAssertEqual(fixture.sessionsCreated, 2)
        await fulfillment(of: Array(fixture.invalidations.prefix(2)), timeout: 2)

        let code = try await detector.detect(input.text)
        XCTAssertEqual(code, "en")
        XCTAssertEqual(fixture.sessionsCreated, 3)
    }
}

private final class GoogleSessionFixture: Sendable {
    enum Reply: String {
        case restricted
        case otherRedirect
        case success
    }

    let invalidations: [XCTestExpectation]
    private let replies: [Reply]
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init(_ replies: [Reply]) {
        self.replies = replies
        invalidations = replies.indices.map { XCTestExpectation(description: "Invalidated session \($0)") }
    }

    var sessionsCreated: Int { count.withLock { $0 } }

    func makeSession() -> URLSession {
        let index = count.withLock { count in
            defer { count += 1 }
            return count
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GoogleRedirectFixtureProtocol.self]
        configuration.httpAdditionalHeaders = [
            "X-Fixture-Reply": replies.indices.contains(index) ? replies[index].rawValue : "unexpected"
        ]
        let delegate = invalidations.indices.contains(index) ? SessionInvalidation(invalidations[index]) : nil
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}

private final class SessionInvalidation: NSObject, URLSessionDelegate, Sendable {
    private let invalidated: XCTestExpectation

    init(_ invalidated: XCTestExpectation) {
        self.invalidated = invalidated
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        invalidated.fulfill()
    }
}

private final class HeldGoogleRedirect: Sendable {
    let started = XCTestExpectation(description: "Initial request is waiting for its 302")
    let reply = OSAllocatedUnfairLock<(() -> Void)?>(uncheckedState: nil)
}

private final class GoogleRedirectFixtureProtocol: URLProtocol {
    static let heldRedirect = OSAllocatedUnfairLock<HeldGoogleRedirect?>(initialState: nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = request.value(forHTTPHeaderField: "X-Fixture-Reply")
            .flatMap(GoogleSessionFixture.Reply.init(rawValue:))
        let status: Int
        let headers: [String: String]
        let data: Data
        switch reply {
        case .restricted:
            status = 302
            headers = ["Location": "https://www.google.com/sorry/index?continue=fixture"]
            data = Data()
        case .otherRedirect:
            status = 302
            headers = ["Location": "https://www.google.com/redirect?next=/sorry/index"]
            data = Data()
        case .success:
            status = 200
            headers = ["Content-Type": "application/json"]
            data = Data(#"{"src":"en","sentences":[{"trans":"你好"}]}"#.utf8)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let send = { [self] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if reply == .restricted, request.value(forHTTPHeaderField: "X-Fixture-Redirect") == "hold",
           let redirect = Self.heldRedirect.withLock({ $0 }) {
            redirect.reply.withLockUnchecked { $0 = send }
            redirect.started.fulfill()
        } else {
            send()
        }
    }

    override func stopLoading() {}
}
