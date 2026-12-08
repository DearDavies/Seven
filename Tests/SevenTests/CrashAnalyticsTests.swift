import Foundation
import Sentry
import XCTest
@testable import Seven

@MainActor
final class CrashAnalyticsTests: XCTestCase {
    nonisolated private static let appIdentifier = "com.crissun.seven"
    nonisolated private static let validDSN = "https://publickey123@o123456.ingest.us.sentry.io/789012"

    private func configuration(
        identifier: String? = appIdentifier,
        development: Bool = false,
        version: String? = "1.2.3",
        build: String? = "42",
        dsn: String? = validDSN
    ) -> CrashAnalyticsConfiguration {
        CrashAnalyticsConfiguration(
            bundleIdentifier: identifier,
            isDevelopmentBuild: development,
            version: version,
            build: build,
            dsn: dsn
        )
    }

    func testIneligibleBuildsNeverCreateOrStartBackend() throws {
        try withDefaults { defaults in
            let cases: [(CrashAnalyticsConfiguration, CrashAnalyticsConfiguration.Availability)] = [
                (configuration(development: true), .development),
                (configuration(identifier: "com.crissun.seven.trial"), .development),
                (configuration(identifier: nil), .development),
                (configuration(dsn: nil), .unconfigured),
                (configuration(dsn: ""), .unconfigured),
                (configuration(dsn: "http://publickey123@o123456.ingest.us.sentry.io/789012"), .unconfigured),
                (configuration(dsn: "https://o123456.ingest.us.sentry.io/789012"), .unconfigured),
                (configuration(dsn: "https://publickey123@o123456.ingest.us.sentry.io/not-a-number"), .unconfigured)
            ]

            for (config, expected) in cases {
                let controller = CrashAnalyticsController(defaults: defaults, configuration: config) {
                    XCTFail("Ineligible builds must not instantiate crash analytics backend")
                    return MockCrashAnalyticsBackend()
                }
                controller.startIfEligible()
                controller.recordCoreFeatureUsage()
                XCTAssertEqual(controller.availability, expected)
                XCTAssertFalse(controller.isRunning)
            }
        }
    }

    func testEnabledPreferenceDefaultsOnPersistsAndTogglesBackend() throws {
        try withDefaults { defaults in
            let backend = MockCrashAnalyticsBackend()
            let controller = CrashAnalyticsController(defaults: defaults, configuration: configuration()) {
                backend
            }

            XCTAssertTrue(controller.isEnabled)
            XCTAssertFalse(controller.isRunning)

            controller.startIfEligible()
            XCTAssertTrue(controller.isRunning)
            XCTAssertEqual(backend.startCount, 1)
            XCTAssertEqual(backend.lastConfiguration?.dsn, Self.validDSN)
            XCTAssertEqual(backend.lastConfiguration?.releaseName, "com.crissun.seven@1.2.3+42")
            XCTAssertEqual(backend.lastConfiguration?.environment, "production")

            // Calling startIfEligible again while already running is a no-op.
            controller.startIfEligible()
            XCTAssertEqual(backend.startCount, 1)

            // Disabling stops immediately and persists preference.
            controller.isEnabled = false
            XCTAssertFalse(controller.isRunning)
            XCTAssertEqual(backend.stopCount, 1)

            // Reopening respects persisted disabled preference.
            let reopenedBackend = MockCrashAnalyticsBackend()
            let reopened = CrashAnalyticsController(defaults: defaults, configuration: configuration()) {
                reopenedBackend
            }
            XCTAssertFalse(reopened.isEnabled)
            reopened.startIfEligible()
            XCTAssertFalse(reopened.isRunning)
            XCTAssertEqual(reopenedBackend.startCount, 0)

            // Re-enabling starts immediately.
            reopened.isEnabled = true
            XCTAssertTrue(reopened.isRunning)
            XCTAssertEqual(reopenedBackend.startCount, 1)
        }
    }

    func testCoreFeatureUsageRollsOverSessionOncePerNewCalendarDay() throws {
        try withDefaults { defaults in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

            var currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9)))
            let backend = MockCrashAnalyticsBackend()
            let controller = CrashAnalyticsController(
                defaults: defaults,
                configuration: configuration(),
                calendar: calendar,
                now: { currentDate }
            ) {
                backend
            }

            controller.startIfEligible()

            // Launch day already started a fresh session; recording usage marks today without duplicating the session.
            controller.recordCoreFeatureUsage()
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.rolloverCount, 0)
            XCTAssertEqual(defaults.string(forKey: CrashAnalyticsController.lastActiveDayKey), "2026-12-08")

            // App stays open across midnight; first core feature usage on Day 2 rolls over the session once.
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 8, minute: 30)))
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.rolloverCount, 1)
            XCTAssertEqual(defaults.string(forKey: CrashAnalyticsController.lastActiveDayKey), "2026-12-09")

            // Further usages on Day 2 do not roll over again.
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 17, minute: 0)))
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.rolloverCount, 1)

            // Disabling stops tracking on subsequent days.
            controller.isEnabled = false
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10)))
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.rolloverCount, 1)
            XCTAssertEqual(defaults.string(forKey: CrashAnalyticsController.lastActiveDayKey), "2026-12-09")
        }
    }

    func testPrivacySanitizerStripsPIIAndRedactsLocalUserPaths() {
        XCTAssertEqual(
            CrashAnalyticsPrivacy.sanitizeString("Failed at /Users/alice/Projects/Seven/App.swift:42"),
            "Failed at /Users/<redacted>/Projects/Seven/App.swift:42"
        )
        XCTAssertEqual(
            CrashAnalyticsPrivacy.sanitizeString("Path /private/Users/bob/Library/Application Support/Seven"),
            "Path /Users/<redacted>/Library/Application Support/Seven"
        )
        XCTAssertEqual(
            CrashAnalyticsPrivacy.sanitizeString("/Applications/Seven.app/Contents/MacOS/Seven"),
            "/Applications/Seven.app/Contents/MacOS/Seven"
        )

        let event = Event(level: .error)
        let user = User()
        user.email = "alice@example.com"
        user.ipAddress = "127.0.0.1"
        event.user = user
        event.request = SentryRequest()
        event.breadcrumbs = [Breadcrumb(level: .info, category: "ui")]
        event.serverName = "Alice-MacBook-Pro.local"
        event.extra = ["clipboard": "secret text"]
        event.message = SentryMessage(formatted: "Crash in /Users/alice/Documents/test.png")

        let frame = Frame()
        frame.fileName = "/Users/alice/Projects/Seven/Sources/App.swift"
        frame.package = "/Users/alice/Applications/Seven.app"
        let stacktrace = SentryStacktrace(frames: [frame], registers: [:])

        let exception = Exception(value: "File missing at /Users/alice/secret.txt", type: "NSError")
        exception.stacktrace = stacktrace
        event.exceptions = [exception]

        let debugMeta = DebugMeta()
        debugMeta.codeFile = "/Users/alice/Library/DerivedData/Seven"
        event.debugMeta = [debugMeta]

        let sanitized = CrashAnalyticsPrivacy.sanitizeEvent(event)
        XCTAssertNil(sanitized.user)
        XCTAssertNil(sanitized.request)
        XCTAssertNil(sanitized.breadcrumbs)
        XCTAssertNil(sanitized.serverName)
        XCTAssertNil(sanitized.extra)
        XCTAssertEqual(sanitized.message?.formatted, "Crash in /Users/<redacted>/Documents/test.png")
        XCTAssertEqual(sanitized.exceptions?.first?.value, "File missing at /Users/<redacted>/secret.txt")
        XCTAssertEqual(sanitized.exceptions?.first?.stacktrace?.frames.first?.fileName, "/Users/<redacted>/Projects/Seven/Sources/App.swift")
        XCTAssertEqual(sanitized.exceptions?.first?.stacktrace?.frames.first?.package, "/Users/<redacted>/Applications/Seven.app")
        XCTAssertEqual(sanitized.debugMeta?.first?.codeFile, "/Users/<redacted>/Library/DerivedData/Seven")
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "SevenTests.CrashAnalytics." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}

@MainActor
private final class MockCrashAnalyticsBackend: CrashAnalyticsBackend {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var rolloverCount = 0
    private(set) var lastConfiguration: CrashAnalyticsConfiguration?

    func start(configuration: CrashAnalyticsConfiguration) {
        startCount += 1
        lastConfiguration = configuration
    }

    func stop() {
        stopCount += 1
    }

    func rolloverDailySession() {
        rolloverCount += 1
    }
}
