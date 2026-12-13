import XCTest
@testable import Seven

final class AppleTranslationAvailabilityTests: XCTestCase {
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

    func reads(from source: String, to target: String) -> Int {
        readCounts[[Locale.Language(identifier: source).minimalIdentifier, Locale.Language(identifier: target).minimalIdentifier], default: 0]
    }
}
