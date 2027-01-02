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

/// What the shelf's bar holds: the full toolbar, or the compact controls with no search or groups.
enum ScreenshotShelfBar: String, CaseIterable, Identifiable {
    case full, compact

    var id: Self { self }
    var title: String { L10n.text("screenshotShelf.bar.\(rawValue)") }
}

/// What a plain click on a card does. The keyboard and the card's menu only ever copy.
enum ScreenshotShelfClick: String, CaseIterable, Identifiable {
    case copy, paste

    var id: Self { self }
    var title: String { L10n.text("screenshotShelf.click.\(rawValue)") }
}

@MainActor
final class ScreenshotShelfPreferences: ObservableObject {
    private static let enabledKey = "screenshotShelf.enabled.v1"
    private static let positionKey = "screenshotShelf.position.v1"
    private static let styleKey = "screenshotShelf.style.v1"
    private static let barKey = "screenshotShelf.bar.v1"
    private static let clickKey = "screenshotShelf.click.v1"
    private static let clotheslinePositionKey = "screenshotShelf.clotheslinePosition.v1"
    private static let clotheslineTagPositionKey = "screenshotShelf.clotheslineTagPosition.v1"
    private static let horizontalVisibleCardsKey = "screenshotShelf.horizontalVisibleCards.v1"
    private static let verticalVisibleCardsKey = "screenshotShelf.verticalVisibleCards.v1"
    private static let horizontalCardWidthKey = "screenshotShelf.horizontalCardWidth.v1"
    private static let verticalCardWidthKey = "screenshotShelf.verticalCardWidth.v1"
    private static let orderKey = "screenshotShelf.order.v1"
    static let retentionKey = "screenshotShelf.retentionDays.v1"
    static let countKey = "screenshotShelf.keptCount.v2"
    /// Version 0.21 kept screenshots by count and recordings by size. Neither carries over: the default is above any count it
    /// allowed, though recordings it kept by size may take the total past it.
    private static let screenshotCountKey = "screenshotShelf.retainedCount.v1"
    private static let recordingBytesKey = "screenshotShelf.recordingBytes.v1"
    private static let collectsClipboardKey = "screenshotShelf.collectsClipboard.v1"
    private static let excludedAppsKey = "screenshotShelf.excludedApps.v1"
    private static let allowedSensitiveAppsKey = "screenshotShelf.allowedSensitiveApps.v1"
    private let defaults: UserDefaults
    let store: ScreenshotShelfStore
    /// Opens and closes the shelf; unset until recorded. Releases from 0.19 to 0.20 saved it under this key, so it comes back.
    let shortcut: HotKeyManager
    /// Lets the app close the panel and release the shortcut when the feature is turned off.
    var enabledChanged: (Bool) -> Void = { _ in }

    /// Turning Screenshot History off stops collecting and opening it; existing entries stay until cleared or expired.
    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            store.setAcceptingWrites(isEnabled)
            if isEnabled != oldValue { enabledChanged(isEnabled) }
        }
    }

    /// Puts what the user copies in any app on the shelf; see `ScreenshotShelfClipboardMonitor`.
    @Published var collectsClipboard: Bool { didSet { defaults.set(collectsClipboard, forKey: Self.collectsClipboardKey) } }

    /// Apps whose copies are never collected, by bundle identifier. Putting something on the shelf with ⌘V is not affected.
    @Published private(set) var excludedApps: Set<String> {
        didSet { if excludedApps != oldValue { defaults.set(excludedApps.sorted(), forKey: Self.excludedAppsKey) } }
    }

    /// Password managers the user took out of the list, lowercased; see `SensitiveApplications`.
    @Published private(set) var allowedSensitiveApps: Set<String> {
        didSet { if allowedSensitiveApps != oldValue { defaults.set(allowedSensitiveApps.sorted(), forKey: Self.allowedSensitiveAppsKey) } }
    }

    /// The apps the list shows, password managers on this Mac included.
    var listedApps: Set<String> { SensitiveApplications.listed(excludedApps, allowed: allowedSensitiveApps) }

    func exclude(_ bundleIDs: [String]) {
        let valid = bundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        excludedApps.formUnion(valid)
        allowedSensitiveApps.subtract(valid.map(SensitiveApplications.key))
    }

    func include(_ bundleID: String) {
        let key = SensitiveApplications.key(bundleID)
        excludedApps = excludedApps.filter { SensitiveApplications.key($0) != key }
        if SensitiveApplications.contains(bundleID) { allowedSensitiveApps.insert(key) }
    }

    func excludes(_ bundleID: String?) -> Bool {
        SensitiveApplications.excludes(bundleID, chosen: excludedApps, allowed: allowedSensitiveApps)
    }

    @Published var style: ScreenshotShelfStyle {
        didSet {
            defaults.set(style.rawValue, forKey: Self.styleKey)
            refreshActivePosition()
            if style != oldValue { lookChanged() }
        }
    }

    /// Shared by both styles: compact trims the cards' bar and swaps the clothesline's floating bar for its hanging tag.
    @Published var bar: ScreenshotShelfBar {
        didSet {
            defaults.set(bar.rawValue, forKey: Self.barKey)
            if bar != oldValue { lookChanged() }
        }
    }

    @Published var click: ScreenshotShelfClick { didSet { defaults.set(click.rawValue, forKey: Self.clickKey) } }

    private var clickChoice = 0

    /// Pasting needs Accessibility. Without it nothing is saved until the permission is really given, however the user leaves
    /// the prompt or System Settings. `ask` takes what to do once it is.
    func chooseClick(_ new: ScreenshotShelfClick, isTrusted: Bool = SelectionReader.isAccessibilityTrusted,
                     ask: @MainActor (@escaping () -> Void) -> Void = { granted in
        AppAlert.confirmPermission(.accessibility, present: { AppAlert.runModal($0) }, authorize: nil, onGranted: granted)
    }) {
        // A later pick, or cancelling one, calls off a permission still being waited for.
        clickChoice += 1
        guard new == .paste, !isTrusted else { click = new; return }
        click = .copy
        ask { [weak self, clickChoice] in
            if self?.clickChoice == clickChoice { self?.click = .paste }
        }
    }

    /// Goes back to copying when the permission was taken away, so Settings shows what a click really does.
    func dropPasteWithoutPermission(isTrusted: Bool = SelectionReader.isAccessibilityTrusted) {
        if click == .paste, !isTrusted { click = .copy }
    }

    /// Lets the app open the shelf, so the user sees the style or bar they picked.
    var lookChanged: () -> Void = {}

    /// Where the clothesline's tag was left, as a part of the line's width; nil is its usual place at the trailing end.
    var clotheslineTagPosition: CGFloat? {
        get { (defaults.object(forKey: Self.clotheslineTagPositionKey) as? Double).flatMap { (0...1).contains($0) ? CGFloat($0) : nil } }
        set { defaults.set(newValue.map(Double.init), forKey: Self.clotheslineTagPositionKey) }
    }

    /// Preferred visible card count for the top (and manual) card bar; nil uses `Design.ScreenshotShelf.visibleCards`.
    var horizontalVisibleCards: Int? {
        get { Self.storedVisibleCards(forKey: Self.horizontalVisibleCardsKey, in: defaults) }
        set { Self.storeVisibleCards(newValue, forKey: Self.horizontalVisibleCardsKey, in: defaults) }
    }

    /// Preferred visible card count for the left and right card columns; nil uses `Design.ScreenshotShelf.visibleCards`.
    var verticalVisibleCards: Int? {
        get { Self.storedVisibleCards(forKey: Self.verticalVisibleCardsKey, in: defaults) }
        set { Self.storeVisibleCards(newValue, forKey: Self.verticalVisibleCardsKey, in: defaults) }
    }

    /// Preferred card width for the top (and manual) bar; nil uses `Design.ScreenshotShelf.cardSize.width`.
    var horizontalCardWidth: CGFloat? {
        get { Self.storedCardWidth(forKey: Self.horizontalCardWidthKey, in: defaults) }
        set { Self.storeCardWidth(newValue, forKey: Self.horizontalCardWidthKey, in: defaults) }
    }

    /// Preferred card width for the left and right columns; nil uses `Design.ScreenshotShelf.cardSize.width`.
    var verticalCardWidth: CGFloat? {
        get { Self.storedCardWidth(forKey: Self.verticalCardWidthKey, in: defaults) }
        set { Self.storeCardWidth(newValue, forKey: Self.verticalCardWidthKey, in: defaults) }
    }

    private static func storedVisibleCards(forKey key: String, in defaults: UserDefaults) -> Int? {
        guard let value = defaults.object(forKey: key) as? Int, value >= 1 else { return nil }
        return value
    }

    private static func storeVisibleCards(_ value: Int?, forKey key: String, in defaults: UserDefaults) {
        if let value, value >= 1 { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private static func storedCardWidth(forKey key: String, in defaults: UserDefaults) -> CGFloat? {
        guard let value = defaults.object(forKey: key) as? Double, value.isFinite, value > 0 else { return nil }
        return ScreenshotShelfGeometry.cardSize(forWidth: CGFloat(value)).width
    }

    private static func storeCardWidth(_ value: CGFloat?, forKey key: String, in defaults: UserDefaults) {
        if let value, value.isFinite, value > 0 {
            let clamped = ScreenshotShelfGeometry.cardSize(forWidth: value).width
            defaults.set(Double(clamped), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Entries as last arranged by hand, in either style; see `ScreenshotShelfPanel.arrange`.
    var order: [UUID] {
        get { (defaults.stringArray(forKey: Self.orderKey) ?? []).compactMap(UUID.init) }
        set { defaults.set(newValue.map(\.uuidString), forKey: Self.orderKey) }
    }

    /// Days offered before entries are deleted by themselves; 0 keeps them.
    static let retentionOptions = [0, 1, 7, 30, 90]

    @Published var retentionDays: Int {
        didSet {
            defaults.set(retentionDays, forKey: Self.retentionKey)
            applyRetention()
        }
    }

    static func lifetime(days: Int) -> TimeInterval? { days > 0 ? TimeInterval(days) * 24 * 60 * 60 : nil }

    /// Applies while the shelf is off too: what was meant to go after a while must not outstay it.
    private func applyRetention() { store.setLifetime(Self.lifetime(days: retentionDays)) }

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

    /// How many entries the shelf keeps outside the user's groups; lowering it removes the oldest at once.
    @Published var retainedCount: Int {
        didSet {
            defaults.set(retainedCount, forKey: Self.countKey)
            store.setCountLimit(retainedCount)
        }
    }

    init(store: ScreenshotShelfStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        shortcut = HotKeyManager(defaults: defaults, storageKey: "screenshotShelf.hotKey.v1", identifierID: 21,
                                 actionLabel: "暂存架", allowsUnset: true)
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        position = defaults.string(forKey: Self.positionKey).flatMap(ScreenshotShelfPosition.init) ?? .top
        style = defaults.string(forKey: Self.styleKey).flatMap(ScreenshotShelfStyle.init) ?? .cards
        bar = defaults.string(forKey: Self.barKey).flatMap(ScreenshotShelfBar.init) ?? .full
        click = defaults.string(forKey: Self.clickKey).flatMap(ScreenshotShelfClick.init) ?? .copy
        collectsClipboard = defaults.bool(forKey: Self.collectsClipboardKey)
        excludedApps = Set(defaults.stringArray(forKey: Self.excludedAppsKey) ?? [])
        allowedSensitiveApps = Set(defaults.stringArray(forKey: Self.allowedSensitiveAppsKey) ?? [])
        let count = Self.storedCount(defaults)
        retainedCount = count ?? ScreenshotShelfStore.Limits.defaultCount
        retentionDays = Self.storedRetentionDays(defaults)
        refreshActivePosition()
        store.setAcceptingWrites(isEnabled)
        // Only a saved choice overrides the store's own limit, so a store built with a custom limit keeps it.
        if let count { store.setCountLimit(count) }
        for key in [Self.screenshotCountKey, Self.recordingBytesKey] { defaults.removeObject(forKey: key) }
        applyRetention()
    }

    static func storedRetentionDays(_ defaults: UserDefaults) -> Int {
        (defaults.object(forKey: retentionKey) as? Int).flatMap { retentionOptions.contains($0) ? $0 : nil } ?? 0
    }

    /// The saved limits, for building the store: it trims while loading, before these preferences exist.
    static func storedLimits(_ defaults: UserDefaults = .standard) -> ScreenshotShelfStore.Limits {
        var limits = ScreenshotShelfStore.Limits()
        if let count = storedCount(defaults) { limits.count = count }
        return limits
    }

    /// The saved count, while it is still one of the choices.
    private static func storedCount(_ defaults: UserDefaults) -> Int? {
        (defaults.object(forKey: countKey) as? Int).flatMap { ScreenshotShelfStore.Limits.countOptions.contains($0) ? $0 : nil }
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
