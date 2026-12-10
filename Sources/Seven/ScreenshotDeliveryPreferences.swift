import Foundation
import Observation

@MainActor @Observable
final class ScreenshotDeliveryPreferences {
    static let shared = ScreenshotDeliveryPreferences(defaults: .standard)
    static let changed = Notification.Name("Seven.screenshotDeliveryPreferencesChanged")
    static let storageKey = "screenshotDelivery.allowedApps.v1"
    static let enabledKey = "screenshotDelivery.enabled.v1"

    private let defaults: UserDefaults
    private(set) var allowedBundleIDs: Set<String>
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    var tracksApplications: Bool { isEnabled && !allowedBundleIDs.isEmpty }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        allowedBundleIDs = Set(defaults.stringArray(forKey: Self.storageKey) ?? [])
        isEnabled = defaults.bool(forKey: Self.enabledKey)
    }

    func allowsDelivery(to bundleID: String) -> Bool {
        isEnabled && allowedBundleIDs.contains(bundleID)
    }

    func setAllowed(_ allowed: Bool, bundleID: String) {
        if allowed { allow([bundleID]) }
        else { update(allowedBundleIDs.subtracting([bundleID])) }
    }

    func allow(_ bundleIDs: [String]) {
        update(allowedBundleIDs.union(bundleIDs))
    }

    private func update(_ next: Set<String>) {
        guard allowedBundleIDs != next else { return }
        allowedBundleIDs = next
        defaults.set(next.sorted(), forKey: Self.storageKey)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
