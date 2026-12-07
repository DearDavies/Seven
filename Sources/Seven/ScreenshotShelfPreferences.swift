import AppKit
import Combine

enum ScreenshotShelfPosition: String, CaseIterable, Identifiable {
    case top, left, right, manual

    var id: Self { self }
    var panelEdge: Self { self == .manual ? .top : self }

    var title: String { L10n.text("screenshotShelf.position.\(rawValue)") }
}

@MainActor
final class ScreenshotShelfPreferences: ObservableObject {
    private static let enabledKey = "screenshotShelf.collect.v1"
    private static let positionKey = "screenshotShelf.position.v1"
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

    init(store: ScreenshotShelfStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        collects = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        position = defaults.string(forKey: Self.positionKey).flatMap(ScreenshotShelfPosition.init) ?? .top
        store.setAcceptingWrites(collects)
    }

    static func edgeConflict(for position: ScreenshotShelfPosition) -> String? {
        guard position == .left || position == .right else { return nil }
        let dockEdge = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        var warnings: [String] = []
        if dockEdge == position.rawValue { warnings.append(L10n.text("screenshotShelf.dockConflict")) }
        if position == .left,
           CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString) as? Bool == true {
            warnings.append(L10n.text("screenshotShelf.stageManagerConflict"))
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }
}
