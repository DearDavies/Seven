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

    func testSingleOwnerDailySessionLifecycleCoversPassiveLaunchSameDayRestartOvernightAndTerminate() throws {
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

            // First core feature usage on Day 1 starts today's session.
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.startSessionCount, 1)
            XCTAssertEqual(backend.endSessionCount, 0)

            // Further usages on Day 1 in the same process do not duplicate sessions.
            controller.recordCoreFeatureUsage()
            XCTAssertEqual(backend.startSessionCount, 1)

            // Normal termination cleanly ends the active session once.
            controller.endSessionIfActive()
            controller.endSessionIfActive()
            XCTAssertEqual(backend.endSessionCount, 1)

            // Restarting on the same day starts a live session for the new process on first core feature usage
            // so any subsequent crash is attributed to an active Release Health session.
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
            XCTAssertEqual(restartedBackend.startSessionCount, 0)
            restarted.recordCoreFeatureUsage()
            XCTAssertEqual(restartedBackend.startSessionCount, 1)
            restarted.recordCoreFeatureUsage()
            XCTAssertEqual(restartedBackend.startSessionCount, 1)

            // Resident app stays open overnight into Day 2: first core feature usage closes Day 1 session and starts Day 2.
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 8, minute: 30)))
            restarted.recordCoreFeatureUsage()
            XCTAssertEqual(restartedBackend.endSessionCount, 1)
            XCTAssertEqual(restartedBackend.startSessionCount, 2)

            // Disabling prevents any further session creation.
            restarted.isEnabled = false
            currentDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10)))
            restarted.recordCoreFeatureUsage()
            XCTAssertEqual(restartedBackend.startSessionCount, 2)
        }
    }

    func testPrivacySanitizerStripsFreeTextMechanismDataResponseContextsAndRedactsPaths() throws {
        let aliceHome = ["", "Users", "alice"].joined(separator: "/")
        let bobPrivateHome = ["", "private", "Users", "bob"].joined(separator: "/")
        let redactedHome = ["", "Users", "<redacted>"].joined(separator: "/")

        XCTAssertEqual(
            CrashAnalyticsPrivacy.sanitizeString("Failed at \(aliceHome)/Projects/Seven/App.swift:42"),
            "Failed at \(redactedHome)/Projects/Seven/App.swift:42"
        )
        XCTAssertEqual(
            CrashAnalyticsPrivacy.sanitizeString("Path \(bobPrivateHome)/Library/Application Support/Seven"),
            "Path \(redactedHome)/Library/Application Support/Seven"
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
        event.message = SentryMessage(formatted: "SYNTHETIC_SOURCE_TEXT \(aliceHome)/Documents/test.png")
        event.transaction = "SYNTHETIC_TRANSACTION"

        let frame = Frame()
        frame.fileName = "\(aliceHome)/Projects/Seven/Sources/App.swift"
        frame.package = "\(aliceHome)/Applications/Seven.app"
        frame.contextLine = "let apiKey = \"SYNTHETIC_API_KEY\""
        frame.vars = ["ocr": "SYNTHETIC_OCR_TEXT"]
        let stacktrace = SentryStacktrace(frames: [frame], registers: [:])

        let mechanism = Mechanism(type: "nsexception")
        mechanism.desc = "SYNTHETIC_CRASH_INFO_MESSAGE"
        mechanism.data = [
            "ns_exception_user_info": "\(aliceHome)/secret.txt",
            "crash_info_messages": "SYNTHETIC_CRASH_INFO_MESSAGE"
        ]
        mechanism.helpLink = "https://example.invalid/SYNTHETIC_API_KEY"

        let exception = Exception(value: "SYNTHETIC_SOURCE_TEXT \(aliceHome)/secret.txt", type: "NSInvalidArgumentException")
        exception.mechanism = mechanism
        exception.stacktrace = stacktrace
        event.exceptions = [exception]

        let thread = SentryThread(threadId: 1)
        thread.name = "SYNTHETIC_WINDOW_TITLE"
        thread.stacktrace = stacktrace
        event.threads = [thread]

        let debugMeta = DebugMeta()
        debugMeta.codeFile = "\(aliceHome)/Library/DerivedData/Seven"
        event.debugMeta = [debugMeta]

        event.context = [
            "response": [
                "status_code": 502,
                "headers": ["X-Leak": "\(aliceHome)/SYNTHETIC_API_KEY"]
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
            aliceHome,
            "X-Leak"
        ] {
            XCTAssertFalse(serializedJSON.contains(forbidden), "Serialized Sentry payload must not contain \(forbidden)")
        }

        XCTAssertEqual(sanitized.exceptions?.first?.type, "NSInvalidArgumentException")
        XCTAssertNil(sanitized.exceptions?.first?.value)
        XCTAssertEqual(sanitized.exceptions?.first?.mechanism?.type, "nsexception")
        XCTAssertNil(sanitized.exceptions?.first?.mechanism?.data)
        XCTAssertNil(sanitized.exceptions?.first?.mechanism?.desc)
        XCTAssertEqual(sanitized.exceptions?.first?.stacktrace?.frames.first?.fileName, "\(redactedHome)/Projects/Seven/Sources/App.swift")
        XCTAssertEqual(sanitized.debugMeta?.first?.codeFile, "\(redactedHome)/Library/DerivedData/Seven")
        XCTAssertEqual(sanitized.context?["device"]?["model"] as? String, "Mac15,3")
        XCTAssertNil(sanitized.context?["device"]?["name"])
        XCTAssertNil(sanitized.context?["response"])
        XCTAssertNil(sanitized.context?["ns_exception"])
    }

    func testStableCacheRootPersistsInstallationIDAndOfflineQueueAcrossRestartsUntilOptOut() async throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appending(path: "SevenTests.SentryCache.\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let makeSession: () -> URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [CrashAnalyticsStubURLProtocol.self]
            return URLSession(configuration: config)
        }
        let config = configuration(dsn: "https://testkey@example.invalid/12345")

        // Run 1: offline network queues an envelope and establishes a stable INSTALLATION ID in cacheDirectory.
        CrashAnalyticsStubURLProtocol.reset(mode: .offlineError)
        let run1 = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        run1.start(configuration: config)
        run1.startDailySession()
        SentrySDK.capture(error: NSError(domain: "SevenTestDomain", code: 1))

        let sawOfflineAttempt = await waitUntil(timeout: 3.0) {
            CrashAnalyticsStubURLProtocol.offlineAttemptCount >= 1
        }
        XCTAssertTrue(sawOfflineAttempt, "Expected offline transport attempt to queue envelope on disk")
        let installationID1 = findInstallationID(under: cacheDirectory)
        XCTAssertNotNil(installationID1, "Expected stable Sentry INSTALLATION file in private cache root")

        // Simulate app restart while still opted in (do NOT call stop(), which represents opt-out).
        SentrySDK.close()

        // Run 2: relaunch with the same cacheDirectory replays the queued envelope and keeps the same INSTALLATION ID.
        CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
        let run2 = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        run2.start(configuration: config)

        let replayed = await waitUntil(timeout: 3.0) {
            CrashAnalyticsStubURLProtocol.acceptedCount >= 1
        }
        XCTAssertTrue(replayed, "Expected queued envelope from previous consented run to replay on next launch")
        XCTAssertEqual(findInstallationID(under: cacheDirectory), installationID1)

        // Now queue another offline envelope, then opt out: stop() must block any delivery (including exited session)
        // and wipe the cache directory so a later re-enable never replays pre-opt-out data.
        CrashAnalyticsStubURLProtocol.reset(mode: .offlineError)
        run2.startDailySession()
        SentrySDK.capture(error: NSError(domain: "SevenTestDomain", code: 2))
        let queuedBeforeOptOut = await waitUntil(timeout: 3.0) {
            CrashAnalyticsStubURLProtocol.offlineAttemptCount >= 1
        }
        XCTAssertTrue(queuedBeforeOptOut)

        CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
        run2.stop()

        XCTAssertEqual(
            CrashAnalyticsStubURLProtocol.acceptedCount,
            0,
            "Opt-out must not flush queued envelopes or send an exited session envelope"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: cacheDirectory.path),
            "Opt-out must purge local Sentry cache directory"
        )

        // Run 3: re-enabling after opt-out must not replay purged pre-opt-out envelopes.
        let run3 = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        run3.start(configuration: config)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(CrashAnalyticsStubURLProtocol.acceptedCount, 0)
        run3.stop()
    }

    func testConcurrentRevokeRightBeforeCreateDataTaskDoesNotCrash() {
        let gate = CrashAnalyticsTransportGate()
        let forwardSession = URLSession(configuration: .ephemeral)
        let token = gate.activate(forwardSession: forwardSession)

        // Deterministically revoke the token (and invalidate forwardSession) immediately before createDataTask locks.
        gate.beforeCreateTask = {
            gate.revoke(token: token)
        }

        let request = URLRequest(url: URL(string: "https://example.invalid/api/12345/envelope/")!)
        let task = gate.createDataTask(token: token, request: request) { _, _, _ in }
        XCTAssertNil(task, "Revoked token must return nil without calling dataTask(with:) on an invalidated URLSession")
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

    private func findInstallationID(under root: URL) -> String? {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == "INSTALLATION" {
            if let value = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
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

private final class CrashAnalyticsStubURLProtocol: URLProtocol {
    enum Mode {
        case offlineError
        case acceptOK
    }

    private static let lock = NSLock()
    private static var mode: Mode = .acceptOK
    private static var accepted = 0
    private static var offlineAttempts = 0

    static var acceptedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return accepted
    }

    static var offlineAttemptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return offlineAttempts
    }

    static func reset(mode: Mode) {
        lock.lock()
        self.mode = mode
        self.accepted = 0
        self.offlineAttempts = 0
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentMode: Mode
        Self.lock.lock()
        currentMode = Self.mode
        switch currentMode {
        case .offlineError:
            Self.offlineAttempts += 1
        case .acceptOK:
            Self.accepted += 1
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
