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

        let gen1 = UUID().uuidString
        let gen2 = UUID().uuidString

        // Run 1: offline network queues an envelope and establishes a stable INSTALLATION ID in cacheDirectory.
        CrashAnalyticsStubURLProtocol.reset(mode: .offlineError)
        let run1 = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        run1.start(configuration: config, consentGenerationID: gen1)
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

        // Run 2: relaunch with the same consent generation replays the queued envelope and keeps the same INSTALLATION ID.
        CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
        let run2 = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        run2.start(configuration: config, consentGenerationID: gen1)

        let replayed = await waitUntil(timeout: 3.0) {
            CrashAnalyticsStubURLProtocol.acceptedCount >= 1
        }
        XCTAssertTrue(replayed, "Expected queued envelope from previous consented run to replay on next launch")
        XCTAssertEqual(findInstallationID(under: cacheDirectory), installationID1)

        // Now queue another offline envelope, then opt out: stop() must block any delivery (including exited session)
        // and wipe the retired generation directory so a later re-enable never replays pre-opt-out data.
        CrashAnalyticsStubURLProtocol.reset(mode: .offlineError)
        run2.startDailySession()
        SentrySDK.capture(error: NSError(domain: "SevenTestDomain", code: 2))
        let queuedBeforeOptOut = await waitUntil(timeout: 3.0) {
            CrashAnalyticsStubURLProtocol.offlineAttemptCount >= 1
        }
        XCTAssertTrue(queuedBeforeOptOut)

        CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
        run2.stop(retiredGenerationID: gen1)

        XCTAssertEqual(
            CrashAnalyticsStubURLProtocol.acceptedCount,
            0,
            "Opt-out must not flush queued envelopes or send an exited session envelope"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: cacheDirectory.appending(path: gen1).path),
            "Opt-out must purge retired generation cache directory"
        )

        // Run 3: re-enabling with a new consent generation must not replay purged pre-opt-out envelopes.
        let run3 = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
        run3.start(configuration: config, consentGenerationID: gen2)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(CrashAnalyticsStubURLProtocol.acceptedCount, 0)
        run3.stop(retiredGenerationID: gen2)
    }

    func testOptOutRetiresConsentGenerationEvenWhenCacheDeletionFailsAndPurgesLater() async throws {
        try await withDefaultsAsync { defaults in
            let cacheDirectory = FileManager.default.temporaryDirectory
                .appending(path: "SevenTests.SentryDeleteFail.\(UUID().uuidString)", directoryHint: .isDirectory)
            defer {
                Self.restoreWritablePermissions(under: cacheDirectory)
                try? FileManager.default.removeItem(at: cacheDirectory)
            }

            let makeSession: () -> URLSession = {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [CrashAnalyticsStubURLProtocol.self]
                return URLSession(configuration: config)
            }
            let config = configuration(dsn: "https://testkey@example.invalid/12345")

            CrashAnalyticsStubURLProtocol.reset(mode: .offlineError)
            let controller = CrashAnalyticsController(defaults: defaults, configuration: config) {
                SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
            }
            controller.startIfEligible()
            let firstGeneration = try XCTUnwrap(controller.activeConsentGenerationID)
            let firstGenDir = cacheDirectory.appending(path: firstGeneration, directoryHint: .isDirectory)

            controller.recordCoreFeatureUsage()
            SentrySDK.capture(error: NSError(domain: "SevenDeleteFail", code: 1))
            let queued = await waitUntil(timeout: 3.0) {
                CrashAnalyticsStubURLProtocol.offlineAttemptCount >= 1
            }
            XCTAssertTrue(queued)

            // Simulate transient I/O deletion failure by making the cache root non-writable during opt-out.
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: firstGenDir.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cacheDirectory.path)

            CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
            controller.isEnabled = false
            XCTAssertNil(controller.activeConsentGenerationID)
            XCTAssertEqual(CrashAnalyticsStubURLProtocol.acceptedCount, 0)
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: firstGenDir.path),
                "Simulated I/O failure should leave old cache directory temporarily on disk"
            )
            XCTAssertEqual(
                defaults.stringArray(forKey: CrashAnalyticsController.retiredGenerationsKey),
                [firstGeneration]
            )

            // Restore permissions and re-enable in a new controller: must use a new generation, never replay old envelopes,
            // and clean up the previously retired generation directory.
            Self.restoreWritablePermissions(under: cacheDirectory)
            let reopened = CrashAnalyticsController(defaults: defaults, configuration: config) {
                SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory, makeForwardSession: makeSession)
            }
            reopened.isEnabled = true
            let secondGeneration = try XCTUnwrap(reopened.activeConsentGenerationID)
            XCTAssertNotEqual(secondGeneration, firstGeneration)
            try await Task.sleep(for: .milliseconds(300))

            XCTAssertEqual(
                CrashAnalyticsStubURLProtocol.acceptedCount,
                0,
                "Re-enabling after a failed cache deletion must never replay pre-opt-out envelopes"
            )
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: firstGenDir.path),
                "Previously failed retired cache directory should be purged on retry"
            )
            XCTAssertNil(defaults.stringArray(forKey: CrashAnalyticsController.retiredGenerationsKey))
            reopened.isEnabled = false
        }
    }

    func testInterruptedOptOutRetiresLingeringGenerationOnNextLaunch() throws {
        try withDefaults { defaults in
            let lingering = UUID().uuidString
            defaults.set(false, forKey: CrashAnalyticsController.enabledKey)
            defaults.set(lingering, forKey: CrashAnalyticsController.consentGenerationKey)

            let backend = MockCrashAnalyticsBackend()
            let controller = CrashAnalyticsController(defaults: defaults, configuration: configuration()) {
                backend
            }
            controller.startIfEligible()

            XCTAssertFalse(controller.isRunning)
            XCTAssertEqual(backend.startCount, 0)
            XCTAssertNil(controller.activeConsentGenerationID)
            XCTAssertEqual(backend.purgedGenerations, [lingering])
            XCTAssertNil(defaults.stringArray(forKey: CrashAnalyticsController.retiredGenerationsKey))
        }
    }

    func testInvalidOrTraversalGenerationIDsAreRejectedAndCannotTouchOutsideSentinel() throws {
        try withDefaults { defaults in
            let parentDir = FileManager.default.temporaryDirectory
                .appending(path: "SevenTests.SentryBoundary.\(UUID().uuidString)", directoryHint: .isDirectory)
            let cacheDirectory = parentDir.appending(path: "SentryCache", directoryHint: .isDirectory)
            let sentinelFile = parentDir.appending(path: "sentinel.txt")
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: sentinelFile)
            defer { try? FileManager.default.removeItem(at: parentDir) }

            let backend = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory)
            let remaining = backend.purgeRetiredGenerations(
                ["..", "../sentinel.txt", "not-a-uuid", "nested/path", ""],
                activeGenerationID: nil
            )
            XCTAssertTrue(remaining.isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: sentinelFile.path))

            defaults.set("../sentinel.txt", forKey: CrashAnalyticsController.consentGenerationKey)
            defaults.set(["..", "../sentinel.txt"], forKey: CrashAnalyticsController.retiredGenerationsKey)
            let mockBackend = MockCrashAnalyticsBackend()
            let controller = CrashAnalyticsController(defaults: defaults, configuration: configuration()) {
                mockBackend
            }
            XCTAssertNil(controller.activeConsentGenerationID)
            controller.startIfEligible()
            let freshID = try XCTUnwrap(controller.activeConsentGenerationID)
            XCTAssertNotNil(UUID(uuidString: freshID))
            XCTAssertTrue(FileManager.default.fileExists(atPath: sentinelFile.path))
        }
    }

    func testInterruptedOptOutWithClearedDefaultsStillSweepsOrphanedGenerationOnDisabledLaunch() throws {
        try withDefaults { defaults in
            let cacheDirectory = FileManager.default.temporaryDirectory
                .appending(path: "SevenTests.SentryOrphan.\(UUID().uuidString)", directoryHint: .isDirectory)
            let orphanID = UUID().uuidString
            let orphanDir = cacheDirectory.appending(path: orphanID, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
            try Data("report".utf8).write(to: orphanDir.appending(path: "crash.json"))
            defer { try? FileManager.default.removeItem(at: cacheDirectory) }

            defaults.set(false, forKey: CrashAnalyticsController.enabledKey)
            let controller = CrashAnalyticsController(defaults: defaults, configuration: configuration()) {
                SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory)
            }
            controller.startIfEligible()

            XCTAssertFalse(controller.isRunning)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: orphanDir.path),
                "Disabled launch must sweep orphaned UUID generation caches even if retirement keys were lost"
            )
        }
    }

    func testUnsearchableCacheRootKeepsRetiredGenerationPendingUntilPermissionsRecover() throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appending(path: "SevenTests.SentryNoSearch.\(UUID().uuidString)", directoryHint: .isDirectory)
        let retiredID = UUID().uuidString
        let retiredDir = cacheDirectory.appending(path: retiredID, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: retiredDir, withIntermediateDirectories: true)
        try Data("queued".utf8).write(to: retiredDir.appending(path: "envelope.json"))
        defer {
            Self.restoreWritablePermissions(under: cacheDirectory)
            try? FileManager.default.removeItem(at: cacheDirectory)
        }

        // Remove search/read/write bits on the cache root so fileExists returns false and removeItem fails with EACCES.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cacheDirectory.path)

        let backend = SentryCrashAnalyticsBackend(cacheDirectory: cacheDirectory)
        let stillPending = backend.purgeRetiredGenerations([retiredID], activeGenerationID: nil)
        XCTAssertEqual(stillPending, [retiredID], "Permission errors on cache root must keep retired ID for retry")

        // Restore permissions and confirm retry removes the directory and clears pending list.
        Self.restoreWritablePermissions(under: cacheDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retiredDir.path))
        let afterRecovery = backend.purgeRetiredGenerations(stillPending, activeGenerationID: nil)
        XCTAssertTrue(afterRecovery.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: retiredDir.path))
    }

    func testSymlinkCacheRootRefusesEnumerationAndPreservesExternalUUIDSentinel() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SevenTests.SentrySymlink.\(UUID().uuidString)", directoryHint: .isDirectory)
        let externalTarget = root.appending(path: "ExternalTarget", directoryHint: .isDirectory)
        let externalUUID = UUID().uuidString
        let externalUUIDDir = externalTarget.appending(path: externalUUID, directoryHint: .isDirectory)
        let externalSentinel = externalUUIDDir.appending(path: "keep.txt")
        let symlinkCacheRoot = root.appending(path: "SentryCache", directoryHint: .isDirectory)

        try FileManager.default.createDirectory(at: externalUUIDDir, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: externalSentinel)
        try FileManager.default.createSymbolicLink(at: symlinkCacheRoot, withDestinationURL: externalTarget)
        defer { try? FileManager.default.removeItem(at: root) }

        let backend = SentryCrashAnalyticsBackend(cacheDirectory: symlinkCacheRoot)
        let remaining = backend.purgeRetiredGenerations([externalUUID], activeGenerationID: nil)
        XCTAssertEqual(remaining, [externalUUID], "Symlinked cache root must not be followed or cleared")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: externalSentinel.path),
            "External UUID directory behind a symlinked cache root must remain untouched"
        )

        // Starting into a symlinked cache root must also refuse to create directories inside the external target.
        let newGen = UUID().uuidString
        backend.start(configuration: configuration(dsn: "https://testkey@example.invalid/12345"), consentGenerationID: newGen)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: externalTarget.appending(path: newGen).path),
            "start() must refuse to follow a symlinked cache root"
        )
    }

    func testRevokedTokenOverlappingStopLoadingDoesNotDeliverErrorAfterStopLoading() {
        let request = URLRequest(url: URL(string: "https://example.invalid/api/12345/envelope/")!)
        let client = StopOnReceiveURLProtocolClient()
        let proto = CrashAnalyticsTransportURLProtocol(request: request, cachedResponse: nil, client: client)

        CrashAnalyticsTransportGate.shared.beforeCreateTask = {
            proto.stopLoading()
        }
        defer { CrashAnalyticsTransportGate.shared.beforeCreateTask = nil }

        proto.startLoading()
        XCTAssertEqual(client.didFailCount, 0, "stopLoading() overlapping revoked token rejection must not deliver didFailWithError")
    }

    func testURLProtocolDoesNotDeliverDataOrFinishAfterStopLoadingInDidReceive() async throws {
        CrashAnalyticsStubURLProtocol.reset(mode: .acceptOK)
        let forwardConfig = URLSessionConfiguration.ephemeral
        forwardConfig.protocolClasses = [CrashAnalyticsStubURLProtocol.self]
        let forwardSession = URLSession(configuration: forwardConfig)
        let token = CrashAnalyticsTransportGate.shared.activate(forwardSession: forwardSession)
        defer { CrashAnalyticsTransportGate.shared.revoke(token: token) }

        var request = URLRequest(url: URL(string: "https://example.invalid/api/12345/envelope/")!)
        request.setValue(token, forHTTPHeaderField: CrashAnalyticsTransportGate.tokenHeader)

        let client = StopOnReceiveURLProtocolClient()
        let proto = CrashAnalyticsTransportURLProtocol(request: request, cachedResponse: nil, client: client)
        proto.startLoading()

        let received = await waitUntil(timeout: 2.0) { client.didReceiveCount >= 1 }
        XCTAssertTrue(received)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(client.didLoadCount, 0, "stopLoading() inside didReceive must prevent didLoad delivery")
        XCTAssertEqual(client.didFinishCount, 0, "stopLoading() inside didReceive must prevent didFinishLoading delivery")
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

    private func withDefaultsAsync(_ body: (UserDefaults) async throws -> Void) async throws {
        let suite = "SevenTests.CrashAnalytics." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(defaults)
    }

    private static func restoreWritablePermissions(under root: URL) {
        let manager = FileManager.default
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        if let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
    }
}

@MainActor
private final class MockCrashAnalyticsBackend: CrashAnalyticsBackend {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var startSessionCount = 0
    private(set) var endSessionCount = 0
    private(set) var lastConfiguration: CrashAnalyticsConfiguration?
    private(set) var purgedGenerations: [String] = []

    func start(configuration: CrashAnalyticsConfiguration, consentGenerationID: String) {
        startCount += 1
        lastConfiguration = configuration
    }

    func stop(retiredGenerationID: String?) {
        stopCount += 1
    }

    func purgeRetiredGenerations(_ generationIDs: [String], activeGenerationID: String?) -> [String] {
        purgedGenerations.append(contentsOf: generationIDs)
        return []
    }

    func startDailySession() {
        startSessionCount += 1
    }

    func endDailySession() {
        endSessionCount += 1
    }
}

private final class StopOnReceiveURLProtocolClient: NSObject, URLProtocolClient {
    private let lock = NSLock()
    private var received = 0
    private var loaded = 0
    private var finished = 0
    private var failed = 0

    var didReceiveCount: Int { lock.withLock { received } }
    var didLoadCount: Int { lock.withLock { loaded } }
    var didFinishCount: Int { lock.withLock { finished } }
    var didFailCount: Int { lock.withLock { failed } }

    func urlProtocol(_ protocol: URLProtocol, wasRedirectedTo request: URLRequest, redirectResponse: URLResponse) {}
    func urlProtocol(_ protocol: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) {}
    func urlProtocol(_ protocol: URLProtocol, didReceive response: URLResponse, cacheStoragePolicy policy: URLCache.StoragePolicy) {
        lock.withLock { received += 1 }
        `protocol`.stopLoading()
    }
    func urlProtocol(_ protocol: URLProtocol, didLoad data: Data) {
        lock.withLock { loaded += 1 }
    }
    func urlProtocolDidFinishLoading(_ protocol: URLProtocol) {
        lock.withLock { finished += 1 }
    }
    func urlProtocol(_ protocol: URLProtocol, didFailWithError error: any Error) {
        lock.withLock { failed += 1 }
    }
    func urlProtocol(_ protocol: URLProtocol, didReceive challenge: URLAuthenticationChallenge) {}
    func urlProtocol(_ protocol: URLProtocol, didCancel challenge: URLAuthenticationChallenge) {}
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
