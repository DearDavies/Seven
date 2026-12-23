import AppKit
import Combine
import Foundation

enum SelectionBubbleTriggerMode: String, CaseIterable, Identifiable, Sendable {
    case click
    case hover

    var id: String { rawValue }

    var title: String {
        switch self {
        case .click: return L10n.text("selectionBubble.trigger.click")
        case .hover: return L10n.text("selectionBubble.trigger.hover")
        }
    }
}

@MainActor
final class SelectionBubblePreferences: ObservableObject {
    static let enabledKey = "selectionBubble.enabled.v1"
    static let triggerModeKey = "selectionBubble.triggerMode.v1"
    static let clipboardFallbackKey = "selectionBubble.clipboardFallback.v1"
    static let excludedBundleIDsKey = "selectionBubble.excludedBundleIDs.v1"
    static let allowedSensitiveAppsKey = "selectionBubble.allowedSensitiveApps.v1"

    private let defaults: UserDefaults

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
        }
    }

    @Published var triggerMode: SelectionBubbleTriggerMode {
        didSet {
            guard triggerMode != oldValue else { return }
            defaults.set(triggerMode.rawValue, forKey: Self.triggerModeKey)
        }
    }

    @Published var allowsClipboardFallback: Bool {
        didSet {
            guard allowsClipboardFallback != oldValue else { return }
            defaults.set(allowsClipboardFallback, forKey: Self.clipboardFallbackKey)
        }
    }

    @Published private(set) var excludedBundleIDs: Set<String> {
        didSet {
            guard excludedBundleIDs != oldValue else { return }
            defaults.set(excludedBundleIDs.sorted(), forKey: Self.excludedBundleIDsKey)
        }
    }

    /// Password managers the user took out of the list, lowercased; see `SensitiveApplications`.
    @Published private(set) var allowedSensitiveApps: Set<String> {
        didSet {
            guard allowedSensitiveApps != oldValue else { return }
            defaults.set(allowedSensitiveApps.sorted(), forKey: Self.allowedSensitiveAppsKey)
        }
    }

    /// The apps the list shows, password managers on this Mac included.
    var listedBundleIDs: Set<String> { SensitiveApplications.listed(excludedBundleIDs, allowed: allowedSensitiveApps) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        allowedSensitiveApps = Set(defaults.stringArray(forKey: Self.allowedSensitiveAppsKey) ?? [])
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? false
        triggerMode = defaults.string(forKey: Self.triggerModeKey)
            .flatMap(SelectionBubbleTriggerMode.init(rawValue:)) ?? .click
        allowsClipboardFallback = defaults.object(forKey: Self.clipboardFallbackKey) as? Bool ?? false
        excludedBundleIDs = Set(defaults.stringArray(forKey: Self.excludedBundleIDsKey) ?? [])
    }

    func setExcluded(_ excluded: Bool, bundleID: String) {
        let normalized = Self.normalizedBundleID(bundleID)
        guard !normalized.isEmpty else { return }
        var updated = excludedBundleIDs
        let key = SensitiveApplications.key(normalized)
        if excluded {
            updated.insert(normalized)
            allowedSensitiveApps.remove(key)
        } else {
            updated = updated.filter { SensitiveApplications.key($0) != key }
            if SensitiveApplications.contains(normalized) { allowedSensitiveApps.insert(key) }
        }
        excludedBundleIDs = updated
    }

    func exclude(_ bundleIDs: [String]) {
        let valid = bundleIDs.map(Self.normalizedBundleID).filter { !$0.isEmpty }
        guard !valid.isEmpty else { return }
        excludedBundleIDs.formUnion(valid)
        allowedSensitiveApps.subtract(valid.map(SensitiveApplications.key))
    }

    func isExcluded(_ bundleID: String?) -> Bool {
        SensitiveApplications.excludes(bundleID.map(Self.normalizedBundleID), chosen: excludedBundleIDs, allowed: allowedSensitiveApps)
    }

    private static func normalizedBundleID(_ bundleID: String) -> String {
        bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Pure, testable decision rules for floating selection badge triggers, filtering, fallback planning, and placement.
enum SelectionBubblePolicy {
    static let minimumDragDistance: CGFloat = 6
    static let maximumSelectionCharacters = 4_000
    static let windowGeometryTolerance: CGFloat = 2

    private static let ignoredChromeRoles: Set<String> = [
        kAXButtonRole, kAXScrollBarRole, kAXValueIndicatorRole, kAXSliderRole, kAXSplitterRole,
        kAXMenuBarRole, kAXMenuBarItemRole, kAXMenuItemRole, kAXMenuRole, kAXPopUpButtonRole,
        kAXToolbarRole, kAXTabGroupRole, kAXRadioButtonRole, kAXCheckBoxRole, kAXDisclosureTriangleRole,
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
        kAXIncrementorRole, kAXColorWellRole, "AXDockItem"
    ]

    private static let textElementRoles: Set<String> = [
        kAXTextAreaRole, kAXTextFieldRole, kAXStaticTextRole
    ]

    private static let screenMirrorOrOverlayBundleIDs: Set<String> = [
        "com.apple.screencontinuity",
        "com.catchingnow.andfiles.fusionhost",
        "com.catchingnow.andfiles.phonescreenhost",
        "com.electron.lark.helper"
    ]

    private static let clipboardFallbackExcludedBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.systempreferences", "com.apple.dock",
        "com.apple.launchpad.launcher", "com.apple.exposelauncher",
        "com.figma.desktop", "com.bohemiancoding.sketch3",
        "com.adobe.photoshop", "com.adobe.illustrator",
        "com.adobe.aftereffects", "com.adobe.premierepro",
        "com.apple.finalcut", "com.apple.logic10",
        "org.blenderfoundation.blender", "com.pixelmatorteam.pixelmator.x"
    ]

    private static let terminalAndEditorBundleIDs: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.warp-stable", "dev.warp.warp-preview", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "org.alacritty", "co.zeit.hyper", "org.tabby",
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf", "dev.zed.zed", "com.sublimetext.4", "com.sublimetext.3",
        "com.apple.dt.xcode", "com.panic.nova", "com.barebones.bbedit"
    ]

    private static let terminalAndEditorBundlePrefixes: [String] = [
        "com.jetbrains."
    ]

    /// Electron Monaco editors focus a hidden proxy AXTextArea that reports a zero-length selection range even when text is visibly highlighted.
    private static let unreliableCaretTextAreaBundleIDs: Set<String> = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
        "com.trae.app", "com.bytedance.trae", "com.google.antigravity"
    ]

    static func isIgnoredChromeRole(_ role: String?) -> Bool {
        guard let role, !role.isEmpty else { return false }
        return ignoredChromeRoles.contains(role)
    }

    static func hasUnreliableCaretTextArea(bundleID: String?) -> Bool {
        guard let lower = normalizedLower(bundleID) else { return false }
        return unreliableCaretTextAreaBundleIDs.contains(lower)
    }

    /// Hosts where the icon never shows: mirrored screens and overlays. Password managers are left to the user's list.
    static func isBlockedHostBundleID(_ bundleID: String?) -> Bool {
        guard let lower = normalizedLower(bundleID) else { return false }
        return screenMirrorOrOverlayBundleIDs.contains(lower)
    }

    static func isTerminalOrEditorBundleID(_ bundleID: String?) -> Bool {
        guard let lower = normalizedLower(bundleID) else { return false }
        if terminalAndEditorBundleIDs.contains(lower) { return true }
        return terminalAndEditorBundlePrefixes.contains { lower.hasPrefix($0) }
    }

    /// Terminal and editor TUIs (such as tmux or vim) require holding Option while drag-selecting text.
    static func allowsOptionSelectionDrag(forBundleID bundleID: String?) -> Bool {
        isTerminalOrEditorBundleID(bundleID)
    }

    static func blockedModifiers(forBundleID bundleID: String?) -> NSEvent.ModifierFlags {
        allowsOptionSelectionDrag(forBundleID: bundleID) ? [.command, .control] : [.command, .control, .option]
    }

    static func shouldInspect(
        dragDistance: CGFloat,
        duration: TimeInterval,
        clickCount: Int,
        modifiers: NSEvent.ModifierFlags,
        bundleID: String?
    ) -> Bool {
        guard modifiers.intersection(blockedModifiers(forBundleID: bundleID)).isEmpty else { return false }
        if clickCount == 2 || clickCount == 3 {
            return duration >= 0 && duration <= 1.2
        }
        if clickCount == 1 && modifiers.contains(.shift) {
            return duration >= 0 && duration <= 1.2
        }
        return dragDistance >= minimumDragDistance && duration >= 0.03 && duration <= 8.0
    }

    static func didWindowGeometryChange(before: CGRect?, after: CGRect?) -> Bool {
        guard let before, let after else { return false }
        return abs(before.minX - after.minX) > windowGeometryTolerance
            || abs(before.minY - after.minY) > windowGeometryTolerance
            || abs(before.width - after.width) > windowGeometryTolerance
            || abs(before.height - after.height) > windowGeometryTolerance
    }

    static func selectionChanged(current: SelectedText, prior: SelectedText) -> Bool {
        if current.text != prior.text { return true }
        if let currentBounds = current.appKitBounds, let priorBounds = prior.appKitBounds {
            return currentBounds != priorBounds
        }
        return false
    }

    static func allowsClipboardFallback(forBundleID bundleID: String?) -> Bool {
        guard let lower = normalizedLower(bundleID) else { return false }
        // Never a synthetic copy in a password manager, even one the user took out of the list.
        guard !isBlockedHostBundleID(lower), !SensitiveApplications.contains(lower),
              !clipboardFallbackExcludedBundleIDs.contains(lower) else { return false }
        return true
    }

    /// Synthetic Command-C only sets the Command flag without pressing a physical key; remote desktop and VM clients
    /// forward the bare character `c`. Restrict synthetic keystrokes to native text roles or known terminals/editors.
    static func allowsSyntheticCopyKey(bundleID: String?, targetRole: String?) -> Bool {
        if isTerminalOrEditorBundleID(bundleID) { return true }
        guard let targetRole else { return false }
        return textElementRoles.contains(targetRole)
    }

    static func clipboardCommandPlan(
        menu: SelectionReader.CopyMenuState,
        allowsKeystroke: Bool
    ) -> SelectionReader.CopyCommandPlan {
        switch menu {
        case .disabled:
            return .skip
        case .enabled:
            return allowsKeystroke ? .menuPressThenKey : .menuPress
        case .unknown:
            return allowsKeystroke ? .keyOnly : .skip
        }
    }

    /// Rejects blank text, overly long blocks, and selections without any letter (pure numbers or symbols).
    static func isValidSelectionText(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= maximumSelectionCharacters else { return false }
        return trimmed.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    /// Places the badge slightly above-right of the pointer in AppKit coordinates, flipping when near screen edges.
    static func placementFrame(
        near pointer: NSPoint,
        within visibleFrame: NSRect,
        bubbleSize: NSSize = NSSize(width: Design.SelectionBubble.size, height: Design.SelectionBubble.size),
        margin: CGFloat = Design.SelectionBubble.screenMargin
    ) -> NSRect {
        let offsetX = Design.SelectionBubble.pointerOffsetX
        let offsetYAbove = Design.SelectionBubble.pointerOffsetYAbove
        let offsetYBelow = Design.SelectionBubble.pointerOffsetYBelow

        var x = pointer.x + offsetX
        var y = pointer.y + offsetYAbove
        if y + bubbleSize.height > visibleFrame.maxY - margin {
            y = pointer.y - offsetYBelow - bubbleSize.height
        }
        if x + bubbleSize.width > visibleFrame.maxX - margin {
            x = pointer.x - offsetX - bubbleSize.width
        }

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - bubbleSize.width)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - bubbleSize.height)

        return NSRect(
            x: min(max(minX, x), maxX).rounded(),
            y: min(max(minY, y), maxY).rounded(),
            width: bubbleSize.width,
            height: bubbleSize.height
        )
    }

    private static func normalizedLower(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.lowercased()
    }
}
