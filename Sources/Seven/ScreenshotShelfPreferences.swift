import AppKit
import Combine

enum ScreenshotShelfPosition: String, CaseIterable, Identifiable {
    case top, bottom, manual

    var id: Self { self }
    var panelEdge: Self { self == .manual ? .top : self }

    var title: String { L10n.text("screenshotShelf.position.\(rawValue)") }
}

@MainActor
final class ScreenshotShelfPreferences: ObservableObject {
    private static let enabledKey = "screenshotShelf.collect.v1"
    private static let positionKey = "screenshotShelf.position.v1"
    private static let countKey = "screenshotShelf.retainedCount.v1"
    private let defaults: UserDefaults
    let store: ScreenshotShelfStore

    @Published var collects: Bool {
        didSet {
            defaults.set(collects, forKey: Self.enabledKey)
            store.setAcceptingWrites(collects)
        }
    }

    @Published var position: ScreenshotShelfPosition {
        didSet { defaults.set(position.rawValue, forKey: Self.positionKey) }
    }

    /// How many screenshots the shelf keeps; lowering it removes the oldest at once.
    @Published var retainedCount: Int {
        didSet {
            defaults.set(retainedCount, forKey: Self.countKey)
            store.setCountLimit(retainedCount)
        }
    }

    init(store: ScreenshotShelfStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        collects = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        position = defaults.string(forKey: Self.positionKey).flatMap(ScreenshotShelfPosition.init) ?? .top
        let stored = defaults.object(forKey: Self.countKey) as? Int
        let count = stored.flatMap { ScreenshotShelfStore.Limits.countOptions.contains($0) ? $0 : nil }
        retainedCount = count ?? ScreenshotShelfStore.Limits.defaultCount
        store.setAcceptingWrites(collects)
        // Only a saved choice overrides the store's own limits, so a store built with custom limits keeps them.
        if let count { store.setCountLimit(count) }
    }

    static var dockIsAtBottom: Bool {
        let orientation = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        return orientation == nil || orientation == "bottom"
    }

    static func edgeConflict(for position: ScreenshotShelfPosition) -> String? {
        guard position == .bottom, dockIsAtBottom else { return nil }
        return L10n.text("screenshotShelf.dockConflict")
    }
}
