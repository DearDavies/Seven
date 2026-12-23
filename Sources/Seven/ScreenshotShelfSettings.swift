import AppKit
import SwiftUI

struct ScreenshotShelfSettings: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    @ObservedObject var store: ScreenshotShelfStore
    @State private var confirming = false
    @State private var deleteFailed = false
    @State private var edgeConflict: String?
    @State private var clipboardIsBlocked = false
    @State private var trim: Trim?

    /// A limit or lifetime that would remove entries, waiting for the user to agree.
    private struct Trim {
        let title: String
        let apply: () -> Void
    }

    var body: some View {
        SettingsGroup() {
            SettingsToggleRow(L10n.text("screenshotShelf.enabled"), isOn: $preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.style"), selection: $preferences.style) {
                ForEach(ScreenshotShelfStyle.allCases) { style in Text(style.title).tag(style) }
            }
            .disabled(!preferences.isEnabled)
            SettingsPickerRow(L10n.text("screenshotShelf.position"), selection: positionSelection, explanation: edgeExplanation) {
                ForEach(ScreenshotShelfPosition.allCases) { position in Text(position.title).tag(position) }
            }
            .disabled(!preferences.isEnabled)
            SettingsToggleRow(L10n.text("screenshotShelf.clipboard"), isOn: $preferences.collectsClipboard,
                              explanation: L10n.text(preferences.collectsClipboard && clipboardIsBlocked
                                                        ? "screenshotShelf.clipboard.blocked" : "screenshotShelf.clipboard.hint"))
                .disabled(!preferences.isEnabled)
            SettingsExcludedAppsRow(bundleIDs: preferences.excludedApps, title: L10n.text("screenshotShelf.excludedApps")) {
                SettingsExcludedAppsPicker(
                    bundleIDs: preferences.excludedApps,
                    title: L10n.text("screenshotShelf.excludedApps"),
                    explanation: L10n.text("screenshotShelf.excludedApps.hint"),
                    emptyMessage: L10n.text("screenshotShelf.excludedApps.empty"),
                    add: { preferences.exclude($0) },
                    remove: { preferences.include($0) }
                )
            }
            .disabled(!preferences.isEnabled || !preferences.collectsClipboard)
        }
        .onChange(of: preferences.activePosition, initial: true) { refreshConflict() }
        .onChange(of: preferences.collectsClipboard) { refreshConflict() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshConflict() }
        SettingsGroup(L10n.text("screenshotShelf.capacity")) {
            Group {
                SettingsPickerRow(L10n.text("screenshotShelf.limit"), selection: countSelection,
                                  explanation: L10n.format("screenshotShelf.storedCount", Int64(store.screenshotCount))) {
                    ForEach(ScreenshotShelfStore.Limits.countOptions, id: \.self) { count in
                        Text(L10n.format("screenshotShelf.count", Int64(count))).tag(count)
                    }
                }
                SettingsPickerRow(L10n.text("screenshotShelf.clipboardLimit"), selection: clipboardSelection,
                                  explanation: L10n.text("screenshotShelf.clipboardLimit.hint")) {
                    ForEach(ScreenshotShelfStore.Limits.countOptions, id: \.self) { count in
                        Text(L10n.format("screenshotShelf.clipboardCount", Int64(count))).tag(count)
                    }
                }
                SettingsPickerRow(L10n.text("screenshotShelf.recordingLimit"), selection: recordingSelection,
                                  explanation: L10n.format("screenshotShelf.recordingUsage", Self.byteText(store.recordingBytes))) {
                    ForEach(ScreenshotShelfStore.Limits.recordingByteOptions, id: \.self) { bytes in
                        Text(Self.byteText(bytes)).tag(bytes)
                    }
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
                    .disabled(!store.entries.contains(where: ScreenshotShelfFilter.all.clears))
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
        edgeConflict ?? (preferences.activePosition == .manual ? nil : L10n.text("screenshotShelf.position.hint"))
    }

    private var positionSelection: Binding<ScreenshotShelfPosition> {
        Binding(get: { preferences.activePosition }, set: { preferences.setActivePosition($0) })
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

    private var clipboardSelection: Binding<Int> {
        trimming({ preferences.clipboardCount }, removes: store.entriesBeyond(clipboardLimit:), ask: "screenshotShelf.confirmClipboardLimit") {
            preferences.clipboardCount = $0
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

    private var recordingSelection: Binding<Int64> {
        trimming({ preferences.recordingByteLimit }, removes: store.recordingsBeyond(byteLimit:), ask: "screenshotShelf.confirmRecordingLimit") {
            preferences.recordingByteLimit = $0
        }
    }

    /// Sizes in binary units, so the 1, 2, 5 and 10 GB choices read as whole numbers.
    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// What clearing a view of the shelf removes, by kind, and whether the user's groups keep something.
    static func clearSummary(_ entries: [ScreenshotShelfStore.Entry], filter: ScreenshotShelfFilter = .all) -> String {
        let cleared = entries.filter(filter.clears)
        let kinds: [(String, (ScreenshotShelfStore.Entry) -> Bool)] = [
            ("screenshotShelf.screenshotCount", { $0.kind == .screenshot }), ("screenshotShelf.recordingCount", \.isRecording),
            ("screenshotShelf.clipboardItems", \.isFromClipboard)
        ]
        let counts = kinds.compactMap { key, matches in
            let count = cleared.count(where: matches)
            return count > 0 ? L10n.format(key, Int64(count)) : nil
        }
        let summary = L10n.format("screenshotShelf.clearSummary", counts.formatted(.list(type: .and).locale(L10n.locale)))
        guard entries.contains(where: { filter.includes($0) && !filter.clears($0) }) else { return summary }
        return summary + "\n" + L10n.text("screenshotShelf.clearKeepsGroups")
    }

    private func refreshConflict() {
        edgeConflict = ScreenshotShelfPreferences.edgeConflict(for: preferences.activePosition)
        clipboardIsBlocked = ScreenshotShelfClipboardMonitor.accessIsBlocked()
    }

    private func clear() {
        deleteFailed = !store.clear()
        if !deleteFailed { ScreenshotDeletionSound.play() }
    }
}
