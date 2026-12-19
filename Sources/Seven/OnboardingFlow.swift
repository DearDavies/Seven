import Combine
import Foundation

@MainActor
final class OnboardingFlow: ObservableObject {
    static let storageKey = "onboarding.v1"

    private enum Status: String {
        case pending
        case completed
    }

    enum Page {
        case permissions, quickStart
    }

    @Published private(set) var page: Page = .permissions

    private let defaults: UserDefaults
    private let hadExistingUsage: Bool

    init(defaults: UserDefaults, hasExistingUsage: @autoclosure () -> Bool) {
        self.defaults = defaults
        let stored = defaults.string(forKey: Self.storageKey).flatMap(Status.init(rawValue:))
        hadExistingUsage = stored == nil && hasExistingUsage()
    }

    func shouldShow(hasPendingRequests: Bool) -> Bool {
        switch status {
        case .completed:
            return false
        case .pending:
            return !hasPendingRequests
        case nil:
            if hadExistingUsage {
                if !hasPendingRequests { save(.completed) }
                return false
            }
            // Setup and launch requests can write preferences while the guide is deferred.
            save(.pending)
            return !hasPendingRequests
        }
    }

    func advance(close: () -> Void) {
        guard status == .pending else { return }
        switch page {
        case .permissions:
            page = .quickStart
        case .quickStart:
            finish()
            close()
        }
    }

    func goBack() {
        page = .permissions
    }

    func finish() {
        guard status == .pending else { return }
        save(.completed)
    }

    private var status: Status? {
        defaults.string(forKey: Self.storageKey).flatMap(Status.init(rawValue:))
    }

    private func save(_ status: Status) {
        defaults.set(status.rawValue, forKey: Self.storageKey)
    }

    static func hasExistingUsage(preferences: [String: Any], dataDirectory: URL) -> Bool {
        let settingsKeys = [
            "serviceInstances.v2", "serviceConfiguration.v1", "configured",
            "appleTranslationEnabled", "ecdictEnabled", "youdaoEnabled", "googleEnabled", "customServiceEnabled",
            "selectionHotKey.v1", "screenshotHotKey.v1", "inputHotKey.v1", "replacementHotKey.v1",
            HotKeyManager.regionCaptureStorageKey, OCRShortcuts.captureStorageKey,
            "primaryLanguage", "secondaryLanguage", "sourceLanguage.v1", "targetLanguage.v1",
            "historyEnabled", HistoryStore.retentionKey, "pinned", PanelPlacementMode.storageKey, SettingsStore.menuBarIconVisibilityKey,
            InterfaceLanguage.preferenceKey, AppearanceMode.storageKey, ThemeManager.lightThemeKey, ThemeManager.darkThemeKey,
            "NSWindow Frame SevenTranslationPanelV2", "NSWindow Frame SevenSettingsWindowV2", "NSWindow Frame SevenHistoryWindow"
        ]
        if settingsKeys.contains(where: { preferences[$0] != nil }) { return true }

        // The directory itself may exist solely for build signing; check only for app data files.
        let dataEntries = [
            "history.json", "history.recovery.json", "favorites.json", "favorites.recovery.json",
            "credentials.json", "ECDICT", "PinLibrary"
        ]
        return dataEntries.contains {
            FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent($0).fileSystemPath)
        }
    }
}
