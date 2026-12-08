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

            controller.startIfEligible()
            XCTAssertEqual(backend.startCount, 1)

            controller.isEnabled = false
            XCTAssertFalse(controller.isRunning)
            XCTAssertEqual(backend.stopCount, 1)
            XCTAssertEqual(backend.endSessionCount, 0)

            let reopenedBackend = MockCrashAnalyticsBackend()
            let reopened = CrashAnalyticsController(defaults: defaults, configuration: configuration()) {
                reopenedBackend
            }
            XCTAssertFalse(reopened.isEnabled)
            reopened.startIfEligible()
            XCTAssertFalse(reopened.isRunning)
            XCTAssertEqual(reopenedBackend.startCount, 0)

            reopened.isEnabled = true
            XCTAssertTrue(reopened.isRunning)
            XCTAssertEqual(reopenedBackend.startCount, 1)
        }
    }

    func testSingleOwnerDailySessionLifecycleCoversPassiveLaunchRestartOvernightAndTerminate() throws {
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

            // Passive menu-bar launch does not start a session until a core feature is actually used.
            controller.startIfEligible()
            XCTAssertEqual(backend.startSessionCount, 0)
            XCTAssertEqual(backend.endSessionCount, 0)

            // First core feature usage on Day 1 starts today's single session.
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.startSessionCount, 1)
            XCTAssertEqual(backend.endSessionCount, 0)
            XCTAssertEqual(defaults.string(forKey: CrashAnalyticsController.lastActiveDayKey), "2026-12-08")

            // Further usages on Day 1 do not duplicate sessions.
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.startSessionCount, 1)

            // Restarting the app on the same day does not start a second session for Day 1.
            let restartedBackend = MockCrashAnalyticsBackend()
            let restarted = CrashAnalyticsController(
                defaults: defaults,
                configuration: configuration(),
                calendar: calendar,
                now: { currentDate }
            ) {
                restartedBackend
            }
            restarted.startIfEligible()
            restarted.recordCoreFeatureUsage()
            XCTAssertEqual(restartedBackend.startSessionCount, 0)

            // Resident app stays open overnight into Day 2: first core feature usage closes Day 1 session and starts Day 2.
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 8, minute: 30)))
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.endSessionCount, 1)
            XCTAssertEqual(backend.startSessionCount, 2)
            XCTAssertEqual(defaults.string(forKey: CrashAnalyticsController.lastActiveDayKey), "2026-12-09")

            // Normal termination cleanly ends the active session once.
            controller.endSessionIfActive()
            controller.endSessionIfActive()
            XCTAssertEqual(backend.endSessionCount, 2)

            // Disabling prevents any further day recording.
            controller.isEnabled = false
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10)))
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.startSessionCount, 2)
            XCTAssertEqual(defaults.string(forKey: CrashAnalyticsController.lastActiveDayKey), "2026-12-09")
        }
    }

    func testPrivacySanitizerStripsFreeTextMechanismDataResponseContextsAndRedactsPaths() throws {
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
        event.extra = ["clipboard": "SYNTHETIC_CLIPBOARD_SECRET"]
        event.tags = ["window": "SYNTHETIC_WINDOW_TITLE"]
        event.message = SentryMessage(formatted: "SYNTHETIC_SOURCE_TEXT /Users/alice/Documents/test.png")
        event.transaction = "SYNTHETIC_TRANSACTION"

        let frame = Frame()
        frame.fileName = "/Users/alice/Projects/Seven/Sources/App.swift"
        frame.package = "/Users/alice/Applications/Seven.app"
        frame.contextLine = "let apiKey = \"SYNTHETIC_API_KEY\""
        frame.vars = ["ocr": "SYNTHETIC_OCR_TEXT"]
        let stacktrace = SentryStacktrace(frames: [frame], registers: [:])

        let mechanism = Mechanism(type: "nsexception")
        mechanism.desc = "SYNTHETIC_CRASH_INFO_MESSAGE"
        mechanism.data = [
            "ns_exception_user_info": "/Users/alice/secret.txt",
            "crash_info_messages": "SYNTHETIC_CRASH_INFO_MESSAGE"
        ]
        mechanism.helpLink = "https://example.invalid/SYNTHETIC_API_KEY"

        let exception = Exception(value: "SYNTHETIC_SOURCE_TEXT /Users/alice/secret.txt", type: "NSInvalidArgumentException")
        exception.mechanism = mechanism
        exception.stacktrace = stacktrace
        event.exceptions = [exception]

        let thread = SentryThread(threadId: 1)
        thread.name = "SYNTHETIC_WINDOW_TITLE"
        thread.stacktrace = stacktrace
        event.threads = [thread]

        let debugMeta = DebugMeta()
        debugMeta.codeFile = "/Users/alice/Library/DerivedData/Seven"
        event.debugMeta = [debugMeta]

        event.context = [
            "response": [
                "status_code": 502,
                "headers": ["X-Leak": "/Users/alice/SYNTHETIC_API_KEY"]
            ],
            "device": [
                "name": "Alice-MacBook-Pro",
                "model": "Mac15,3"
            ],
            "os": [
                "name": "macOS",
                "version": "15.0"
            ],
            "ns_exception": [
                "user_info": "SYNTHETIC_OCR_TEXT"
            ]
        ]

        let sanitized = CrashAnalyticsPrivacy.sanitizeEvent(event)
        let serializedData = try JSONSerialization.data(withJSONObject: sanitized.serialize(), options: [])
        let serializedJSON = try XCTUnwrap(String(data: serializedData, encoding: .utf8))

        for forbidden in [
            "alice@example.com",
            "127.0.0.1",
            "Alice-MacBook-Pro",
            "SYNTHETIC_CLIPBOARD_SECRET",
            "SYNTHETIC_WINDOW_TITLE",
            "SYNTHETIC_SOURCE_TEXT",
            "SYNTHETIC_API_KEY",
            "SYNTHETIC_OCR_TEXT",
            "SYNTHETIC_CRASH_INFO_MESSAGE",
            "SYNTHETIC_TRANSACTION",
            "/Users/alice",
            "X-Leak"
        ] {
            XCTAssertFalse(serializedJSON.contains(forbidden), "Serialized Sentry payload must not contain \(forbidden)")
        }

        XCTAssertEqual(sanitized.exceptions?.first?.type, "NSInvalidArgumentException")
        XCTAssertNil(sanitized.exceptions?.first?.value)
        XCTAssertEqual(sanitized.exceptions?.first?.mechanism?.type, "nsexception")
        XCTAssertNil(sanitized.exceptions?.first?.mechanism?.data)
        XCTAssertNil(sanitized.exceptions?.first?.mechanism?.desc)
        XCTAssertEqual(sanitized.exceptions?.first?.stacktrace?.frames.first?.fileName, "/Users/<redacted>/Projects/Seven/Sources/App.swift")
        XCTAssertEqual(sanitized.debugMeta?.first?.codeFile, "/Users/<redacted>/Library/DerivedData/Seven")
        XCTAssertEqual(sanitized.context?["device"]?["model"] as? String, "Mac15,3")
        XCTAssertNil(sanitized.context?["device"]?["name"])
        XCTAssertNil(sanitized.context?["response"])
        XCTAssertNil(sanitized.context?["ns_exception"])
    }

    func testOptOutBlocksTransportAndPurgesQueuedCacheWithoutSendingExitedEnvelope() throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appending(path: "SevenTests.SentryCache.\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        CrashAnalyticsStubURLProtocol.reset(mode: .offlineError)
        let makeSession: () -> URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [CrashAnalyticsStubURLProtocol.self]
            return URLSession(configuration: config)
        }

        let backend = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        let config = configuration(dsn: "https://testkey@example.invalid/12345")

        backend.start(configuration: config)
        backend.startDailySession()
        SentrySDK.capture(message: "offline queued probe")

        // Switch stub to accept requests just before opting out: if stop() fails to block transport first,
        // queued envelopes or an exited session envelope would be delivered.
        CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
        backend.stop()

        XCTAssertTrue(
            CrashAnalyticsStubURLProtocol.capturedBodies.isEmpty,
            "Opt-out must not flush queued envelopes or send an exited session envelope"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: cacheDirectory.path),
            "Opt-out must purge local Sentry cache directory"
        )

        // Rapid re-enable and stop must not resurrect previously purged offline envelopes.
        backend.start(configuration: config)
        backend.stop()
        XCTAssertTrue(CrashAnalyticsStubURLProtocol.capturedBodies.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDirectory.path))
    }

    func testTranslationModelRetryInvokesUsageCallback() throws {
        try withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            let model = TranslationModel(settings: store)
            var usageCalls = 0
            model.onUsage = { usageCalls += 1 }
            model.input = "hello"
            model.translate()
            XCTAssertEqual(usageCalls, 1)

            if let provider = model.serviceResults.first?.id {
                model.retryResult(provider)
                XCTAssertEqual(usageCalls, 2)
            }
        }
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
    private(set) var startSessionCount = 0
    private(set) var endSessionCount = 0
    private(set) var lastConfiguration: CrashAnalyticsConfiguration?

    func start(configuration: CrashAnalyticsConfiguration) {
        startCount += 1
        lastConfiguration = configuration
    }

    func stop() {
        stopCount += 1
    }

    func startDailySession() {
        startSessionCount += 1
    }

    func endDailySession() {
        endSessionCount += 1
    }
}

private final class CrashAnalyticsStubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Mode {
        case offlineError
        case acceptOK
    }

    private static let lock = NSLock()
    private static var mode: Mode = .acceptOK
    private static var bodies: [Data] = []

    static var capturedBodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }

    static func reset(mode: Mode) {
        lock.lock()
        self.mode = mode
        self.bodies = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentMode: Mode
        Self.lock.lock()
        currentMode = Self.mode
        if currentMode == .acceptOK {
            Self.bodies.append(request.httpBody ?? Data())
        }
        Self.lock.unlock()

        switch currentMode {
        case .offlineError:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .acceptOK:
            if let url = request.url,
               let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
