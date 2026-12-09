import Foundation
import Observation

@MainActor @Observable
final class ScreenshotDeliveryPreferences {
    static let shared = ScreenshotDeliveryPreferences(defaults: .standard)
    static let changed = Notification.Name("Seven.screenshotDeliveryPreferencesChanged")
    static let storageKey = "screenshotDelivery.allowedApps.v1"
    static let displayLimitKey = "screenshotDelivery.displayLimit.v1"

    enum DisplayLimit: Int, CaseIterable {
        case one = 1, two, three
    }

    private let defaults: UserDefaults
    private(set) var allowedBundleIDs: Set<String>
    var displayLimit: DisplayLimit {
        didSet {
            if displayLimit != oldValue { defaults.set(displayLimit.rawValue, forKey: Self.displayLimitKey) }
        }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        allowedBundleIDs = Set(defaults.stringArray(forKey: Self.storageKey) ?? [])
        displayLimit = DisplayLimit(rawValue: defaults.integer(forKey: Self.displayLimitKey)) ?? .three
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
