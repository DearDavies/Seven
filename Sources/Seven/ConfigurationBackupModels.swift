import Foundation

enum ConfigurationBackupError: LocalizableIssue, Equatable {
    case invalidFileFormat
    case unsupportedVersion(Int)
    case readFailed
    case writeFailed
    case localStateChangedOrBusy
    case pendingSnapshotCorrupted(String)
    case pendingSnapshotUnsupportedVersion(Int)
    case commitFailedAndRolledBack
    case commitFailedAndRollbackIncomplete

    var issue: LocalizedMessage {
        switch self {
        case .invalidFileFormat:
            return .key("configBackup.error.invalidFormat")
        case .unsupportedVersion(let version):
            return .key("configBackup.error.unsupportedVersion", .count(version))
        case .readFailed:
            return .key("configBackup.error.readFailed")
        case .writeFailed:
            return .key("configBackup.error.writeFailed")
        case .localStateChangedOrBusy:
            return .key("configBackup.error.stateChangedOrBusy")
        case .pendingSnapshotCorrupted(let path):
            return .key("configBackup.error.pendingSnapshotCorrupted", .text(path))
        case .pendingSnapshotUnsupportedVersion(let version):
            return .key("configBackup.error.pendingSnapshotUnsupportedVersion", .count(version))
        case .commitFailedAndRolledBack:
            return .key("configBackup.error.commitRolledBack")
        case .commitFailedAndRollbackIncomplete:
            return .key("configBackup.error.rollbackIncomplete")
        }
    }
}

struct ConfigurationShortcutValue: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case custom
        case cleared
    }

    let shortcutState: State
    let shortcut: KeyboardShortcut?

    static func custom(_ shortcut: KeyboardShortcut) -> Self {
        Self(shortcutState: .custom, shortcut: shortcut)
    }

    static let cleared = Self(shortcutState: .cleared, shortcut: nil)
}

enum ConfigurationSettingValue: Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case stringArray([String])
    case shortcut(ConfigurationShortcutValue)
    case toolbarItems([String: ScreenshotToolbarPreferences.Item])
    case toolOptions(ScreenshotToolOptions)
    /// Forward-compatibility placeholder for unrecognized JSON shapes from newer versions.
    case unsupported
}

extension ConfigurationSettingValue: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String].self) {
            self = .stringArray(value)
        } else if let value = try? container.decode(ConfigurationShortcutValue.self) {
            self = .shortcut(value)
        } else if let value = try? container.decode(ScreenshotToolOptions.self) {
            self = .toolOptions(value)
        } else if let value = try? container.decode([String: ScreenshotToolbarPreferences.Item].self) {
            self = .toolbarItems(value)
        } else {
            self = .unsupported
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .stringArray(let value): try container.encode(value)
        case .shortcut(let value): try container.encode(value)
        case .toolbarItems(let value): try container.encode(value)
        case .toolOptions(let value): try container.encode(value)
        case .unsupported: try container.encodeNil()
        }
    }
}

struct ConfigurationBackupCredentials: Codable, Equatable, Sendable {
    var translation: [String: String]
    var ocr: [String: String]

    init(translation: [String: String] = [:], ocr: [String: String] = [:]) {
        self.translation = translation
        self.ocr = ocr
    }
}

struct ConfigurationBackupPayload: Codable, Equatable {
    var settings: [String: ConfigurationSettingValue]
    // Unlisted keys in older files must never erase settings added by a newer build.
    var defaultSettings: [String] = []
    private(set) var undecodableServiceCount = 0
    var translationServices: [ServiceInstance]
    var ocrServices: [OCRAIServiceDefinition]
    var translationCardModes: [String: String]
    var credentials: ConfigurationBackupCredentials?

    init(
        settings: [String: ConfigurationSettingValue] = [:],
        translationServices: [ServiceInstance] = [],
        ocrServices: [OCRAIServiceDefinition] = [],
        translationCardModes: [String: String] = [:],
        credentials: ConfigurationBackupCredentials? = nil
    ) {
        self.settings = settings
        self.translationServices = translationServices
        self.ocrServices = ocrServices
        self.translationCardModes = translationCardModes
        self.credentials = credentials
    }

    private struct ServiceEntry<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case settings, defaultSettings, translationServices, ocrServices
        case translationCardModes = "serviceCardModes"
        case credentials
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settings = try container.decodeIfPresent([String: ConfigurationSettingValue].self, forKey: .settings) ?? [:]
        defaultSettings = try container.decodeIfPresent([String].self, forKey: .defaultSettings) ?? []
        let translations = try container.decodeIfPresent([ServiceEntry<ServiceInstance>].self, forKey: .translationServices) ?? []
        let ocr = try container.decodeIfPresent([ServiceEntry<OCRAIServiceDefinition>].self, forKey: .ocrServices) ?? []
        translationServices = translations.compactMap(\.value)
        ocrServices = ocr.compactMap(\.value)
        undecodableServiceCount = translations.count + ocr.count - translationServices.count - ocrServices.count
        translationCardModes = try container.decodeIfPresent([String: String].self, forKey: .translationCardModes) ?? [:]
        credentials = try container.decodeIfPresent(ConfigurationBackupCredentials.self, forKey: .credentials)
    }
}

struct ConfigurationBackupEnvelope: Codable, Equatable {
    static let formatIdentifier = "seven-config"
    static let currentSchemaVersion = 1

    var format: String
    var schemaVersion: Int
    var appVersion: String
    var exportedAt: Date
    var includesAPIKeys: Bool
    var payload: ConfigurationBackupPayload

    init(
        format: String = Self.formatIdentifier,
        schemaVersion: Int = Self.currentSchemaVersion,
        appVersion: String,
        exportedAt: Date = Date(),
        includesAPIKeys: Bool,
        payload: ConfigurationBackupPayload
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.includesAPIKeys = includesAPIKeys
        self.payload = payload
    }
}

struct ConfigurationImportPreview: Equatable {
    let appVersion: String
    let exportedAt: Date
    let includesAPIKeys: Bool
    let settingsToApply: Int
    let translationServicesAdded: Int
    let translationServicesUpdated: Int
    let ocrServicesAdded: Int
    let ocrServicesUpdated: Int
    let apiKeysToWrite: Int
    let apiKeysPreservedLocally: Int
    let skippedInvalidSettings: Int
    let skippedUnsafeServices: Int
    let downgradedSaveLocations: Int

    var totalSkippedItems: Int { skippedInvalidSettings + skippedUnsafeServices }
}

struct PreparedConfigurationImport {
    let preview: ConfigurationImportPreview
    let envelope: ConfigurationBackupEnvelope
    let defaultSettings: [String]
    let resolvedSettings: [(key: String, value: ConfigurationSettingValue)]
    let mergedTranslationServices: [ServiceInstance]
    let resolvedServiceCardModes: [String: ServiceCardMode]
    let mergedOCRServices: [OCRAIServiceDefinition]
    let mergedTranslationCredentials: [String: String]?
    let mergedOCRCredentials: [String: String]?
}

/// Temporary snapshot written before import so failed or interrupted commits roll back cleanly.
struct ConfigurationRestoreSnapshot: Codable, Equatable {
    static let currentVersion = 2

    struct DefaultsEntry: Codable, Equatable {
        let key: String
        let existed: Bool
        let value: ConfigurationSettingValue? // Version 1 only.
        var propertyList: Data?
    }

    var version: Int = Self.currentVersion
    var createdAt: Date
    var defaultsEntries: [DefaultsEntry]
    var hadServiceInstancesData: Bool
    var translationServices: [ServiceInstance]?
    var translationCardModes: [String: String?]
    var hadOCRServicesData: Bool
    var ocrServices: [OCRAIServiceDefinition]?
    var translationCredentials: [String: String]
    var ocrCredentials: [String: String]
}
