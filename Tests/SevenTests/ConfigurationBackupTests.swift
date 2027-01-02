import Darwin
import Foundation
import XCTest
@testable import Seven

@MainActor
final class ConfigurationBackupTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let suiteName: String
        let defaults: UserDefaults
        let rootDirectory: URL
        let translationCredentials: FileCredentialStore
        let ocrCredentials: FileCredentialStore
        let backupDirectory: URL

        init(
            defaultsSuitePrefix: String = "SevenTests.ConfigBackup."
        ) throws {
            suiteName = defaultsSuitePrefix + UUID().uuidString
            defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            rootDirectory = FileManager.default.temporaryDirectory
                .appending(path: "seven-config-backup-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            let translationDir = rootDirectory.appending(path: "AppData", directoryHint: .isDirectory)
            let ocrDir = translationDir.appending(path: "OCR", directoryHint: .isDirectory)
            translationCredentials = FileCredentialStore(directory: translationDir)
            ocrCredentials = FileCredentialStore(directory: ocrDir)
            backupDirectory = translationDir
        }

        func makeHistoryStore() -> HistoryStore {
            HistoryStore(fileURL: backupDirectory.appending(path: "history.json"), defaults: defaults)
        }

        func makeService(
            now: @escaping () -> Date = Date.init,
            folderExists: @escaping (String) -> Bool = { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            },
            model: TranslationModel? = nil,
            store: OCRAIServiceStore? = nil,
            translationStore: (any CredentialSnapshotStoring)? = nil,
            ocrStore: (any CredentialSnapshotStoring)? = nil,
            onAfterDefaultsWrite: (() throws -> Void)? = nil
        ) -> ConfigurationBackupService {
            ConfigurationBackupService(
                defaults: defaults,
                translationCredentials: translationStore ?? translationCredentials,
                ocrCredentials: ocrStore ?? ocrCredentials,
                translationModel: model,
                ocrStore: store,
                backupDirectory: backupDirectory,
                appVersion: "1.2.3",
                now: now,
                folderExists: folderExists,
                onAfterDefaultsWrite: onAfterDefaultsWrite
            )
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: rootDirectory)
        }
    }

    func testRegistryExcludesAllMachineLocalKeysAndHasNoDuplicates() {
        let keys = ConfigurationSettingRegistry.descriptors.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count, "Duplicate descriptor keys found in registry")
        let overlap = Set(keys).intersection(ConfigurationSettingRegistry.excludedMachineLocalKeys)
        XCTAssertTrue(overlap.isEmpty, "Machine-local keys must never enter allowlist: \(overlap)")
    }

    func testAllVersionedPreferenceKeysAreClassifiedInRegistry() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Seven", isDirectory: true)
        let files = try FileManager.default.subpathsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") && !$0.hasPrefix("Configuration") }
            .sorted()
            .map { sources.appendingPathComponent($0) }
        let literalPattern = try NSRegularExpression(pattern: #""([A-Za-z][A-Za-z0-9._]*\.v\d+)""#)
        let keyShapePattern = try NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9._]*\.v\d+$"#)

        var sourceVersionedKeys = Set<String>()
        for file in files {
            let layers = try SwiftSourceLayers(file)
            let stripped = String(utf16CodeUnits: zip(layers.source.utf16, layers.comments.utf16).map { sourceUnit, commentUnit in
                commentUnit == 0x20 || commentUnit == 0x0A ? sourceUnit : 0x20
            }, count: layers.source.utf16.count)
            let nsText = stripped as NSString
            for match in literalPattern.matches(in: stripped, range: NSRange(location: 0, length: nsText.length)) {
                sourceVersionedKeys.insert(nsText.substring(with: match.range(at: 1)))
            }
        }
        XCTAssertGreaterThan(sourceVersionedKeys.count, 100, "Versioned key scanner found too few keys")

        let descriptorKeys = Set(ConfigurationSettingRegistry.descriptors.map(\.key))
        let excludedKeys = ConfigurationSettingRegistry.excludedMachineLocalKeys
        let separatelyHandled: Set<String> = [
            SettingsStore.serviceInstancesKey,
            OCRAIServiceStore.storageKey
        ]
        let classified = descriptorKeys.union(excludedKeys).union(separatelyHandled)
        let unclassified = sourceVersionedKeys.subtracting(classified).sorted()
        XCTAssertTrue(
            unclassified.isEmpty,
            "Classify every versioned preference key in ConfigurationSettingRegistry (descriptors or excludedMachineLocalKeys): \(unclassified)"
        )

        let interpolatedSpeechKeys = Set(SpeechEngineID.allCases.flatMap { engine in
            ["speech.\(engine.rawValue).englishAccent.v1", "speech.\(engine.rawValue).rate.v1"]
        })
        let registryVersionedKeys = descriptorKeys.union(excludedKeys).filter { key in
            !interpolatedSpeechKeys.contains(key)
                && keyShapePattern.firstMatch(in: key, range: NSRange(location: 0, length: (key as NSString).length)) != nil
        }
        let stale = registryVersionedKeys.subtracting(sourceVersionedKeys).sorted()
        XCTAssertTrue(stale.isEmpty, "Registry references versioned keys not found in Sources/Seven: \(stale)")
    }

    func testExportExcludesMachineLocalKeysAndAPIKeysByDefault() throws {
        let source = try Fixture()
        defer { source.cleanup() }

        // Seed portable settings across domains.
        source.defaults.set(InterfaceLanguage.english.rawValue, forKey: InterfaceLanguage.preferenceKey)
        source.defaults.set(false, forKey: SettingsStore.menuBarIconVisibilityKey)
        source.defaults.set(AppearanceMode.dark.rawValue, forKey: AppearanceMode.storageKey)
        source.defaults.set(16.0, forKey: ContentFontSize.preferenceKey)
        source.defaults.set(true, forKey: "updates.automaticDownloads.v1")
        source.defaults.set("ja", forKey: "primaryLanguage")
        source.defaults.set(false, forKey: "selectionHotKey.v1")
        let customShortcut = KeyboardShortcut(keyCode: 12, carbonModifiers: 2048, keyLabel: "Q")
        source.defaults.set(try JSONEncoder().encode(customShortcut), forKey: "inputHotKey.v1")

        // Seed machine-local settings that must never be exported.
        source.defaults.set("/tmp/local-screenshots", forKey: ScreenshotSavePreferences.folderKey)
        source.defaults.set("/tmp/local-recordings", forKey: RecordingOutputPreferences.folderKey)
        source.defaults.set("builtin-mic-123", forKey: ScreenRecordingPreferences.microphoneDeviceIDKey)
        source.defaults.set("completed", forKey: OnboardingFlow.storageKey)
        source.defaults.set("2026-build", forKey: "ocr.preparedBuild.v1")
        source.defaults.set(["uuid-1", "uuid-2"], forKey: "screenshotShelf.order.v1")
        source.defaults.set("{{0, 0}, {100, 100}}", forKey: "screenshotPreviousArea.v1")
        source.defaults.set(true, forKey: "screenshotScrollDiagnostics.v1")

        // Seed services and credentials.
        let settingsStore = SettingsStore(defaults: source.defaults)
        var openAI = ServiceInstance(provider: .openAI, id: TranslationProviderID(rawValue: "instance-openai-1"), name: "Work OpenAI")
        openAI.model = "gpt-test-model"
        settingsStore.serviceInstances = [ServiceInstance(provider: .apple), openAI]
        settingsStore.setServiceCardMode(.alwaysFold, provider: openAI.id)
        try source.translationCredentials.save("test-translation-token-1", account: openAI.configuration.credentialAccount)

        var ocrService = OCRAIServiceDefinition(provider: .gemini)
        ocrService.name = "Work Vision"
        let ocrLibrary = ["services": [ocrService]]
        source.defaults.set(try JSONEncoder().encode(ocrLibrary), forKey: OCRAIServiceStore.storageKey)
        try source.ocrCredentials.save("test-ocr-token-1", account: ocrService.configuration.credentialAccount)

        let service = source.makeService()
        let envelope = try service.buildExportEnvelope(includeAPIKeys: false)

        XCTAssertEqual(envelope.format, ConfigurationBackupEnvelope.formatIdentifier)
        XCTAssertEqual(envelope.schemaVersion, ConfigurationBackupEnvelope.currentSchemaVersion)
        XCTAssertFalse(envelope.includesAPIKeys)
        XCTAssertNil(envelope.payload.credentials)

        // Portable keys present.
        XCTAssertEqual(envelope.payload.settings[InterfaceLanguage.preferenceKey], .string("en"))
        XCTAssertEqual(envelope.payload.settings[SettingsStore.menuBarIconVisibilityKey], .bool(false))
        XCTAssertEqual(envelope.payload.settings["updates.automaticDownloads.v1"], .bool(true))
        XCTAssertEqual(envelope.payload.settings["selectionHotKey.v1"], .shortcut(.cleared))
        XCTAssertEqual(envelope.payload.settings["inputHotKey.v1"], .shortcut(.custom(customShortcut)))
        XCTAssertEqual(envelope.payload.translationCardModes[openAI.id.rawValue], ServiceCardMode.alwaysFold.rawValue)
        XCTAssertEqual(envelope.payload.translationServices.count, 2)
        XCTAssertEqual(envelope.payload.ocrServices.count, 1)

        // Machine-local keys absent.
        for excluded in ConfigurationSettingRegistry.excludedMachineLocalKeys {
            XCTAssertNil(envelope.payload.settings[excluded], "Excluded key leaked: \(excluded)")
        }

        // Encoded plaintext JSON must not contain any credential text.
        let encoded = try service.encodeEnvelope(envelope)
        let jsonString = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(jsonString.contains("test-translation-token-1"))
        XCTAssertFalse(jsonString.contains("test-ocr-token-1"))
    }

    func testExportWithAPIKeysSetsRestrictedFilePermissionsAndMergesSafely() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer {
            source.cleanup()
            target.cleanup()
        }

        // Source has two AI services, only one has a key; plus one OCR service with a key.
        let sharedID = TranslationProviderID(rawValue: "instance-shared")
        let keyMissingID = TranslationProviderID(rawValue: "instance-nokey")
        var sharedSource = ServiceInstance(provider: .openAI, id: sharedID, name: "Shared Updated")
        sharedSource.model = "new-model"
        var noKeySource = ServiceInstance(provider: .claude, id: keyMissingID, name: "Claude Updated")
        noKeySource.model = "claude-new"

        SettingsStore(defaults: source.defaults).serviceInstances = [sharedSource, noKeySource]
        try source.translationCredentials.save("incoming-shared-token", account: sharedSource.configuration.credentialAccount)

        let ocrShared = OCRAIServiceDefinition(provider: .openAI)
        source.defaults.set(try JSONEncoder().encode(["services": [ocrShared]]), forKey: OCRAIServiceStore.storageKey)
        try source.ocrCredentials.save("incoming-ocr-token", account: ocrShared.configuration.credentialAccount)

        // Target already has a local-only service, an older copy of shared/noKey with existing keys, and a local OCR service.
        let localOnlyID = TranslationProviderID(rawValue: "instance-local-only")
        let localOnly = ServiceInstance(provider: .deepSeek, id: localOnlyID, name: "Local DeepSeek")
        let sharedTarget = ServiceInstance(provider: .openAI, id: sharedID, name: "Shared Old")
        let noKeyTarget = ServiceInstance(provider: .claude, id: keyMissingID, name: "Claude Old")
        SettingsStore(defaults: target.defaults).serviceInstances = [localOnly, sharedTarget, noKeyTarget]
        try target.translationCredentials.save("local-only-token", account: localOnly.configuration.credentialAccount)
        try target.translationCredentials.save("old-shared-token", account: sharedTarget.configuration.credentialAccount)
        try target.translationCredentials.save("preserve-claude-token", account: noKeyTarget.configuration.credentialAccount)

        let exportURL = source.rootDirectory.appending(path: "with-keys.json", directoryHint: .notDirectory)
        try source.makeService().exportToFile(at: exportURL, includeAPIKeys: true)

        var fileStat = stat()
        XCTAssertEqual(lstat(exportURL.fileSystemPath, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600, "Exports containing API keys must use 0600 permissions")

        let targetService = target.makeService()
        let prepared = try targetService.prepareImport(fromFile: exportURL)
        XCTAssertTrue(prepared.preview.includesAPIKeys)
        XCTAssertEqual(prepared.preview.translationServicesAdded, 0)
        XCTAssertEqual(prepared.preview.translationServicesUpdated, 2)
        XCTAssertEqual(prepared.preview.ocrServicesAdded, 1)
        XCTAssertEqual(prepared.preview.apiKeysToWrite, 2)
        XCTAssertEqual(prepared.preview.apiKeysPreservedLocally, 2)

        try targetService.applyImport(prepared)

        let mergedServices = try XCTUnwrap(SettingsStore(defaults: target.defaults).serviceInstances)
        XCTAssertEqual(mergedServices.map(\.id), [localOnlyID, sharedID, keyMissingID])
        XCTAssertEqual(mergedServices.first { $0.id == sharedID }?.model, "new-model")
        XCTAssertEqual(mergedServices.first { $0.id == keyMissingID }?.model, "claude-new")

        // Keys: incoming overwrites shared, missing incoming preserves local Claude & local-only DeepSeek.
        XCTAssertEqual(try target.translationCredentials.read(account: sharedTarget.configuration.credentialAccount), "incoming-shared-token")
        XCTAssertEqual(try target.translationCredentials.read(account: noKeyTarget.configuration.credentialAccount), "preserve-claude-token")
        XCTAssertEqual(try target.translationCredentials.read(account: localOnly.configuration.credentialAccount), "local-only-token")
        XCTAssertEqual(try target.ocrCredentials.read(account: ocrShared.configuration.credentialAccount), "incoming-ocr-token")
    }

    func testImportWithoutAPIKeysPreservesAllLocalCredentials() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer {
            source.cleanup()
            target.cleanup()
        }

        let serviceID = TranslationProviderID(rawValue: "instance-openai")
        let openAI = ServiceInstance(provider: .openAI, id: serviceID, name: "OpenAI")
        SettingsStore(defaults: source.defaults).serviceInstances = [openAI]
        SettingsStore(defaults: target.defaults).serviceInstances = [openAI]
        try target.translationCredentials.save("existing-secret-token", account: openAI.configuration.credentialAccount)

        let sourceService = source.makeService()
        let data = try sourceService.encodeEnvelope(try sourceService.buildExportEnvelope(includeAPIKeys: false))

        let targetService = target.makeService()
        let prepared = try targetService.prepareImport(from: data)
        XCTAssertFalse(prepared.preview.includesAPIKeys)
        XCTAssertEqual(prepared.preview.apiKeysToWrite, 0)
        XCTAssertEqual(prepared.preview.apiKeysPreservedLocally, 1)

        try targetService.applyImport(prepared)
        XCTAssertEqual(try target.translationCredentials.read(account: openAI.configuration.credentialAccount), "existing-secret-token")
    }

    func testImportSkipsUnsafeEndpointsInvalidSettingsAndDowngradesMissingFolders() throws {
        let target = try Fixture()
        defer { target.cleanup() }

        var unsafeRemoteHTTP = ServiceInstance(provider: .custom, id: TranslationProviderID(rawValue: "instance-unsafe"), name: "Unsafe")
        unsafeRemoteHTTP.baseAddress = "http://evil.example.com/v1"

        var safeLoopback = ServiceInstance(provider: .custom, id: TranslationProviderID(rawValue: "instance-local"), name: "Ollama")
        safeLoopback.baseAddress = "http://127.0.0.1:11434/v1"

        var unsafeOCR = OCRAIServiceDefinition(provider: .custom)
        unsafeOCR.baseAddress = "https://user:pass@api.example.com/v1"

        let doubleTapCmd = KeyboardShortcut.doubleTap(.command)
        let envelope = ConfigurationBackupEnvelope(
            appVersion: "1.2.3",
            exportedAt: Date(),
            includesAPIKeys: false,
            payload: ConfigurationBackupPayload(
                settings: [
                    "unknownFutureSetting.v9": .string("hello"),
                    "pinCloseHotKey.v1": .shortcut(.custom(doubleTapCmd)),
                    ScreenshotSavePreferences.locationKey: .string(ScreenshotSaveLocation.folder.rawValue),
                    RecordingOutputPreferences.locationKey: .string(ScreenshotSaveLocation.folder.rawValue),
                    AppearanceMode.storageKey: .string(AppearanceMode.light.rawValue)
                ],
                translationServices: [unsafeRemoteHTTP, safeLoopback],
                ocrServices: [unsafeOCR]
            )
        )

        // Target has screenshot folder configured on disk, but no recording folder.
        target.defaults.set("/existing/screenshots", forKey: ScreenshotSavePreferences.folderKey)
        let service = target.makeService(folderExists: { $0 == "/existing/screenshots" })
        let prepared = try service.prepareImport(from: try service.encodeEnvelope(envelope))

        XCTAssertEqual(prepared.preview.skippedInvalidSettings, 2)
        XCTAssertEqual(prepared.preview.skippedUnsafeServices, 2)
        XCTAssertEqual(prepared.preview.downgradedSaveLocations, 1)
        XCTAssertEqual(prepared.preview.translationServicesAdded, 1)
        XCTAssertEqual(prepared.preview.ocrServicesAdded, 0)

        try service.applyImport(prepared)
        XCTAssertEqual(target.defaults.string(forKey: ScreenshotSavePreferences.locationKey), ScreenshotSaveLocation.folder.rawValue)
        XCTAssertEqual(target.defaults.string(forKey: RecordingOutputPreferences.locationKey), ScreenshotSaveLocation.ask.rawValue)
        XCTAssertEqual(target.defaults.string(forKey: AppearanceMode.storageKey), AppearanceMode.light.rawValue)
        XCTAssertNil(target.defaults.object(forKey: "pinCloseHotKey.v1"))
    }

    func testDecodeRejectsUnsupportedFutureVersionAndInvalidFormat() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let service = fixture.makeService()

        let futureJSON = Data("""
        {
          "format": "seven-config",
          "schemaVersion": 99,
          "appVersion": "9.0.0",
          "exportedAt": "2026-12-31T00:00:00Z",
          "includesAPIKeys": false,
          "payload": {}
        }
        """.utf8)
        XCTAssertThrowsError(try service.prepareImport(from: futureJSON)) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .unsupportedVersion(99))
        }

        XCTAssertThrowsError(try service.prepareImport(from: Data("{\"hello\":\"world\"}".utf8))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .invalidFileFormat)
        }
    }

    func testCommitFailureRollsBackSettingsServicesAndCredentials() throws {
        let target = try Fixture()
        defer { target.cleanup() }

        let serviceID = TranslationProviderID(rawValue: "instance-rollback")
        let originalService = ServiceInstance(provider: .openAI, id: serviceID, name: "Original")
        SettingsStore(defaults: target.defaults).serviceInstances = [originalService]
        target.defaults.set("zh-Hans", forKey: "primaryLanguage")
        try target.translationCredentials.save("original-translation-token", account: originalService.configuration.credentialAccount)

        let ocrOriginal = OCRAIServiceDefinition(provider: .gemini)
        target.defaults.set(try JSONEncoder().encode(["services": [ocrOriginal]]), forKey: OCRAIServiceStore.storageKey)
        try target.ocrCredentials.save("original-ocr-token", account: ocrOriginal.configuration.credentialAccount)

        var updatedService = originalService
        updatedService.name = "Should Roll Back"
        let incoming = ConfigurationBackupEnvelope(
            appVersion: "1.2.3",
            exportedAt: Date(),
            includesAPIKeys: true,
            payload: ConfigurationBackupPayload(
                settings: [
                    "primaryLanguage": .string("en"),
                    "pinned": .bool(true)
                ],
                translationServices: [updatedService],
                ocrServices: [ocrOriginal],
                credentials: ConfigurationBackupCredentials(
                    translation: [serviceID.rawValue: "new-translation-token"],
                    ocr: [ocrOriginal.id.uuidString: "new-ocr-token"]
                )
            )
        )

        struct SimulatedCommitFailure: Error {}
        let failingService = target.makeService(onAfterDefaultsWrite: {
            XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")
            XCTAssertEqual(target.defaults.object(forKey: "pinned") as? Bool, true)
            XCTAssertEqual(SettingsStore(defaults: target.defaults).serviceInstances?.first?.name, "Should Roll Back")
            throw SimulatedCommitFailure()
        })
        let prepared = try failingService.prepareImport(from: try failingService.encodeEnvelope(incoming))

        XCTAssertThrowsError(try failingService.applyImport(prepared)) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .commitFailedAndRolledBack)
        }

        // Verify settings and credentials reverted to the pre-import baseline and temp snapshot was deleted.
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "zh-Hans")
        XCTAssertNil(target.defaults.object(forKey: "pinned"))
        XCTAssertEqual(SettingsStore(defaults: target.defaults).serviceInstances?.first?.name, "Original")
        XCTAssertEqual(try target.translationCredentials.read(account: originalService.configuration.credentialAccount), "original-translation-token")
        XCTAssertEqual(try target.ocrCredentials.read(account: ocrOriginal.configuration.credentialAccount), "original-ocr-token")
        XCTAssertFalse(FileManager.default.fileExists(atPath: failingService.pendingSnapshotURL.fileSystemPath))
    }

    func testSuccessfulImportRemovesTemporarySnapshotAndLeavesLegacyBackupUntouched() throws {
        let target = try Fixture()
        defer { target.cleanup() }

        try FileManager.default.createDirectory(at: target.backupDirectory, withIntermediateDirectories: true)
        let legacyBackupURL = target.backupDirectory.appending(path: "config-restore-backup.json", directoryHint: .notDirectory)
        let legacyBytes = Data("{\"legacy\":true}".utf8)
        try legacyBytes.write(to: legacyBackupURL)

        let serviceID = TranslationProviderID(rawValue: "instance-undo")
        let originalService = ServiceInstance(provider: .openAI, id: serviceID, name: "Before Import")
        SettingsStore(defaults: target.defaults).serviceInstances = [originalService]
        target.defaults.set("zh-Hans", forKey: "primaryLanguage")
        try target.translationCredentials.save("before-token", account: originalService.configuration.credentialAccount)

        var incomingService = originalService
        incomingService.name = "After Import"
        let incoming = ConfigurationBackupEnvelope(
            appVersion: "1.2.3",
            exportedAt: Date(),
            includesAPIKeys: true,
            payload: ConfigurationBackupPayload(
                settings: [
                    "primaryLanguage": .string("ja"),
                    "pinned": .bool(true)
                ],
                translationServices: [incomingService],
                credentials: ConfigurationBackupCredentials(translation: [serviceID.rawValue: "after-token"])
            )
        )

        var sawRestrictedPendingSnapshot = false
        let service = target.makeService(onAfterDefaultsWrite: {
            let pending = target.backupDirectory.appending(path: ".config-restore.pending", directoryHint: .notDirectory)
            var snapshotStat = stat()
            XCTAssertEqual(lstat(pending.fileSystemPath, &snapshotStat), 0)
            XCTAssertEqual(snapshotStat.st_mode & 0o777, 0o600)
            sawRestrictedPendingSnapshot = true
        })

        // Startup recovery must not touch a legacy backup file.
        XCTAssertFalse(try service.recoverInterruptedImport())
        XCTAssertEqual(try Data(contentsOf: legacyBackupURL), legacyBytes)

        let prepared = try service.prepareImport(from: try service.encodeEnvelope(incoming))
        try service.applyImport(prepared)

        XCTAssertTrue(sawRestrictedPendingSnapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
        XCTAssertEqual(try Data(contentsOf: legacyBackupURL), legacyBytes)

        // Verify imported state took effect.
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "ja")
        XCTAssertEqual(target.defaults.object(forKey: "pinned") as? Bool, true)
        XCTAssertEqual(SettingsStore(defaults: target.defaults).serviceInstances?.first?.name, "After Import")
        XCTAssertEqual(try target.translationCredentials.read(account: originalService.configuration.credentialAccount), "after-token")

        // A failing follow-up import also rolls back cleanly without touching the legacy backup file.
        let failing = target.makeService(onAfterDefaultsWrite: { throw ConfigurationBackupError.writeFailed })
        let nextPlan = try prepare(.init(settings: ["primaryLanguage": .string("ko")]), using: failing)
        XCTAssertThrowsError(try failing.applyImport(nextPlan)) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .commitFailedAndRolledBack)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: failing.pendingSnapshotURL.fileSystemPath))
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "ja")
        XCTAssertEqual(try Data(contentsOf: legacyBackupURL), legacyBytes)
    }

    private func prepare(_ payload: ConfigurationBackupPayload, using service: ConfigurationBackupService) throws -> PreparedConfigurationImport {
        let envelope = ConfigurationBackupEnvelope(appVersion: "1.2.3", includesAPIKeys: payload.credentials != nil, payload: payload)
        return try service.prepareImport(from: service.encodeEnvelope(envelope))
    }

    func testCredentialsCannotFollowChangedOriginsOrProviders() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let settings = SettingsStore(defaults: target.defaults)
        let local = ServiceInstance(provider: .openAI, id: .compatible)
        var incoming = local
        let ocr = OCRAIServiceDefinition(provider: .openAI)
        var incomingOCR = ocr
        settings.serviceInstances = [local]
        target.defaults.set(try JSONEncoder().encode(["services": [ocr]]), forKey: OCRAIServiceStore.storageKey)
        try target.translationCredentials.save("existing", account: local.configuration.credentialAccount)
        try target.ocrCredentials.save("existing-ocr", account: ocr.configuration.credentialAccount)
        let service = target.makeService()
        for address in ["https://other.example.com", "https://api.openai.com:9443/v1", "http://localhost:8080"] {
            incoming.baseAddress = address
            incomingOCR.baseAddress = address
            let plan = try prepare(.init(translationServices: [incoming], ocrServices: [incomingOCR]), using: service)
            XCTAssertEqual(plan.preview.skippedUnsafeServices, 2)
            XCTAssertEqual(plan.mergedTranslationServices, [local])
            XCTAssertEqual(plan.mergedOCRServices, [ocr])
        }
        let malformed = ConfigurationBackupCredentials(
            translation: [local.id.rawValue: " "], ocr: [ocr.id.uuidString: "invalid\nvalue"])
        let plan = try prepare(.init(translationServices: [incoming], ocrServices: [incomingOCR],
                                     credentials: malformed), using: service)
        try service.applyImport(plan)
        XCTAssertEqual(settings.serviceInstances, [local])
        let store = OCRAIServiceStore(defaults: target.defaults, credentials: target.ocrCredentials)
        XCTAssertEqual(store.services, [ocr])
        XCTAssertEqual(try target.translationCredentials.read(account: local.configuration.credentialAccount), "existing")
        XCTAssertEqual(try store.credential(for: ocr), "existing-ocr")
        var different = ServiceInstance(provider: .custom, id: local.id)
        different.baseAddress = local.baseAddress
        XCTAssertEqual(try prepare(.init(translationServices: [different]), using: service).preview.skippedUnsafeServices, 1)
        var same = local
        same.model = "updated"
        XCTAssertEqual(try prepare(.init(translationServices: [same]), using: service).mergedTranslationServices, [same])
    }

    func testImportRejectsReservedIDsAndCredentialsWithoutLocalService() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let builtIn = ServiceInstance(provider: .apple)
        SettingsStore(defaults: target.defaults).serviceInstances = [builtIn]
        let impersonator = ServiceInstance(provider: .openAI, id: .appleTranslation)
        let orphan = ServiceInstance(provider: .openAI)
        try target.translationCredentials.save("orphan", account: orphan.configuration.credentialAccount)
        let plan = try prepare(.init(translationServices: [impersonator, orphan]), using: target.makeService())
        XCTAssertEqual(plan.preview.skippedUnsafeServices, 2)
        XCTAssertEqual(plan.mergedTranslationServices, [builtIn])
    }

    func testUnknownProvidersAreSkippedIndividually() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let service = target.makeService()
        let valid = ServiceInstance(provider: .custom)
        let vision = OCRAIServiceDefinition(provider: .custom)
        let payload = ConfigurationBackupPayload(translationServices: [.init(provider: .openAI), valid],
                                                ocrServices: [.init(provider: .openAI), vision])
        let data = try service.encodeEnvelope(.init(appVersion: "1", includesAPIKeys: false, payload: payload))
        let newer = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"openAI\"", with: "\"futureProvider\"")
        let plan = try service.prepareImport(from: Data(newer.utf8))
        XCTAssertEqual(plan.preview.skippedUnsafeServices, 2)
        XCTAssertTrue(plan.mergedTranslationServices.contains(valid))
        XCTAssertEqual(plan.mergedOCRServices, [vision])
    }

    func testExportExcludesSecretsEmbeddedInEndpoints() throws {
        let source = try Fixture()
        defer { source.cleanup() }
        var service = ServiceInstance(provider: .custom)
        service.baseAddress = "https://account:privatePassword@example.com/v1?key=privateQuery#privateFragment"
        var vision = OCRAIServiceDefinition(provider: .custom)
        vision.baseAddress = "https://example.com/v1?token=privateOCR"
        SettingsStore(defaults: source.defaults).serviceInstances = [service]
        source.defaults.set(try JSONEncoder().encode(["services": [vision]]), forKey: OCRAIServiceStore.storageKey)
        let exporter = source.makeService()
        let data = try exporter.encodeEnvelope(exporter.buildExportEnvelope(includeAPIKeys: false))
        let text = String(decoding: data, as: UTF8.self)
        for sensitive in ["privatePassword", "privateQuery", "privateFragment", "privateOCR"] {
            XCTAssertFalse(text.contains(sensitive))
        }
    }

    func testAbsentAndExplicitSettingsRoundTripAndLegacyOmissionsStayUntouched() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer { source.cleanup(); target.cleanup() }
        let switches: [OCRPreferences] = [.recognizeQR, .autoCopyResult, .selectOriginalText]
        for preference in switches { source.defaults.set(false, forKey: preference.rawValue) }
        target.defaults.set(true, forKey: "pinned")
        target.defaults.set(false, forKey: "inputHotKey.v1")
        target.defaults.set("keep", forKey: ScreenshotSavePreferences.folderKey)
        let service = target.makeService()
        try service.applyImport(prepare(.init(), using: service))
        XCTAssertTrue(target.defaults.bool(forKey: "pinned"))
        let data = try service.encodeEnvelope(source.makeService().buildExportEnvelope(includeAPIKeys: false))
        try service.applyImport(service.prepareImport(from: data))
        XCTAssertNil(target.defaults.object(forKey: "pinned"))
        XCTAssertNil(target.defaults.object(forKey: "inputHotKey.v1"))
        XCTAssertEqual(target.defaults.string(forKey: ScreenshotSavePreferences.folderKey), "keep")
        for preference in switches { XCTAssertFalse(preference.isEnabled(in: target.defaults), preference.rawValue) }
    }

    func testSpotlightHalfOpacitySurvivesMigration() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer { source.cleanup(); target.cleanup() }
        var options = ScreenshotToolOptions(tool: .highlight)
        options.opacity = 0.5
        ScreenshotToolPreferences(defaults: source.defaults).save(options, for: .highlight)
        let service = target.makeService()
        let data = try service.encodeEnvelope(source.makeService().buildExportEnvelope(includeAPIKeys: false))
        try service.applyImport(service.prepareImport(from: data))
        XCTAssertEqual(ScreenshotToolPreferences(defaults: target.defaults).options(for: .highlight).opacity, 0.5)
    }

    func testDelayedRestartDoesNotLoseNewServicesOnNextEdit() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let settings = SettingsStore(defaults: target.defaults)
        let local = ServiceInstance(provider: .apple)
        settings.serviceInstances = [local]
        let ocr = OCRAIServiceDefinition(provider: .gemini)
        target.defaults.set(try JSONEncoder().encode(["services": [ocr]]), forKey: OCRAIServiceStore.storageKey)
        let model = TranslationModel(credentials: target.translationCredentials, settings: settings)
        let store = OCRAIServiceStore(defaults: target.defaults, credentials: target.ocrCredentials)
        let service = target.makeService(model: model, store: store)
        let added = ServiceInstance(provider: .openAI)
        let addedOCR = OCRAIServiceDefinition(provider: .openAI)
        try service.applyImport(prepare(.init(translationServices: [added], ocrServices: [addedOCR]), using: service))
        model.setServiceEnabled(local.id, enabled: false)
        try store.setEnabled(ocr, false)
        XCTAssertEqual(settings.serviceInstances?.map(\.id), [local.id, added.id])
        XCTAssertEqual(OCRAIServiceStore(defaults: target.defaults, credentials: target.ocrCredentials).services.map(\.id),
                       [ocr.id, addedOCR.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
    }

    func testRollbackPreservesUnknownPreferences() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let failing = target.makeService(onAfterDefaultsWrite: { throw ConfigurationBackupError.writeFailed })
        target.defaults.set("later-version", forKey: AppearanceMode.storageKey)
        target.defaults.set(Data([0x01]), forKey: "inputHotKey.v1")
        let payload = ConfigurationBackupPayload(settings: [
            AppearanceMode.storageKey: .string(AppearanceMode.light.rawValue), "inputHotKey.v1": .shortcut(.cleared)
        ])
        XCTAssertThrowsError(try failing.applyImport(prepare(payload, using: failing))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .commitFailedAndRolledBack)
        }
        XCTAssertEqual(target.defaults.string(forKey: AppearanceMode.storageKey), "later-version")
        XCTAssertEqual(target.defaults.data(forKey: "inputHotKey.v1"), Data([0x01]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: failing.pendingSnapshotURL.fileSystemPath))
    }

    func testConcurrentImportLockPreventsStartupRecoveryAndParallelImport() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        target.defaults.set("ja", forKey: "primaryLanguage")
        let parallelPlan = try prepare(.init(settings: ["primaryLanguage": .string("ko")]), using: target.makeService())
        var checkedConcurrency = false
        let service = target.makeService(onAfterDefaultsWrite: {
            let other = target.makeService()
            XCTAssertFalse(try other.recoverInterruptedImport())
            XCTAssertTrue(FileManager.default.fileExists(atPath: other.pendingSnapshotURL.fileSystemPath))
            XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")
            XCTAssertThrowsError(try other.applyImport(parallelPlan)) { error in
                XCTAssertEqual(error as? ConfigurationBackupError, .localStateChangedOrBusy)
            }
            checkedConcurrency = true
        })
        try service.applyImport(prepare(.init(settings: ["primaryLanguage": .string("en")]), using: service))
        XCTAssertTrue(checkedConcurrency)
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
    }

    func testRelaunchRequiresSuccessfulHelperAndCoversSlowSaves() {
        let bundle = URL(filePath: "/tmp/Seven Test.app")
        var terminated = false
        XCTAssertFalse(ConfigurationBackupRelauncher.relaunchCurrentApp(
            bundleURL: bundle, start: { _ in throw ConfigurationBackupError.writeFailed }, terminate: { terminated = true }
        ))
        XCTAssertFalse(terminated)
        var launched = false
        XCTAssertTrue(ConfigurationBackupRelauncher.relaunchCurrentApp(
            bundleURL: bundle, start: { process in
                let args = try XCTUnwrap(process.arguments)
                let attempts = try XCTUnwrap(args.last.flatMap(Int64.init))
                let deadline = ScreenshotTerminationCoordinator.gracePeriod + ScreenshotTerminationCoordinator.savingGracePeriod
                XCTAssertGreaterThan(Duration.milliseconds(attempts * 100), deadline)
                XCTAssertTrue(args.contains(bundle.fileSystemPath))
                launched = true
            }, terminate: {
                XCTAssertTrue(launched)
                terminated = true
            }
        ))
        XCTAssertTrue(terminated)
    }

    func testCredentialsAddedDuringPreviewCannotMoveToAnotherHost() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let local = ServiceInstance(provider: .openAI)
        SettingsStore(defaults: target.defaults).serviceInstances = [local]
        var incoming = local
        incoming.baseAddress = "https://new.example.com"
        let service = target.makeService()
        let plan = try prepare(.init(translationServices: [incoming]), using: service)
        XCTAssertEqual(plan.preview.skippedUnsafeServices, 0)
        try target.translationCredentials.save("now-configured", account: local.configuration.credentialAccount)
        XCTAssertThrowsError(try service.applyImport(plan)) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .localStateChangedOrBusy)
        }
        XCTAssertEqual(SettingsStore(defaults: target.defaults).serviceInstances, [local])
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
    }

    func testChangingOriginWithAnExplicitNewCredentialAndRollingBackOnFailure() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let local = ServiceInstance(provider: .openAI)
        var incoming = local
        incoming.baseAddress = "https://new.example.com"
        let store = SettingsStore(defaults: target.defaults)
        store.serviceInstances = [local]
        let previous = "local-value"
        try target.translationCredentials.save(previous, account: local.configuration.credentialAccount)
        let payload = ConfigurationBackupPayload(translationServices: [incoming],
            translationCardModes: [incoming.id.rawValue: ServiceCardMode.alwaysFold.rawValue],
            credentials: .init(translation: [incoming.id.rawValue: "replacement"]))

        let failing = target.makeService(onAfterDefaultsWrite: { throw ConfigurationBackupError.writeFailed })
        XCTAssertThrowsError(try failing.applyImport(prepare(payload, using: failing))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .commitFailedAndRolledBack)
        }
        XCTAssertEqual(store.serviceInstances, [local])
        XCTAssertEqual(try target.translationCredentials.read(account: local.configuration.credentialAccount), previous)
        XCTAssertFalse(store.hasSavedServiceCardMode(incoming.id))

        let service = target.makeService()
        try service.applyImport(prepare(payload, using: service))
        XCTAssertEqual(store.serviceInstances, [incoming])
        XCTAssertEqual(try target.translationCredentials.read(account: incoming.configuration.credentialAccount), "replacement")
        XCTAssertTrue(store.hasSavedServiceCardMode(incoming.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
    }

    func testIncompleteRollbackLeavesPendingSnapshotForAutomaticRecovery() throws {
        struct RejectOldCredential: CredentialSnapshotStoring {
            let wrapped: FileCredentialStore
            func read(account: String) throws -> String { try wrapped.read(account: account) }
            func save(_ value: String, account: String) throws { try wrapped.save(value, account: account) }
            func readAllEntries() throws -> [String: String] { try wrapped.readAllEntries() }
            func replaceAllEntries(_ entries: [String: String]) throws {
                guard !entries.values.contains("old-ocr") else { throw ConfigurationBackupError.writeFailed }
                try wrapped.replaceAllEntries(entries)
            }
        }

        let target = try Fixture()
        defer { target.cleanup() }
        let translation = ServiceInstance(provider: .openAI)
        let ocr = OCRAIServiceDefinition(provider: .openAI)
        let settings = SettingsStore(defaults: target.defaults)
        settings.serviceInstances = [translation]
        target.defaults.set(try JSONEncoder().encode(["services": [ocr]]), forKey: OCRAIServiceStore.storageKey)
        target.defaults.set("zh-Hans", forKey: "primaryLanguage")
        let account = translation.configuration.credentialAccount
        let ocrAccount = ocr.configuration.credentialAccount
        try target.translationCredentials.save("old-translation", account: account)
        try target.ocrCredentials.save("old-ocr", account: ocrAccount)

        var updated = translation
        updated.name = "Interrupted"
        let payload = ConfigurationBackupPayload(
            settings: ["primaryLanguage": .string("en")],
            translationServices: [updated],
            ocrServices: [ocr],
            credentials: .init(translation: [translation.id.rawValue: "new-translation"], ocr: [ocr.id.uuidString: "new-ocr"])
        )
        let failing = target.makeService(
            ocrStore: RejectOldCredential(wrapped: target.ocrCredentials),
            onAfterDefaultsWrite: { throw ConfigurationBackupError.writeFailed }
        )
        XCTAssertThrowsError(try failing.applyImport(prepare(payload, using: failing))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .commitFailedAndRollbackIncomplete)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: failing.pendingSnapshotURL.fileSystemPath))

        let model = TranslationModel(credentials: target.translationCredentials, settings: settings)
        let ocrStore = OCRAIServiceStore(defaults: target.defaults, credentials: target.ocrCredentials)
        let recovered = target.makeService(model: model, store: ocrStore)
        XCTAssertTrue(try recovered.recoverInterruptedImport())
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovered.pendingSnapshotURL.fileSystemPath))
        XCTAssertFalse(try recovered.recoverInterruptedImport())
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "zh-Hans")
        XCTAssertEqual(model.serviceInstances, [translation])
        XCTAssertEqual(ocrStore.services, [ocr])
        XCTAssertEqual(try target.translationCredentials.read(account: account), "old-translation")
        XCTAssertEqual(try target.ocrCredentials.read(account: ocrAccount), "old-ocr")
    }

    func testImportProtectsLocalHistoryAndShelfFromDefaultAndExplicitLimits() throws {
        for useDefaults in [true, false] {
            let source = try Fixture()
            let target = try Fixture()
            defer { source.cleanup(); target.cleanup() }
            let countKey = "screenshotShelf.keptCount.v2"
            let daysKey = "screenshotShelf.retentionDays.v1"
            target.defaults.set(500, forKey: countKey)
            target.defaults.set(0, forKey: HistoryStore.retentionKey)
            if !useDefaults {
                source.defaults.set(50, forKey: countKey)
                source.defaults.set(7, forKey: daysKey)
                source.defaults.set(100, forKey: HistoryStore.retentionKey)
            }

            let historyURL = target.rootDirectory.appending(path: "history.json")
            let records = (0...500).map {
                TranslationRecord(id: UUID(), sourceText: "row \($0)", sourceLanguage: "en", targetLanguage: "ja",
                                  createdAt: Date(), results: [])
            }
            try JSONEncoder().encode(records).write(to: historyURL)
            let directory = target.rootDirectory.appending(path: "Shelf")
            let shelf = ScreenshotShelfStore(directory: directory,
                limits: ScreenshotShelfPreferences.storedLimits(target.defaults), freeBytes: { _ in .max })
            for i in 0...100 { XCTAssertTrue(shelf.add(ScreenshotShelfClip(text: "item \(i)"))) }

            let service = target.makeService()
            let data = try service.encodeEnvelope(source.makeService().buildExportEnvelope(includeAPIKeys: false))
            let plan = try service.prepareImport(from: data)
            XCTAssertEqual(plan.preview.totalSkippedItems, useDefaults ? 2 : 3)
            try service.applyImport(plan)
            let history = HistoryStore(fileURL: historyURL, defaults: target.defaults)
            XCTAssertEqual(history.retention, .unlimited)
            XCTAssertEqual(history.records.count, records.count)
            let limits = ScreenshotShelfPreferences.storedLimits(target.defaults)
            XCTAssertEqual(limits.count, 500)
            XCTAssertEqual(target.defaults.integer(forKey: daysKey), 0)
            XCTAssertEqual(ScreenshotShelfStore(directory: directory, limits: limits).keptCount, 101)
        }
    }

    func testImportAllowsLongerRetentionAndProtectsFiniteLifetimes() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let service = target.makeService()
        let daysKey = "screenshotShelf.retentionDays.v1"
        target.defaults.set(30, forKey: daysKey)
        let shorter = try prepare(.init(settings: [daysKey: .int(7)]), using: service)
        XCTAssertEqual(shorter.preview.totalSkippedItems, 1)
        try service.applyImport(shorter)
        XCTAssertEqual(target.defaults.integer(forKey: daysKey), 30)
        let larger = try prepare(.init(settings: [daysKey: .int(0), "screenshotShelf.keptCount.v2": .int(500),
                                                    HistoryStore.retentionKey: .int(0)]), using: service)
        XCTAssertEqual(larger.preview.totalSkippedItems, 0)
        try service.applyImport(larger)
        XCTAssertEqual(target.defaults.integer(forKey: daysKey), 0)
        XCTAssertEqual(ScreenshotShelfPreferences.storedLimits(target.defaults).count, 500)
        XCTAssertEqual(target.defaults.object(forKey: HistoryStore.retentionKey) as? Int, 0)
    }

    func testLegacySettingsUseEffectiveValuesInBothDirections() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer { source.cleanup(); target.cleanup() }
        let service = target.makeService()
        source.defaults.set(17, forKey: "ocr.fontSize.v1")
        source.defaults.set(true, forKey: "updates.automatic.v1")
        let fromLegacy = try source.makeService().buildExportEnvelope(includeAPIKeys: false)
        XCTAssertEqual(fromLegacy.payload.settings[ContentFontSize.preferenceKey], .double(17))
        XCTAssertEqual(fromLegacy.payload.settings["updates.automaticDownloads.v1"], .bool(true))
        try service.applyImport(service.prepareImport(from: service.encodeEnvelope(fromLegacy)))
        XCTAssertEqual(ContentFontSize(defaults: target.defaults).points, 17)
        XCTAssertTrue(AppUpdater.makeForCurrentApp(defaults: target.defaults).automaticDownloadsEnabled)

        target.defaults.set(18, forKey: "ocr.fontSize.v1")
        target.defaults.set(true, forKey: "updates.automatic.v1")
        source.defaults.removePersistentDomain(forName: source.suiteName)
        let fresh = try source.makeService().buildExportEnvelope(includeAPIKeys: false)
        let expected = ContentFontSize(defaults: source.defaults).points
        XCTAssertEqual(fresh.payload.settings[ContentFontSize.preferenceKey], .double(expected))
        XCTAssertEqual(fresh.payload.settings["updates.automaticDownloads.v1"], .bool(false))
        var previous = ConfigurationBackupPayload()
        previous.defaultSettings = [ContentFontSize.preferenceKey, "updates.automaticDownloads.v1"]
        for payload in [fresh.payload, previous] {
            try service.applyImport(prepare(payload, using: service))
            XCTAssertEqual(ContentFontSize(defaults: target.defaults).points, expected)
            XCTAssertFalse(AppUpdater.makeForCurrentApp(defaults: target.defaults).automaticDownloadsEnabled)
        }
    }

    func testExportIncludesEffectiveCardModesWithoutSavedMode() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer { source.cleanup(); target.cleanup() }
        let settings = SettingsStore(defaults: target.defaults)
        let other = SettingsStore(defaults: source.defaults)
        other.setServiceExpanded(false, provider: .google)
        settings.setServiceCardMode(.alwaysFold, provider: .youdao)
        let service = target.makeService()
        let data = try service.encodeEnvelope(source.makeService().buildExportEnvelope(includeAPIKeys: false))
        try service.applyImport(service.prepareImport(from: data))
        XCTAssertEqual(settings.serviceCardMode(.youdao), .normal)
        XCTAssertEqual(settings.serviceCardMode(.google), .rememberFold)
    }

    func testInterruptedImportRecoversOnMissingDirAndBeforeNextImport() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let service = target.makeService()

        // Missing backup directory must not be created during startup recovery.
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.backupDirectory.fileSystemPath))
        XCTAssertFalse(try service.recoverInterruptedImport())
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.backupDirectory.fileSystemPath))

        target.defaults.set("ja", forKey: "primaryLanguage")
        target.defaults.set(true, forKey: "pinned")
        var capturedPending: Data?
        let capturing = target.makeService(onAfterDefaultsWrite: {
            capturedPending = try Data(contentsOf: target.backupDirectory.appending(path: ".config-restore.pending"))
        })
        try capturing.applyImport(prepare(.init(settings: ["primaryLanguage": .string("en"), "pinned": .bool(false)]), using: capturing))
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")
        XCTAssertEqual(target.defaults.object(forKey: "pinned") as? Bool, false)

        // Simulate a crash leaving the pending snapshot on disk before a new import runs.
        try XCTUnwrap(capturedPending).write(to: service.pendingSnapshotURL)
        let followUp = try prepare(.init(settings: ["primaryLanguage": .string("ko")]), using: service)
        try service.applyImport(followUp)
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "ko")
        // Recovery before apply restored pinned=true before applying ko-only payload.
        XCTAssertEqual(target.defaults.object(forKey: "pinned") as? Bool, true)
    }

    func testUnsafePendingLinkAndCorruptedSnapshotBlockRecoveryAndImport() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let service = target.makeService()
        try FileManager.default.createDirectory(at: target.backupDirectory, withIntermediateDirectories: true)
        target.defaults.set("en", forKey: "primaryLanguage")
        let pending = service.pendingSnapshotURL
        let other = target.rootDirectory.appending(path: "other.json")
        let otherData = Data("{\"untouched\":true}".utf8)
        try otherData.write(to: other)
        try FileManager.default.createSymbolicLink(at: pending, withDestinationURL: other)

        XCTAssertThrowsError(try service.recoverInterruptedImport()) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .pendingSnapshotCorrupted(pending.fileSystemPath))
        }
        XCTAssertThrowsError(try service.applyImport(prepare(.init(settings: ["primaryLanguage": .string("ja")]), using: service))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .pendingSnapshotCorrupted(pending.fileSystemPath))
        }
        XCTAssertEqual(try Data(contentsOf: other), otherData)
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")
        var linkStat = stat()
        XCTAssertEqual(lstat(pending.fileSystemPath, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)

        // Corrupted regular pending snapshot reports its path without deleting itself.
        try FileManager.default.removeItem(at: pending)
        let broken = Data("not-valid-json".utf8)
        try broken.write(to: pending)
        XCTAssertThrowsError(try service.recoverInterruptedImport()) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .pendingSnapshotCorrupted(pending.fileSystemPath))
        }
        XCTAssertThrowsError(try service.applyImport(prepare(.init(settings: ["primaryLanguage": .string("ja")]), using: service))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .pendingSnapshotCorrupted(pending.fileSystemPath))
        }
        XCTAssertEqual(try Data(contentsOf: pending), broken)
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")

        // A pending snapshot from a newer Seven version asks to update instead of suggesting deletion.
        let futureSnapshot = Data("{\"version\":99}".utf8)
        try futureSnapshot.write(to: pending)
        XCTAssertThrowsError(try service.recoverInterruptedImport()) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .pendingSnapshotUnsupportedVersion(99))
        }
        XCTAssertThrowsError(try service.applyImport(prepare(.init(settings: ["primaryLanguage": .string("ja")]), using: service))) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .pendingSnapshotUnsupportedVersion(99))
        }
        XCTAssertEqual(try Data(contentsOf: pending), futureSnapshot)
        XCTAssertEqual(target.defaults.string(forKey: "primaryLanguage"), "en")
    }

    func testSkippedTranslationServiceCountsOnceWithExportedCardMode() throws {
        let source = try Fixture()
        let target = try Fixture()
        defer { source.cleanup(); target.cleanup() }
        let local = ServiceInstance(provider: .openAI, id: .compatible)
        var incoming = local
        incoming.baseAddress = "https://other.example.com/v1"
        SettingsStore(defaults: source.defaults).serviceInstances = [incoming]
        let settings = SettingsStore(defaults: target.defaults)
        settings.serviceInstances = [local]
        settings.setServiceCardMode(.alwaysFold, provider: local.id)
        try target.translationCredentials.save("existing", account: local.configuration.credentialAccount)

        let url = source.rootDirectory.appending(path: "config.json")
        try source.makeService().exportToFile(at: url, includeAPIKeys: false)
        let service = target.makeService()
        let plan = try service.prepareImport(fromFile: url)
        XCTAssertEqual(plan.envelope.payload.translationCardModes[local.id.rawValue], ServiceCardMode.normal.rawValue)
        XCTAssertEqual(plan.preview.skippedUnsafeServices, 1)
        XCTAssertEqual(plan.preview.totalSkippedItems, 1)
        XCTAssertTrue(plan.resolvedServiceCardModes.isEmpty)
        try service.applyImport(plan)
        XCTAssertEqual(settings.serviceCardMode(local.id), .alwaysFold)
        XCTAssertEqual(settings.serviceInstances, [local])
    }

    func testInvalidCardModeOfAcceptedServiceStillCountsOnce() throws {
        let target = try Fixture()
        defer { target.cleanup() }
        let item = ServiceInstance(provider: .openAI)
        let service = target.makeService()
        let payload = ConfigurationBackupPayload(translationServices: [item],
            translationCardModes: [item.id.rawValue: "unknown-mode"])
        let plan = try prepare(payload, using: service)
        XCTAssertEqual(plan.preview.translationServicesAdded, 1)
        XCTAssertEqual(plan.preview.skippedUnsafeServices, 0)
        XCTAssertEqual(plan.preview.skippedInvalidSettings, 1)
        XCTAssertEqual(plan.preview.totalSkippedItems, 1)
        XCTAssertTrue(plan.resolvedServiceCardModes.isEmpty)
    }

    func testConfigurationFilesAndPendingSnapshotsExcludePersonalRecords() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let history = fixture.makeHistoryStore()
        let reference = try XCTUnwrap(history.beginRecord(
            sourceText: "private-source-marker", sourceLanguage: "en", targetLanguage: "ja",
            result: .init(providerID: .google, providerName: "Google", translatedText: "private-translation-marker")
        ))
        history.toggleFavorite(reference)
        XCTAssertEqual(history.records(in: .favorites).map(\.reference), [reference])
        for includeKeys in [false, true] {
            var pendingBytes: Data?
            let service = fixture.makeService(onAfterDefaultsWrite: {
                pendingBytes = try Data(contentsOf: fixture.backupDirectory.appending(path: ".config-restore.pending"))
            })
            let file = fixture.rootDirectory.appending(path: "configuration.json")
            try service.exportToFile(at: file, includeAPIKeys: includeKeys)
            let data = try Data(contentsOf: file)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let payload = try XCTUnwrap(json["payload"] as? [String: Any])
            XCTAssertNil(payload["favorites"])
            XCTAssertNil(payload["history"])
            try service.applyImport(service.prepareImport(from: data))
            let backup = try XCTUnwrap(pendingBytes)
            let snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
            XCTAssertNil(snapshot["favorites"])
            XCTAssertNil(snapshot["history"])
            for bytes in [data, backup] {
                let text = String(decoding: bytes, as: UTF8.self)
                XCTAssertFalse(text.contains("private-source-marker"))
                XCTAssertFalse(text.contains("private-translation-marker"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: service.pendingSnapshotURL.fileSystemPath))
        }
    }

    func testLegacyFavoritesAreIgnoredOnImportAndInterruptedRecovery() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var capturedPending: Data?
        let service = fixture.makeService(onAfterDefaultsWrite: {
            capturedPending = try Data(contentsOf: fixture.backupDirectory.appending(path: ".config-restore.pending"))
        })
        let history = fixture.makeHistoryStore()
        let original = TranslationRecord(id: UUID(), sourceText: "legacy", sourceLanguage: "en",
            targetLanguage: "ja", createdAt: Date(timeIntervalSinceReferenceDate: 712_000_000), results: [])
        let oldRecords = try JSONSerialization.jsonObject(with: JSONEncoder().encode([original]))
        let envelope = ConfigurationBackupEnvelope(appVersion: "1", includesAPIKeys: false,
            payload: .init(settings: ["pinned": .bool(true)]))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: service.encodeEnvelope(envelope)) as? [String: Any])
        var payload = try XCTUnwrap(json["payload"] as? [String: Any])
        payload["favorites"] = oldRecords
        json["payload"] = payload
        let plan = try service.prepareImport(from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(plan.preview.totalSkippedItems, 0)
        try service.applyImport(plan)
        XCTAssertTrue(fixture.defaults.bool(forKey: "pinned"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.backupDirectory.appending(path: "favorites.json").fileSystemPath))
        XCTAssertTrue(history.records(in: .favorites).isEmpty)

        let reference = try XCTUnwrap(history.beginRecord(
            sourceText: "added locally", sourceLanguage: "en", targetLanguage: "ja",
            result: .init(providerID: .google, providerName: "Google", translatedText: "local")
        ))
        history.toggleFavorite(reference)
        let local = fixture.backupDirectory.appending(path: "favorites.json")
        let before = try Data(contentsOf: local)
        var snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(capturedPending)) as? [String: Any])
        snapshot["favorites"] = oldRecords
        try JSONSerialization.data(withJSONObject: snapshot).write(to: service.pendingSnapshotURL)
        XCTAssertTrue(try service.recoverInterruptedImport())
        XCTAssertNil(fixture.defaults.object(forKey: "pinned"))
        XCTAssertEqual(try Data(contentsOf: local), before)
        XCTAssertEqual(history.records(in: .favorites).map(\.reference), [reference])

        payload["favorites"] = ["unrecognized": true]
        json["payload"] = payload
        let data = try JSONSerialization.data(withJSONObject: json)
        try service.applyImport(service.prepareImport(from: data))
        XCTAssertEqual(try Data(contentsOf: local), before)
        XCTAssertEqual(fixture.makeHistoryStore().records(in: .favorites).map(\.reference), [reference])
    }

    func testConfigurationRollbackLeavesLocalArchivesAlone() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.backupDirectory, withIntermediateDirectories: true)
        let files = ["history.json", "favorites.json"].map { fixture.backupDirectory.appending(path: $0) }
        // A configuration operation must not even trigger archive recovery for unreadable content.
        let sentinel = Data("unreadable-archive".utf8)
        for file in files { try sentinel.write(to: file) }
        let service = fixture.makeService(onAfterDefaultsWrite: { throw ConfigurationBackupError.writeFailed })
        let exported = try service.encodeEnvelope(service.buildExportEnvelope(includeAPIKeys: false))
        let plan = try service.prepareImport(from: exported)
        XCTAssertThrowsError(try service.applyImport(plan)) { error in
            XCTAssertEqual(error as? ConfigurationBackupError, .commitFailedAndRolledBack)
        }
        for file in files { XCTAssertEqual(try Data(contentsOf: file), sentinel) }
    }

    func testExportUnmigratedLegacyServicesMatchesMigrationWithoutWritingV2() throws {
        let source = try Fixture()
        defer { source.cleanup() }
        let store = SettingsStore(defaults: source.defaults)
        store.ecdictEnabled = true
        store.youdaoEnabled = true
        store.googleEnabled = false
        store.configured = true
        store.customServiceEnabled = true
        store.configuration = ServiceConfiguration(
            name: "Legacy Custom",
            endpoint: "https://api.deepseek.com/chat/completions",
            model: "deepseek-chat",
            timeoutSeconds: 45,
            apiStyle: .openAICompatible
        )
        XCTAssertFalse(store.hasServiceInstancesData)

        let exported = try source.makeService().buildExportEnvelope(includeAPIKeys: false)
        // Read-only export must not write serviceInstances.v2 as a side effect.
        XCTAssertFalse(store.hasServiceInstancesData)

        let migrated = store.migrateServiceInstances()
        XCTAssertTrue(store.hasServiceInstancesData)
        XCTAssertEqual(exported.payload.translationServices, migrated)
        XCTAssertEqual(exported.payload.translationServices.first?.provider, .dictionary)
        XCTAssertTrue(exported.payload.translationServices.contains { $0.id == .compatible && $0.name == "Legacy Custom" })
    }
}
