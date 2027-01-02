import Darwin
import Foundation

/// Coordinates allowlisted configuration export, preview, merge-import, temporary pre-import snapshotting, and automatic rollback.
@MainActor
final class ConfigurationBackupService {
    private enum DirectoryLockResult<Value> {
        case acquired(Value)
        case missingDirectory
        case busy
    }

    private let defaults: UserDefaults
    private let translationCredentials: any CredentialSnapshotStoring
    private let ocrCredentials: any CredentialSnapshotStoring
    private let translationModel: TranslationModel?
    private let ocrStore: OCRAIServiceStore?
    private let backupDirectory: URL
    private let appVersion: String
    private let now: () -> Date
    private let folderExists: (String) -> Bool
    private let onAfterDefaultsWrite: (() throws -> Void)?

    var pendingSnapshotURL: URL {
        backupDirectory.appending(path: ".config-restore.pending", directoryHint: .notDirectory)
    }

    static func recoverInterruptedImportOnLaunch(
        defaults: UserDefaults = .standard,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        let directory = AppDataPaths.directory(
            variant: AppDataPaths.variant(bundleIdentifier: bundleIdentifier)
        )
        let service = ConfigurationBackupService(
            defaults: defaults,
            translationCredentials: FileCredentialStore(directory: directory),
            ocrCredentials: FileCredentialStore(directory: directory.appending(path: "OCR")),
            backupDirectory: directory
        )
        _ = try? service.recoverInterruptedImport()
    }

    init(
        defaults: UserDefaults = .standard,
        translationCredentials: any CredentialSnapshotStoring = FileCredentialStore(),
        ocrCredentials: any CredentialSnapshotStoring = FileCredentialStore(
            directory: FileCredentialStore().directory.appending(path: "OCR")
        ),
        translationModel: TranslationModel? = nil,
        ocrStore: OCRAIServiceStore? = nil,
        backupDirectory: URL? = nil,
        appVersion: String? = nil,
        now: @escaping () -> Date = Date.init,
        folderExists: @escaping (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        },
        onAfterDefaultsWrite: (() throws -> Void)? = nil
    ) {
        self.defaults = defaults
        self.translationCredentials = translationCredentials
        self.ocrCredentials = ocrCredentials
        self.translationModel = translationModel
        self.ocrStore = ocrStore
        self.backupDirectory = backupDirectory ?? AppDataPaths.directory(
            variant: AppDataPaths.variant(bundleIdentifier: Bundle.main.bundleIdentifier)
        )
        self.appVersion = appVersion
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "0.0.0"
        self.now = now
        self.folderExists = folderExists
        self.onAfterDefaultsWrite = onAfterDefaultsWrite
    }

    // MARK: - Export

    func buildExportEnvelope(includeAPIKeys: Bool) throws -> ConfigurationBackupEnvelope {
        var settings: [String: ConfigurationSettingValue] = [:]
        var defaultSettings: [String] = []
        for descriptor in ConfigurationSettingRegistry.descriptors {
            if let value = ConfigurationSettingRegistry.readValue(for: descriptor, from: defaults) {
                settings[descriptor.key] = value
            } else if defaults.object(forKey: descriptor.key) == nil {
                defaultSettings.append(descriptor.key)
            }
        }

        let settingsStore = SettingsStore(defaults: defaults)
        let translationServices = currentTranslationServices(using: settingsStore).filter {
            $0.baseAddress.isEmpty || isSafeBaseAddress($0.baseAddress)
        }
        var cardModes: [String: String] = [:]
        for service in translationServices {
            cardModes[service.id.rawValue] = settingsStore.serviceCardMode(service.id).rawValue
        }

        let ocrServices = currentOCRServices().filter {
            $0.baseAddress.isEmpty || isSafeBaseAddress($0.baseAddress)
        }

        let credentials: ConfigurationBackupCredentials?
        if includeAPIKeys {
            let translationAll = try translationCredentials.readAllEntries()
            let ocrAll = try ocrCredentials.readAllEntries()

            var translationKeys: [String: String] = [:]
            for service in translationServices where !service.provider.isBuiltIn {
                if let value = translationAll[service.id.rawValue], !value.isEmpty {
                    translationKeys[service.id.rawValue] = value
                }
            }

            var ocrKeys: [String: String] = [:]
            for service in ocrServices {
                if let value = ocrAll[service.credentialSlot], !value.isEmpty {
                    ocrKeys[service.id.uuidString] = value
                }
            }
            credentials = ConfigurationBackupCredentials(translation: translationKeys, ocr: ocrKeys)
        } else {
            credentials = nil
        }

        var payload = ConfigurationBackupPayload(
            settings: settings,
            translationServices: translationServices,
            ocrServices: ocrServices,
            translationCardModes: cardModes,
            credentials: credentials
        )
        payload.defaultSettings = defaultSettings.sorted()
        return ConfigurationBackupEnvelope(
            appVersion: appVersion,
            exportedAt: now(),
            includesAPIKeys: includeAPIKeys,
            payload: payload
        )
    }

    func encodeEnvelope(_ envelope: ConfigurationBackupEnvelope) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    func exportToFile(at destination: URL, includeAPIKeys: Bool) throws {
        let envelope = try buildExportEnvelope(includeAPIKeys: includeAPIKeys)
        let data = try encodeEnvelope(envelope)
        try writeExportFile(data, to: destination, restrictedPermissions: includeAPIKeys)
    }

    static func defaultExportFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Seven-Config-\(formatter.string(from: date)).json"
    }

    // MARK: - Decode & Preview

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            if let seconds = try? value.decode(Double.self) {
                return Date(timeIntervalSinceReferenceDate: seconds)
            }
            // The original export and restore formats wrote whole-second ISO dates.
            return try Date(try value.decode(String.self), strategy: .iso8601)
        }
        return decoder
    }

    func decodeEnvelope(from data: Data) throws -> ConfigurationBackupEnvelope {
        struct HeaderProbe: Decodable {
            let format: String?
            let schemaVersion: Int?
        }
        let decoder = makeDecoder()
        guard let header = try? decoder.decode(HeaderProbe.self, from: data),
              header.format == ConfigurationBackupEnvelope.formatIdentifier,
              let version = header.schemaVersion else {
            throw ConfigurationBackupError.invalidFileFormat
        }
        guard version <= ConfigurationBackupEnvelope.currentSchemaVersion else {
            throw ConfigurationBackupError.unsupportedVersion(version)
        }
        guard version >= 1 else {
            throw ConfigurationBackupError.invalidFileFormat
        }
        do {
            return try decoder.decode(ConfigurationBackupEnvelope.self, from: data)
        } catch {
            throw ConfigurationBackupError.invalidFileFormat
        }
    }

    func prepareImport(fromFile url: URL) throws -> PreparedConfigurationImport {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ConfigurationBackupError.readFailed
        }
        return try prepareImport(from: data)
    }

    func prepareImport(from data: Data) throws -> PreparedConfigurationImport {
        try prepareImport(envelope: decodeEnvelope(from: data))
    }

    private func prepareImport(envelope: ConfigurationBackupEnvelope) throws -> PreparedConfigurationImport {
        let payload = envelope.payload

        // 1. Validate allowlisted settings and handle machine-local save-folder safety downgrades.
        var resolvedSettings: [(key: String, value: ConfigurationSettingValue)] = []
        var skippedInvalidSettings = 0
        var downgradedSaveLocations = 0

        var defaultSettings: [String] = []
        let requestedDefaults = Set(payload.defaultSettings)
        skippedInvalidSettings += payload.defaultSettings.count - requestedDefaults.count
        for key in requestedDefaults.sorted() {
            guard ConfigurationSettingRegistry.byKey[key] != nil, payload.settings[key] == nil,
                  !ConfigurationSettingRegistry.reducesRetention(for: key, value: nil, in: defaults) else {
                skippedInvalidSettings += 1
                continue
            }
            if let value = ConfigurationSettingRegistry.effectiveMigratedValue(for: key, in: nil) {
                resolvedSettings.append((key, value))
            } else {
                defaultSettings.append(key)
            }
        }
        for key in payload.settings.keys.sorted() {
            guard let rawValue = payload.settings[key],
                  let descriptor = ConfigurationSettingRegistry.byKey[key],
                  var validated = ConfigurationSettingRegistry.validate(rawValue, for: descriptor),
                  !ConfigurationSettingRegistry.reducesRetention(for: key, value: validated, in: defaults) else {
                skippedInvalidSettings += 1
                continue
            }

            if key == ScreenshotSavePreferences.locationKey,
               case .string(let rawLocation) = validated,
               rawLocation == ScreenshotSaveLocation.folder.rawValue,
               !hasExistingFolder(forKey: ScreenshotSavePreferences.folderKey) {
                validated = .string(ScreenshotSaveLocation.ask.rawValue)
                downgradedSaveLocations += 1
            } else if key == RecordingOutputPreferences.locationKey,
                      case .string(let rawLocation) = validated,
                      rawLocation == ScreenshotSaveLocation.folder.rawValue,
                      !hasExistingFolder(forKey: RecordingOutputPreferences.folderKey) {
                validated = .string(ScreenshotSaveLocation.ask.rawValue)
                downgradedSaveLocations += 1
            }

            resolvedSettings.append((key, validated))
        }

        // 2. Validate and merge translation services by ID (preserving local-only instances).
        let settingsStore = SettingsStore(defaults: defaults)
        var mergedTranslationServices = currentTranslationServices(using: settingsStore)
        var translationServicesAdded = 0
        var translationServicesUpdated = 0
        let existingTranslationCreds = try translationCredentials.readAllEntries()
        let existingOCRCreds = try ocrCredentials.readAllEntries()
        let incomingCreds = envelope.includesAPIKeys ? payload.credentials : nil
        var skippedUnsafeServices = payload.undecodableServiceCount
        var acceptedTranslationIDs = Set<String>()

        for incoming in payload.translationServices {
            guard let normalized = validatedTranslationService(incoming) else {
                skippedUnsafeServices += 1
                continue
            }
            let slot = normalized.id.rawValue
            let index = mergedTranslationServices.firstIndex(where: { $0.id == normalized.id })
            guard !acceptedTranslationIDs.contains(slot),
                  canMerge(existingKey: existingTranslationCreds[slot], incomingKey: incomingCreds?.translation[slot],
                           local: index.map { mergedTranslationServices[$0].configuration },
                           incoming: normalized.configuration) else {
                skippedUnsafeServices += 1
                continue
            }
            acceptedTranslationIDs.insert(slot)
            if let index {
                mergedTranslationServices[index] = normalized
                translationServicesUpdated += 1
            } else {
                mergedTranslationServices.append(normalized)
                translationServicesAdded += 1
            }
        }

        var resolvedServiceCardModes: [String: ServiceCardMode] = [:]
        for (rawID, rawMode) in payload.translationCardModes where acceptedTranslationIDs.contains(rawID) {
            guard let mode = ServiceCardMode(rawValue: rawMode) else {
                skippedInvalidSettings += 1
                continue
            }
            resolvedServiceCardModes[rawID] = mode
        }

        // 3. Validate and merge OCR AI services by ID (preserving local-only instances).
        var mergedOCRServices = currentOCRServices()
        var ocrServicesAdded = 0
        var ocrServicesUpdated = 0
        var acceptedOCRIDs = Set<UUID>()

        for incoming in payload.ocrServices {
            guard let normalized = validatedOCRService(incoming) else {
                skippedUnsafeServices += 1
                continue
            }
            let idKey = normalized.id.uuidString
            let index = mergedOCRServices.firstIndex(where: { $0.id == normalized.id })
            guard !acceptedOCRIDs.contains(normalized.id),
                  canMerge(existingKey: existingOCRCreds[normalized.credentialSlot], incomingKey: incomingCreds?.ocr[idKey],
                           local: index.map { mergedOCRServices[$0].configuration },
                           incoming: normalized.configuration) else {
                skippedUnsafeServices += 1
                continue
            }
            acceptedOCRIDs.insert(normalized.id)
            if let index {
                mergedOCRServices[index] = normalized
                ocrServicesUpdated += 1
            } else {
                mergedOCRServices.append(normalized)
                ocrServicesAdded += 1
            }
        }

        // 4. Plan credential merge (never overwrite an existing local key with empty/missing input).
        var mergedTranslationCreds: [String: String]?
        var mergedOCRCreds: [String: String]?
        var apiKeysToWrite = 0
        var apiKeysPreservedLocally = 0

        if let incomingCreds {
            var nextTranslation = existingTranslationCreds
            for service in mergedTranslationServices where !service.provider.isBuiltIn {
                let slot = service.id.rawValue
                if acceptedTranslationIDs.contains(slot), let candidate = usableKey(incomingCreds.translation[slot]) {
                    nextTranslation[slot] = candidate
                    apiKeysToWrite += 1
                } else if let existing = existingTranslationCreds[slot], !existing.isEmpty {
                    apiKeysPreservedLocally += 1
                }
            }

            var nextOCR = existingOCRCreds
            for service in mergedOCRServices {
                if acceptedOCRIDs.contains(service.id), let candidate = usableKey(incomingCreds.ocr[service.id.uuidString]) {
                    nextOCR[service.credentialSlot] = candidate
                    apiKeysToWrite += 1
                } else if let existing = existingOCRCreds[service.credentialSlot], !existing.isEmpty {
                    apiKeysPreservedLocally += 1
                }
            }

            mergedTranslationCreds = nextTranslation
            mergedOCRCreds = nextOCR
        } else {
            apiKeysPreservedLocally =
                existingTranslationCreds.values.filter { !$0.isEmpty }.count +
                existingOCRCreds.values.filter { !$0.isEmpty }.count
        }

        let preview = ConfigurationImportPreview(
            appVersion: envelope.appVersion,
            exportedAt: envelope.exportedAt,
            includesAPIKeys: envelope.includesAPIKeys && payload.credentials != nil,
            settingsToApply: defaultSettings.count + resolvedSettings.count + resolvedServiceCardModes.count,
            translationServicesAdded: translationServicesAdded,
            translationServicesUpdated: translationServicesUpdated,
            ocrServicesAdded: ocrServicesAdded,
            ocrServicesUpdated: ocrServicesUpdated,
            apiKeysToWrite: apiKeysToWrite,
            apiKeysPreservedLocally: apiKeysPreservedLocally,
            skippedInvalidSettings: skippedInvalidSettings,
            skippedUnsafeServices: skippedUnsafeServices,
            downgradedSaveLocations: downgradedSaveLocations
        )

        return PreparedConfigurationImport(
            preview: preview,
            envelope: envelope,
            defaultSettings: defaultSettings,
            resolvedSettings: resolvedSettings,
            mergedTranslationServices: mergedTranslationServices,
            resolvedServiceCardModes: resolvedServiceCardModes,
            mergedOCRServices: mergedOCRServices,
            mergedTranslationCredentials: mergedTranslationCreds,
            mergedOCRCredentials: mergedOCRCreds
        )
    }

    // MARK: - Transactional Apply & Rollback

    func applyImport(_ previewed: PreparedConfigurationImport) throws {
        switch try withBackupDirectoryLock(createIfMissing: true, { dirFD in
            if try recoverInterruptedImportLocked(dirFD: dirFD) {
                refreshServices()
            }
            // Never apply a credential or preview decision made against an out-of-date local state.
            let prepared = try prepareImport(envelope: previewed.envelope)
            guard prepared.preview == previewed.preview,
                  prepared.mergedTranslationServices == previewed.mergedTranslationServices,
                  prepared.mergedOCRServices == previewed.mergedOCRServices,
                  prepared.mergedTranslationCredentials == previewed.mergedTranslationCredentials,
                  prepared.mergedOCRCredentials == previewed.mergedOCRCredentials
            else { throw ConfigurationBackupError.localStateChangedOrBusy }
            let extraCardModeIDs = Set(prepared.resolvedServiceCardModes.keys)
                .union(prepared.mergedTranslationServices.map(\.id.rawValue))
            let snapshot = try captureSnapshot(extraCardModeIDs: extraCardModeIDs)
            let staged = pendingSnapshotURL
            try writeRestoreSnapshot(snapshot, to: staged, directoryFD: dirFD)

            do {
                if let nextTranslationCreds = prepared.mergedTranslationCredentials {
                    try translationCredentials.replaceAllEntries(nextTranslationCreds)
                }
                if let nextOCRCreds = prepared.mergedOCRCredentials {
                    try ocrCredentials.replaceAllEntries(nextOCRCreds)
                }

                // Persist merged service lists and card modes.
                let settingsStore = SettingsStore(defaults: defaults)
                let encodedTranslation = try JSONEncoder().encode(prepared.mergedTranslationServices)
                defaults.set(encodedTranslation, forKey: SettingsStore.serviceInstancesKey)
                for (rawID, mode) in prepared.resolvedServiceCardModes {
                    settingsStore.setServiceCardMode(mode, provider: TranslationProviderID(rawValue: rawID))
                }
                let encodedOCR = try JSONEncoder().encode(OCRAIServiceStore.Library(services: prepared.mergedOCRServices))
                defaults.set(encodedOCR, forKey: OCRAIServiceStore.storageKey)

                for key in prepared.defaultSettings {
                    defaults.removeObject(forKey: key)
                    if key == ConfigurationSettingRegistry.spotlightKey {
                        defaults.removeObject(forKey: ScreenshotToolPreferences.spotlightOpacityUpdatedKey)
                    }
                }
                for (key, value) in prepared.resolvedSettings {
                    if let descriptor = ConfigurationSettingRegistry.byKey[key] {
                        ConfigurationSettingRegistry.writeValue(value, for: descriptor, to: defaults)
                    }
                }

                try onAfterDefaultsWrite?()
                // Post-write verification for critical stores, then remove the temporary rollback snapshot.
                guard defaults.data(forKey: SettingsStore.serviceInstancesKey) == encodedTranslation,
                      defaults.data(forKey: OCRAIServiceStore.storageKey) == encodedOCR,
                      unlink(staged.fileSystemPath) == 0 else {
                    throw ConfigurationBackupError.writeFailed
                }
                _ = fsync(dirFD)
            } catch {
                do {
                    try restoreSnapshot(snapshot)
                } catch {
                    // Leave the staged snapshot for automatic recovery on the next launch or import.
                    throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
                }
                guard unlink(staged.fileSystemPath) == 0 else {
                    throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
                }
                _ = fsync(dirFD)
                throw ConfigurationBackupError.commitFailedAndRolledBack
            }
            refreshServices()
        }) {
        case .acquired:
            break
        case .busy:
            throw ConfigurationBackupError.localStateChangedOrBusy
        case .missingDirectory:
            throw ConfigurationBackupError.writeFailed
        }
    }

    @discardableResult
    func recoverInterruptedImport() throws -> Bool {
        switch try withBackupDirectoryLock(createIfMissing: false, { dirFD in
            try recoverInterruptedImportLocked(dirFD: dirFD)
        }) {
        case .acquired(let recovered):
            if recovered {
                refreshServices()
            }
            return recovered
        case .missingDirectory, .busy:
            return false
        }
    }

    private func refreshServices() {
        translationModel?.reloadImportedServices()
        ocrStore?.reloadImportedServices()
    }

    // MARK: - Snapshot Persistence

    private func captureSnapshot(extraCardModeIDs: Set<String>) throws -> ConfigurationRestoreSnapshot {
        // Rollback must preserve even values that this version cannot validate for export.
        let keys = ConfigurationSettingRegistry.descriptors.map(\.key) + [ScreenshotToolPreferences.spotlightOpacityUpdatedKey]
        let defaultsEntries: [ConfigurationRestoreSnapshot.DefaultsEntry] = try keys.map { key in
            let original = try defaults.object(forKey: key).map {
                try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
            }
            return .init(key: key, existed: original != nil, value: nil, propertyList: original)
        }

        let settingsStore = SettingsStore(defaults: defaults)
        let hadServiceInstancesData = settingsStore.hasServiceInstancesData
        let existingServices = hadServiceInstancesData ? settingsStore.serviceInstances : nil

        let cardModeIDs = extraCardModeIDs.union((existingServices ?? []).map(\.id.rawValue))
        var cardModes: [String: String?] = [:]
        for rawID in cardModeIDs {
            cardModes[rawID] = .some(defaults.string(forKey: SettingsStore.serviceCardModeKey(rawID)))
        }

        let hadOCRServicesData = defaults.object(forKey: OCRAIServiceStore.storageKey) != nil
        let existingOCR = hadOCRServicesData ? currentOCRServices() : nil

        return ConfigurationRestoreSnapshot(
            createdAt: now(),
            defaultsEntries: defaultsEntries,
            hadServiceInstancesData: hadServiceInstancesData,
            translationServices: existingServices,
            translationCardModes: cardModes,
            hadOCRServicesData: hadOCRServicesData,
            ocrServices: existingOCR,
            translationCredentials: try translationCredentials.readAllEntries(),
            ocrCredentials: try ocrCredentials.readAllEntries()
        )
    }

    private func restoreSnapshot(_ snapshot: ConfigurationRestoreSnapshot) throws {
        try translationCredentials.replaceAllEntries(snapshot.translationCredentials)
        try ocrCredentials.replaceAllEntries(snapshot.ocrCredentials)

        if snapshot.hadServiceInstancesData, let services = snapshot.translationServices {
            let encoded = try JSONEncoder().encode(services)
            defaults.set(encoded, forKey: SettingsStore.serviceInstancesKey)
        } else {
            defaults.removeObject(forKey: SettingsStore.serviceInstancesKey)
        }

        for (rawID, rawMode) in snapshot.translationCardModes {
            let key = SettingsStore.serviceCardModeKey(rawID)
            if let rawMode {
                defaults.set(rawMode, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        if snapshot.hadOCRServicesData, let ocrServices = snapshot.ocrServices {
            let encoded = try JSONEncoder().encode(OCRAIServiceStore.Library(services: ocrServices))
            defaults.set(encoded, forKey: OCRAIServiceStore.storageKey)
        } else {
            defaults.removeObject(forKey: OCRAIServiceStore.storageKey)
        }

        for entry in snapshot.defaultsEntries {
            let descriptor = ConfigurationSettingRegistry.byKey[entry.key]
            guard descriptor != nil || entry.key == ScreenshotToolPreferences.spotlightOpacityUpdatedKey else { continue }
            if !entry.existed {
                defaults.removeObject(forKey: entry.key)
            } else if let data = entry.propertyList {
                let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                defaults.set(value, forKey: entry.key)
            } else if let descriptor, let value = entry.value {
                ConfigurationSettingRegistry.writeValue(value, for: descriptor, to: defaults)
            }
        }
    }

    private func writeRestoreSnapshot(_ snapshot: ConfigurationRestoreSnapshot, to destination: URL, directoryFD: Int32) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        let temporary = backupDirectory.appending(path: ".config-restore-\(UUID().uuidString).tmp", directoryHint: .notDirectory)
        let descriptor = open(temporary.fileSystemPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ConfigurationBackupError.writeFailed }
        defer { close(descriptor); unlink(temporary.fileSystemPath) }

        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(),
              fchmod(descriptor, 0o600) == 0 else {
            throw ConfigurationBackupError.writeFailed
        }
        try writeAllBytes(data, to: descriptor)
        guard fsync(descriptor) == 0,
              rename(temporary.fileSystemPath, destination.fileSystemPath) == 0 else {
            throw ConfigurationBackupError.writeFailed
        }
        guard fsync(directoryFD) == 0 else {
            _ = unlink(destination.fileSystemPath)
            throw ConfigurationBackupError.writeFailed
        }
    }

    private func withBackupDirectoryLock<Value>(
        createIfMissing: Bool,
        _ body: (Int32) throws -> Value
    ) throws -> DirectoryLockResult<Value> {
        if createIfMissing {
            do {
                try FileManager.default.createDirectory(
                    at: backupDirectory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw ConfigurationBackupError.writeFailed
            }
        }
        let dirFD = open(backupDirectory.fileSystemPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirFD < 0 {
            if !createIfMissing && errno == ENOENT {
                return .missingDirectory
            }
            throw createIfMissing ? ConfigurationBackupError.writeFailed : ConfigurationBackupError.readFailed
        }
        defer { close(dirFD) }

        var dirInfo = stat()
        guard fstat(dirFD, &dirInfo) == 0,
              dirInfo.st_mode & S_IFMT == S_IFDIR,
              dirInfo.st_uid == getuid() else {
            throw createIfMissing ? ConfigurationBackupError.writeFailed : ConfigurationBackupError.readFailed
        }
        if createIfMissing {
            guard fchmod(dirFD, 0o700) == 0 else {
                throw ConfigurationBackupError.writeFailed
            }
        }

        while flock(dirFD, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            if errno == EWOULDBLOCK || errno == EAGAIN {
                return .busy
            }
            throw createIfMissing ? ConfigurationBackupError.writeFailed : ConfigurationBackupError.readFailed
        }
        defer { _ = flock(dirFD, LOCK_UN) }
        return .acquired(try body(dirFD))
    }

    // A fully written pending snapshot holds the pre-import state from an interrupted or incomplete rollback.
    private func recoverInterruptedImportLocked(dirFD: Int32) throws -> Bool {
        let pending = pendingSnapshotURL
        var info = stat()
        guard lstat(pending.fileSystemPath, &info) == 0 else {
            if errno == ENOENT { return false }
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ConfigurationBackupError.pendingSnapshotCorrupted(pending.fileSystemPath)
        }
        guard info.st_uid == getuid() else {
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }
        let snapshot = try readSnapshot(at: pending)
        do {
            try restoreSnapshot(snapshot)
        } catch {
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }
        guard unlink(pending.fileSystemPath) == 0 else {
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }
        _ = fsync(dirFD)
        return true
    }

    private func readSnapshot(at url: URL) throws -> ConfigurationRestoreSnapshot {
        struct SnapshotVersionProbe: Decodable {
            let version: Int?
        }

        let descriptor = open(url.fileSystemPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ConfigurationBackupError.pendingSnapshotCorrupted(url.fileSystemPath)
        }
        guard info.st_uid == getuid() else {
            throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw ConfigurationBackupError.commitFailedAndRollbackIncomplete
            }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }

        let decoder = makeDecoder()
        if let probe = try? decoder.decode(SnapshotVersionProbe.self, from: data),
           let version = probe.version,
           version > ConfigurationRestoreSnapshot.currentVersion {
            throw ConfigurationBackupError.pendingSnapshotUnsupportedVersion(version)
        }
        guard let snapshot = try? decoder.decode(ConfigurationRestoreSnapshot.self, from: data),
              (1...ConfigurationRestoreSnapshot.currentVersion).contains(snapshot.version) else {
            throw ConfigurationBackupError.pendingSnapshotCorrupted(url.fileSystemPath)
        }
        return snapshot
    }

    // MARK: - Helpers

    private func currentTranslationServices(using settingsStore: SettingsStore) -> [ServiceInstance] {
        settingsStore.resolvedServiceInstances()
    }

    private func currentOCRServices() -> [OCRAIServiceDefinition] {
        OCRAIServiceStore.loadLibrary(from: defaults).services
    }

    private func hasExistingFolder(forKey key: String) -> Bool {
        guard let path = defaults.string(forKey: key), !path.isEmpty else { return false }
        return folderExists(path)
    }

    private func validatedTranslationService(_ incoming: ServiceInstance) -> ServiceInstance? {
        var service = incoming
        if service.provider.isBuiltIn {
            guard let builtInID = service.provider.builtInID, service.id == builtInID else { return nil }
            return service
        }
        guard !service.id.isBuiltIn, !service.id.rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard (15...300).contains(service.timeoutSeconds) else { return nil }
        service.baseAddress = ServiceEndpoint.normalizedBase(service.baseAddress)
        if !service.baseAddress.isEmpty {
            guard isSafeBaseAddress(service.baseAddress) else { return nil }
        }
        return service
    }

    private func validatedOCRService(_ incoming: OCRAIServiceDefinition) -> OCRAIServiceDefinition? {
        guard !incoming.provider.isBuiltIn else { return nil }
        var service = incoming
        guard (15...300).contains(service.timeoutSeconds) else { return nil }
        service.baseAddress = ServiceEndpoint.normalizedBase(service.baseAddress)
        if !service.baseAddress.isEmpty {
            guard isSafeBaseAddress(service.baseAddress) else { return nil }
        }
        return service
    }

    private func usableKey(_ raw: String?) -> String? {
        guard let raw, !raw.contains("\n"), !raw.contains("\r") else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func canMerge(existingKey: String?, incomingKey: String?,
                          local: ServiceConfiguration?, incoming: ServiceConfiguration) -> Bool {
        guard let existingKey, !existingKey.isEmpty else { return true }
        if let replacement = usableKey(incomingKey), replacement != existingKey { return true }
        // A service ID identifies a credential slot, not the origin authorized to receive it.
        guard let local, local.reasoningProvider == incoming.reasoningProvider,
              let old = URLComponents(string: local.endpoint),
              let new = URLComponents(string: incoming.endpoint),
              let host = old.host, !host.isEmpty else { return false }
        let defaultPort = old.scheme == "https" ? 443 : 80
        return old.scheme == new.scheme && host.lowercased() == new.host?.lowercased()
            && (old.port ?? defaultPort) == (new.port ?? defaultPort)
    }

    private func isSafeBaseAddress(_ address: String) -> Bool {
        guard let components = URLComponents(string: address),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.url != nil else {
            return false
        }
        return components.scheme == "https"
            || (components.scheme == "http" && ServiceEndpoint.isLoopbackHost(host))
    }

    private func writeExportFile(_ data: Data, to destination: URL, restrictedPermissions: Bool) throws {
        if restrictedPermissions {
            let directory = destination.deletingLastPathComponent()
            let temporary = directory.appending(path: ".\(destination.lastPathComponent)-\(UUID().uuidString).tmp", directoryHint: .notDirectory)
            let descriptor = open(temporary.fileSystemPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw ConfigurationBackupError.writeFailed }
            defer { close(descriptor); unlink(temporary.fileSystemPath) }
            guard fchmod(descriptor, 0o600) == 0 else { throw ConfigurationBackupError.writeFailed }
            try writeAllBytes(data, to: descriptor)
            guard fsync(descriptor) == 0,
                  rename(temporary.fileSystemPath, destination.fileSystemPath) == 0 else {
                throw ConfigurationBackupError.writeFailed
            }
        } else {
            do {
                try data.write(to: destination, options: .atomic)
            } catch {
                throw ConfigurationBackupError.writeFailed
            }
        }
    }

    private func writeAllBytes(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw ConfigurationBackupError.writeFailed
                }
                guard count > 0 else { throw ConfigurationBackupError.writeFailed }
                offset += count
            }
        }
    }
}
