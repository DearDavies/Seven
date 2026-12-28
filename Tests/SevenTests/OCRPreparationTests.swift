import XCTest
@testable import Seven

@MainActor final class OCRPreparationTests: XCTestCase {
    private struct Failure: Error {}
    private var events: [String] = []

    private func makeDefaults() throws -> UserDefaults {
        let suite = "SevenTests.OCRPreparation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func launch(_ defaults: UserDefaults, identity: String = "1/a", delay: Duration = .milliseconds(20)) -> OCRPreparation {
        events = []
        let preparation = OCRPreparation()
        preparation.activate(defaults: defaults, identity: identity, delay: delay,
                             present: { self.events.append("show") }, dismiss: { self.events.append($0 ? "ready" : "close") })
        return preparation
    }

    private func recognize(_ preparation: OCRPreparation, seconds: TimeInterval, fails: Bool = false) async {
        await Task.detached {
            try? await preparation.track {
                try await Task.sleep(for: .seconds(seconds))
                if fails { throw Failure() }
            }
        }.value
        try? await Task.sleep(for: .milliseconds(50))
    }

    func testSlowFirstRecognitionShowsTheNoticeOncePerBuild() async throws {
        let defaults = try makeDefaults()
        let first = launch(defaults)
        async let one: Void = recognize(first, seconds: 0.3)
        async let two: Void = recognize(first, seconds: 0.3)
        _ = await (one, two)
        XCTAssertEqual(events, ["show", "ready"])
        await recognize(first, seconds: 0.2)
        XCTAssertEqual(events, ["show", "ready"])

        await recognize(launch(defaults), seconds: 0.2)
        XCTAssertEqual(events, [])
        await recognize(launch(defaults, identity: "2/a"), seconds: 0.3)
        XCTAssertEqual(events, ["show", "ready"])
    }

    func testFailureClosesTheNoticeAndKeepsTheNextAttemptEligible() async throws {
        let defaults = try makeDefaults()
        let preparation = launch(defaults)
        await recognize(preparation, seconds: 0.3, fails: true)
        XCTAssertEqual(events, ["show", "close"])
        XCTAssertNil(defaults.string(forKey: OCRPreparation.preparedKey))
        await recognize(preparation, seconds: 0.3)
        XCTAssertEqual(events, ["show", "close", "show", "ready"])
    }

    func testFastRecognitionNeverShowsTheNotice() async throws {
        await recognize(launch(try makeDefaults(), delay: .seconds(5)), seconds: 0)
        XCTAssertFalse(events.contains("show"))
    }
}
