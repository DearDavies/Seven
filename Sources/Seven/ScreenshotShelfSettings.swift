import AppKit
import SwiftUI

struct ScreenshotShelfSettings: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    @ObservedObject var store: ScreenshotShelfStore
    let allShortcuts: [HotKeyManager]
    @State private var confirming = false
    @State private var recordingShortcut = false
    @State private var deleteFailed = false
    @State private var edgeConflict: String?
    @State private var trim: Trim?
    @State private var choosingClick: ScreenshotShelfClick?

    /// A limit or lifetime that would remove entries, waiting for the user to agree.
    private struct Trim {
        let title: String
        let apply: () -> Void
    }

    var body: some View {
        SettingsGroup {
            SettingsFeatureIntroduction(section: .shelf, text: L10n.text("screenshotShelf.explanation"),
                                        guide: SettingsFeatureIntroduction.shelfGuide)
        }
        SettingsGroup() {
            SettingsToggleRow(L10n.text("screenshotShelf.enabled"), isOn: $preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.style"), selection: $preferences.style) {
                ForEach(ScreenshotShelfStyle.allCases) { style in Text(style.title).tag(style) }
            }
            .disabled(!preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.bar"), selection: $preferences.bar,
                              explanation: L10n.text("screenshotShelf.bar.hint")) {
                ForEach(ScreenshotShelfBar.allCases) { bar in Text(bar.title).tag(bar) }
            }
            .disabled(!preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.click"), selection: clickSelection,
                              explanation: preferences.click == .paste ? L10n.text("screenshotShelf.click.pasteHint") : nil) {
                ForEach(ScreenshotShelfClick.allCases) { click in Text(click.title).tag(click) }
            }
            .disabled(!preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.position"), selection: positionSelection, explanation: edgeExplanation) {
                ForEach(ScreenshotShelfPosition.allCases) { position in Text(position.title).tag(position) }
            }
            .disabled(!preferences.isEnabled)
            SettingsShortcutRow(title: L10n.text("screenshotShelf.shortcut"), manager: preferences.shortcut,
                                allManagers: allShortcuts, isRecording: $recordingShortcut)
                .disabled(!preferences.isEnabled)
        }
        .onChange(of: preferences.activePosition, initial: true) { refreshConflict() }
        .onAppear { preferences.dropPasteWithoutPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshConflict()
            preferences.dropPasteWithoutPermission()
        }
        SettingsGroup(L10n.text("screenshotShelf.capacity")) {
            SettingsPickerRow(L10n.text("screenshotShelf.keptCount"), selection: countSelection,
                              explanation: L10n.format("screenshotShelf.storedCount", Int64(store.keptCount))) {
                ForEach(ScreenshotShelfStore.Limits.countOptions, id: \.self) { count in
                    Text(L10n.format("screenshotShelf.clipboardCount", Int64(count))).tag(count)
                }
            }
            .disabled(!preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.retention"), selection: retentionSelection,
                              explanation: L10n.text("screenshotShelf.retention.hint")) {
                ForEach(ScreenshotShelfPreferences.retentionOptions, id: \.self) { days in
                    Text(days == 0 ? L10n.text("screenshotShelf.retention.never") : L10n.format("screenshotShelf.retentionDays", Int64(days))).tag(days)
                }
            }
            // Expiry goes on while the feature is off, and clearing stays available since the shelf itself cannot open then.
            SettingsButtonRow(L10n.text("screenshotShelf.clearRow")) {
                Button(L10n.text("screenshotShelf.clear")) { confirming = true }
                    .disabled(!store.entries.contains { ScreenshotShelfFilter.all.clears($0, in: []) })
            }
            if deleteFailed { SettingsNote(text: L10n.text("screenshotShelf.deleteFailed"), multiline: true) }
        }
        .alert(L10n.text("screenshotShelf.confirmClear"), isPresented: $confirming) {
            Button(L10n.text("cancel"), role: .cancel) {}
            Button(L10n.text("screenshotShelf.clear"), role: .destructive, action: clear)
        } message: {
            Text(Self.clearSummary(store.entries))
        }
        .alert(trim?.title ?? "", isPresented: Binding(get: { trim != nil }, set: { if !$0 { trim = nil } })) {
            Button(L10n.text("cancel"), role: .cancel) { trim = nil }
            Button(L10n.text("delete"), role: .destructive) {
                trim?.apply()
                trim = nil
            }
        }
    }

    /// A conflict with the Dock or Stage Manager matters more than how the edge works, so it takes the line.
    private var edgeExplanation: String? {
        edgeConflict ?? L10n.text(preferences.activePosition == .manual ? "screenshotShelf.position.manualHint" : "screenshotShelf.position.hint")
    }

    private var positionSelection: Binding<ScreenshotShelfPosition> {
        Binding(get: { preferences.activePosition }, set: { preferences.setActivePosition($0) })
    }

    /// Shows the pick while the permission prompt is up, then whatever was saved.
    private var clickSelection: Binding<ScreenshotShelfClick> {
        Binding(get: { choosingClick ?? preferences.click }, set: { new in
            choosingClick = new
            // After the picker's menu has closed.
            DispatchQueue.main.async {
                preferences.chooseClick(new)
                choosingClick = nil
            }
        })
    }

    /// Raising a limit or lifetime applies at once; one that would remove entries asks first, saying how many.
    private func trimming<Value>(_ value: @escaping () -> Value, removes: @escaping (Value) -> Int, ask key: String,
                                 apply: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(get: value, set: { new in
            let count = removes(new)
            if count > 0 { trim = Trim(title: L10n.format(key, Int64(count)), apply: { apply(new) }) } else { apply(new) }
        })
    }

    private var countSelection: Binding<Int> {
        trimming({ preferences.retainedCount }, removes: store.entriesBeyond(countLimit:), ask: "screenshotShelf.confirmLimit") {
            preferences.retainedCount = $0
        }
    }

    private var retentionSelection: Binding<Int> {
        trimming({ preferences.retentionDays }, removes: expired(after:), ask: "screenshotShelf.confirmRetention") {
            preferences.retentionDays = $0
        }
    }

    private func expired(after days: Int) -> Int {
        ScreenshotShelfPreferences.lifetime(days: days).map { store.entriesBeyond(lifetime: $0) } ?? 0
    }

    /// What clearing a view of the shelf removes, by kind, and whether the user's groups keep something.
    static func clearSummary(_ entries: [ScreenshotShelfStore.Entry], filter: ScreenshotShelfFilter = .all,
                             groups: [ScreenshotShelfGroup] = []) -> String {
        let now = Date()
        let cleared = entries.filter { filter.clears($0, in: groups, now: now) }
        let kinds: [(String, (ScreenshotShelfStore.Entry) -> Bool)] = [
            ("screenshotShelf.screenshotCount", { $0.kind == .screenshot }), ("screenshotShelf.recordingCount", \.isRecording),
            ("screenshotShelf.clipboardItems", \.isFromClipboard)
        ]
        let counts = kinds.compactMap { key, matches in
            let count = cleared.count(where: matches)
            return count > 0 ? L10n.format(key, Int64(count)) : nil
        }
        let summary = L10n.format("screenshotShelf.clearSummary", counts.formatted(.list(type: .and).locale(L10n.locale)))
        guard entries.contains(where: { filter.includes($0, in: groups, now: now) && !filter.clears($0, in: groups, now: now) })
        else { return summary }
        return summary + "\n" + L10n.text("screenshotShelf.clearKeepsGroups")
    }

    private func refreshConflict() {
        edgeConflict = ScreenshotShelfPreferences.edgeConflict(for: preferences.activePosition)
    }

    private func clear() {
        deleteFailed = !store.clear()
        if !deleteFailed { ScreenshotDeletionSound.play() }
    }
}

/// Collecting what is copied in other apps, laid out like Quick Paste: a switch, then the apps it leaves alone.
struct ScreenshotShelfClipboardSettings: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    @State private var isBlocked = false

    var body: some View {
        SettingsGroup {
            SettingsToggleRow(L10n.text("screenshotShelf.clipboard"), isOn: $preferences.collectsClipboard,
                              explanation: L10n.text(preferences.collectsClipboard && isBlocked
                                                        ? "screenshotShelf.clipboard.blocked" : "screenshotShelf.clipboard.hint"))
                .disabled(!preferences.isEnabled)
        }
        .onChange(of: preferences.collectsClipboard, initial: true) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        SettingsGroup(L10n.text("screenshotShelf.excludedApps")) {
            SettingsApplicationList(
                bundleIDs: preferences.listedApps,
                title: L10n.text("screenshotShelf.excludedApps"),
                explanation: L10n.text("screenshotShelf.excludedApps.hint"),
                emptyMessage: L10n.text("screenshotShelf.excludedApps.empty"),
                add: { preferences.exclude($0) },
                remove: { preferences.include($0) }
            )
            .disabled(!preferences.isEnabled || !preferences.collectsClipboard)
        }
    }

    private func refresh() { isBlocked = ScreenshotShelfClipboardMonitor.accessIsBlocked() }
}
