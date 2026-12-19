import AppKit
import Combine

enum ScreenshotShelfPosition: String, CaseIterable, Identifiable {
    case top, left, right, manual

    var id: Self { self }
    /// The edge the panel attaches to; opening from the menu or shortcut without an edge uses the top.
    var panelEdge: Self { self == .manual ? .top : self }
    /// Side edges hold a vertical column of cards; the top holds a row.
    var isVertical: Bool { self == .left || self == .right }

    var title: String { L10n.text("screenshotShelf.position.\(rawValue)") }
}

@MainActor
final class ScreenshotShelfPreferences: ObservableObject {
    private static let enabledKey = "screenshotShelf.enabled.v1"
    private static let positionKey = "screenshotShelf.position.v1"
    private static let countKey = "screenshotShelf.retainedCount.v1"
    private static let recordingBytesKey = "screenshotShelf.recordingBytes.v1"
    private let defaults: UserDefaults
    let store: ScreenshotShelfStore
    /// Lets the app close the panel and release the shortcut when the feature is turned off.
    var enabledChanged: (Bool) -> Void = { _ in }

    /// Turning Screenshot History off stops collecting and opening it; existing screenshots stay until cleared.
    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            store.setAcceptingWrites(isEnabled)
            if isEnabled != oldValue { enabledChanged(isEnabled) }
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

    /// The total size recordings may take; lowering it removes the oldest recordings at once.
    @Published var recordingByteLimit: Int64 {
        didSet {
            defaults.set(recordingByteLimit, forKey: Self.recordingBytesKey)
            store.setRecordingByteLimit(recordingByteLimit)
        }
    }

    init(store: ScreenshotShelfStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        position = defaults.string(forKey: Self.positionKey).flatMap(ScreenshotShelfPosition.init) ?? .top
        let stored = defaults.object(forKey: Self.countKey) as? Int
        let count = stored.flatMap { ScreenshotShelfStore.Limits.countOptions.contains($0) ? $0 : nil }
        retainedCount = count ?? ScreenshotShelfStore.Limits.defaultCount
        let storedBytes = (defaults.object(forKey: Self.recordingBytesKey) as? NSNumber)?.int64Value
        let bytes = storedBytes.flatMap { ScreenshotShelfStore.Limits.recordingByteOptions.contains($0) ? $0 : nil }
        recordingByteLimit = bytes ?? ScreenshotShelfStore.Limits.defaultRecordingBytes
        store.setAcceptingWrites(isEnabled)
        // Only a saved choice overrides the store's own limits, so a store built with custom limits keeps them.
        if let count { store.setCountLimit(count) }
        if let bytes { store.setRecordingByteLimit(bytes) }
    }

    /// The side the Dock sits on, read from its preferences; the Dock defaults to the bottom.
    static var dockSide: String {
        CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String ?? "bottom"
    }

    static var stageManagerIsOn: Bool {
        CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString) as? Bool ?? false
    }

    static func edgeConflict(for position: ScreenshotShelfPosition) -> String? {
        guard position.isVertical else { return nil }
        if dockSide == position.rawValue { return L10n.text("screenshotShelf.dockConflict") }
        if position == .left, stageManagerIsOn { return L10n.text("screenshotShelf.stageManagerConflict") }
        return nil
    }
}
