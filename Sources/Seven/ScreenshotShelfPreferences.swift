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

/// How the shelf shows its entries. Both styles share one set of entries, limits and actions.
enum ScreenshotShelfStyle: String, CaseIterable, Identifiable {
    case cards, clothesline

    var id: Self { self }
    var title: String { L10n.text("screenshotShelf.style.\(rawValue)") }
}

@MainActor
final class ScreenshotShelfPreferences: ObservableObject {
    private static let enabledKey = "screenshotShelf.enabled.v1"
    private static let positionKey = "screenshotShelf.position.v1"
    private static let styleKey = "screenshotShelf.style.v1"
    private static let clotheslinePositionKey = "screenshotShelf.clotheslinePosition.v1"
    private static let clotheslineTagPositionKey = "screenshotShelf.clotheslineTagPosition.v1"
    private static let clotheslineOrderKey = "screenshotShelf.clotheslineOrder.v1"
    private static let retentionKey = "screenshotShelf.retentionDays.v1"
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
            applyRetention()
            if isEnabled != oldValue { enabledChanged(isEnabled) }
        }
    }

    @Published var style: ScreenshotShelfStyle {
        didSet {
            defaults.set(style.rawValue, forKey: Self.styleKey)
            refreshActivePosition()
        }
    }

    /// Where the clothesline's tag was left, as a part of the line's width; nil is its usual place at the trailing end.
    var clotheslineTagPosition: CGFloat? {
        get { (defaults.object(forKey: Self.clotheslineTagPositionKey) as? Double).flatMap { (0...1).contains($0) ? CGFloat($0) : nil } }
        set { defaults.set(newValue.map(Double.init), forKey: Self.clotheslineTagPositionKey) }
    }

    /// The clothesline's cards as last arranged by hand; see `ScreenshotShelfPanel.arrange`.
    var clotheslineOrder: [UUID] {
        get { (defaults.stringArray(forKey: Self.clotheslineOrderKey) ?? []).compactMap(UUID.init) }
        set { defaults.set(newValue.map(\.uuidString), forKey: Self.clotheslineOrderKey) }
    }

    /// Days offered before entries are deleted by themselves; 0 keeps them.
    static let retentionOptions = [0, 1, 7, 30]

    @Published var retentionDays: Int {
        didSet {
            defaults.set(retentionDays, forKey: Self.retentionKey)
            applyRetention()
        }
    }

    static func lifetime(days: Int) -> TimeInterval? { days > 0 ? TimeInterval(days) * 24 * 60 * 60 : nil }

    /// While the shelf is off nothing is deleted: turning it off promises to leave its entries alone.
    private func applyRetention() { store.setLifetime(isEnabled ? Self.lifetime(days: retentionDays) : nil) }

    /// The edge chosen for the standard cards; it stays as it is while the clothesline is in use.
    @Published var position: ScreenshotShelfPosition {
        didSet {
            defaults.set(position.rawValue, forKey: Self.positionKey)
            refreshActivePosition()
        }
    }

    /// The edge the current style opens from.
    @Published private(set) var activePosition: ScreenshotShelfPosition = .top

    /// The edge that opens the clothesline, which hangs at the top whichever it is. Until chosen, it is the top, or none
    /// when the cards open from none.
    private var clotheslinePosition: ScreenshotShelfPosition {
        defaults.string(forKey: Self.clotheslinePositionKey).flatMap(ScreenshotShelfPosition.init) ?? (position == .manual ? .manual : .top)
    }

    /// Changes the edge for the current style only.
    func setActivePosition(_ newPosition: ScreenshotShelfPosition) {
        switch style {
        case .cards: position = newPosition
        case .clothesline:
            defaults.set(newPosition.rawValue, forKey: Self.clotheslinePositionKey)
            refreshActivePosition()
        }
    }

    private func refreshActivePosition() {
        let next: ScreenshotShelfPosition = switch style {
        case .cards: position
        case .clothesline: clotheslinePosition
        }
        if next != activePosition { activePosition = next }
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
        style = defaults.string(forKey: Self.styleKey).flatMap(ScreenshotShelfStyle.init) ?? .cards
        let count = Self.storedCount(defaults)
        retainedCount = count ?? ScreenshotShelfStore.Limits.defaultCount
        let bytes = Self.storedRecordingBytes(defaults)
        recordingByteLimit = bytes ?? ScreenshotShelfStore.Limits.defaultRecordingBytes
        retentionDays = (defaults.object(forKey: Self.retentionKey) as? Int).flatMap { Self.retentionOptions.contains($0) ? $0 : nil } ?? 0
        refreshActivePosition()
        store.setAcceptingWrites(isEnabled)
        // Only a saved choice overrides the store's own limits, so a store built with custom limits keeps them.
        if let count { store.setCountLimit(count) }
        if let bytes { store.setRecordingByteLimit(bytes) }
        applyRetention()
    }

    /// The saved limits, for building the store: it trims while loading, before these preferences exist.
    static func storedLimits(_ defaults: UserDefaults = .standard) -> ScreenshotShelfStore.Limits {
        var limits = ScreenshotShelfStore.Limits()
        if let count = storedCount(defaults) { limits.count = count }
        if let bytes = storedRecordingBytes(defaults) { limits.recordingBytes = bytes }
        return limits
    }

    private static func storedCount(_ defaults: UserDefaults) -> Int? {
        (defaults.object(forKey: countKey) as? Int).flatMap { ScreenshotShelfStore.Limits.countOptions.contains($0) ? $0 : nil }
    }

    private static func storedRecordingBytes(_ defaults: UserDefaults) -> Int64? {
        let bytes = (defaults.object(forKey: recordingBytesKey) as? NSNumber)?.int64Value
        return bytes.flatMap { ScreenshotShelfStore.Limits.recordingByteOptions.contains($0) ? $0 : nil }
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
