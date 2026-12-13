import XCTest
@testable import Seven

final class AppleTranslationAvailabilityTests: XCTestCase {
    /// Installed-only sessions reject installed packs as notInstalled while translationd loads its cache; the translation must still succeed.
    @MainActor func testMissingPackDuringWarmUpIsRetriedUntilTranslationSucceeds() async throws {
        guard let notInstalled = appleNotInstalledError() else { throw XCTSkip("Installed-only Apple Translation sessions require macOS 26") }
        var calls = 0
        let text = try await AppleInstalledTranslation.retryingWarmUp(interval: .milliseconds(1), limit: 5) {
            calls += 1
            if calls <= 2 { throw notInstalled }
            return "translated"
        }
        XCTAssertEqual(text, "translated")
        XCTAssertEqual(calls, 3)
    }

    @MainActor func testMissingPackPastWarmUpIsReported() async throws {
        guard let notInstalled = appleNotInstalledError() else { throw XCTSkip("Installed-only Apple Translation sessions require macOS 26") }
        var calls = 0
        do {
            _ = try await AppleInstalledTranslation.retryingWarmUp(interval: .milliseconds(1), limit: 5) { () async throws -> String in
                calls += 1
                throw notInstalled
            }
            XCTFail("A pack that stays missing must be reported")
        } catch {
            XCTAssertTrue(AppleInstalledTranslation.isLanguagePackMissing(error))
        }
        XCTAssertEqual(calls, 6)
    }

    @MainActor func testOtherTranslationErrorsAreNotRetried() async throws {
        guard appleNotInstalledError() != nil, let internalError = appleInternalError() else {
            throw XCTSkip("Installed-only Apple Translation sessions require macOS 26")
        }
        var calls = 0
        do {
            _ = try await AppleInstalledTranslation.retryingWarmUp(interval: .milliseconds(1), limit: 5) { () async throws -> String in
                calls += 1
                throw internalError
            }
            XCTFail("The error must propagate")
        } catch {
            XCTAssertFalse(AppleInstalledTranslation.isLanguagePackMissing(error))
        }
        XCTAssertEqual(calls, 1)
    }

    func testOnlyTheNotInstalledErrorCountsAsAMissingPack() throws {
        guard let notInstalled = appleNotInstalledError(), let internalError = appleInternalError() else {
            throw XCTSkip("Installed-only Apple Translation sessions require macOS 26")
        }
        XCTAssertTrue(AppleInstalledTranslation.isLanguagePackMissing(notInstalled))
        XCTAssertFalse(AppleInstalledTranslation.isLanguagePackMissing(internalError))
        XCTAssertFalse(AppleInstalledTranslation.isLanguagePackMissing(CancellationError()))
    }

    /// translationd answers "supported" for installed pairs right after it relaunches; the pair must not be reported as needing a download.
    func testInstalledPairReportedAsSupportedDuringWarmUpIsInstalled() async {
        let statuses = ScriptedPairStatuses(
            installed: [("fr", "zh-Hans")],
            falseSupportedReads: 2
        )
        let checker = SystemAppleTranslationAvailability(statuses: statuses, recheckInterval: .milliseconds(1), recheckLimit: 5)

        let availability = await checker.availability(source: "fr", target: "zh-Hans")

        XCTAssertEqual(availability, .installed)
        let reads = await statuses.reads(from: "fr", to: "zh-Hans")
        XCTAssertEqual(reads, 3)
    }

    func testPairStillSupportedAfterRechecksListsMissingLanguage() async {
        let statuses = ScriptedPairStatuses(installed: [("zh-Hans", "en")], falseSupportedReads: 0)
        let checker = SystemAppleTranslationAvailability(statuses: statuses, recheckInterval: .milliseconds(1), recheckLimit: 3)

        let availability = await checker.availability(source: "fr", target: "zh-Hans")

        XCTAssertEqual(availability, .requiresDownload(["fr"]))
    }

    /// Cancelling during the warm-up recheck must not fall through to the endpoint scan, which queries every supported language.
    func testCancelledCheckStopsQueryingTranslationd() async {
        let statuses = ScriptedPairStatuses(installed: [], falseSupportedReads: 0)
        let checker = SystemAppleTranslationAvailability(statuses: statuses, recheckInterval: .seconds(10), recheckLimit: 5)
        let check = Task { await checker.availability(source: "fr", target: "zh-Hans") }
        while await statuses.totalReads() == 0 { await Task.yield() }

        check.cancel()
        _ = await check.value

        let reads = await statuses.totalReads()
        XCTAssertEqual(reads, 1)
    }

    func testUnsupportedPairIsNotRechecked() async {
        let statuses = ScriptedPairStatuses(installed: [], falseSupportedReads: 0, unsupported: ["xx"])
        let checker = SystemAppleTranslationAvailability(statuses: statuses, recheckInterval: .milliseconds(1), recheckLimit: 5)

        let availability = await checker.availability(source: "xx", target: "en")

        XCTAssertEqual(availability, .unsupported)
        let reads = await statuses.reads(from: "xx", to: "en")
        XCTAssertEqual(reads, 1)
    }
}

/// Answers "supported" for every pair during the first `falseSupportedReads` reads, then the real installed state.
private actor ScriptedPairStatuses: AppleLanguagePairStatusReading {
    private let installed: Set<[String]>
    private let unsupported: Set<String>
    private var remainingFalseReads: Int
    private var readCounts: [[String]: Int] = [:]

    init(installed: [(String, String)], falseSupportedReads: Int, unsupported: Set<String> = []) {
        let minimal = { (code: String) in Locale.Language(identifier: code).minimalIdentifier }
        self.installed = Set(installed.flatMap { [[minimal($0.0), minimal($0.1)], [minimal($0.1), minimal($0.0)]] })
        self.unsupported = unsupported
        remainingFalseReads = falseSupportedReads
    }

    func status(from source: Locale.Language, to target: Locale.Language) -> AppleLanguagePairStatus {
        let pair = [source.minimalIdentifier, target.minimalIdentifier]
        readCounts[pair, default: 0] += 1
        if pair.contains(where: unsupported.contains) { return .unsupported }
        if remainingFalseReads > 0 { remainingFalseReads -= 1; return .supported }
        return installed.contains(pair) ? .installed : .supported
    }

    func supportedLanguages() -> [Locale.Language] {
        ["zh-Hans", "en", "fr", "ja"].map(Locale.Language.init(identifier:))
    }

    func totalReads() -> Int { readCounts.values.reduce(0, +) }

    func reads(from source: String, to target: String) -> Int {
        readCounts[[Locale.Language(identifier: source).minimalIdentifier, Locale.Language(identifier: target).minimalIdentifier], default: 0]
    }
}
