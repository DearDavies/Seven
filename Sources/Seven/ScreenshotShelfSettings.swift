import AppKit
import SwiftUI

struct ScreenshotShelfSettings: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    @ObservedObject var store: ScreenshotShelfStore
    @State private var confirming = false
    @State private var deleteFailed = false
    @State private var edgeConflict: String?
    @State private var pendingCount: Int?

    var body: some View {
        SettingsGroup(L10n.text("screenshotShelf.title")) {
            SettingsToggleRow(L10n.text("screenshotShelf.enabled"), isOn: $preferences.isEnabled)
            Group {
                SettingsPickerRow(L10n.text("screenshotShelf.position"), selection: $preferences.position, explanation: edgeExplanation) {
                    ForEach(ScreenshotShelfPosition.allCases) { position in Text(position.title).tag(position) }
                }
                SettingsPickerRow(L10n.text("screenshotShelf.limit"), selection: countSelection) {
                    ForEach(ScreenshotShelfStore.Limits.countOptions, id: \.self) { count in
                        Text(L10n.format("screenshotShelf.count", Int64(count))).tag(count)
                    }
                }
            }
            .disabled(!preferences.isEnabled)
            // Clearing stays available while the feature is off, since the shelf itself cannot open then.
            SettingsButtonRow(L10n.text("screenshotShelf.clearRow")) {
                Button(L10n.text("screenshotShelf.clear")) { confirming = true }
                    .disabled(store.entries.isEmpty)
            }
            if deleteFailed { SettingsNote(text: L10n.text("screenshotShelf.deleteFailed"), multiline: true) }
        }
        .onChange(of: preferences.position, initial: true) { refreshConflict() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshConflict() }
        .alert(L10n.text("screenshotShelf.confirmClear"), isPresented: $confirming) {
            Button(L10n.text("cancel"), role: .cancel) {}
            Button(L10n.text("screenshotShelf.clear"), role: .destructive, action: clear)
        }
        .alert(L10n.format("screenshotShelf.confirmLimit", Int64(pendingRemovals)), isPresented: confirmingCount) {
            Button(L10n.text("cancel"), role: .cancel) { pendingCount = nil }
            Button(L10n.text("delete"), role: .destructive) {
                if let pendingCount { preferences.retainedCount = pendingCount }
                pendingCount = nil
            }
        }
    }

    /// A conflict with the Dock or Stage Manager matters more than how the edge works, so it takes the line.
    private var edgeExplanation: String? {
        edgeConflict ?? (preferences.position == .manual ? nil : L10n.text("screenshotShelf.position.hint"))
    }

    /// Raising the limit applies at once; a limit that would remove screenshots asks first.
    private var countSelection: Binding<Int> {
        Binding(get: { preferences.retainedCount }, set: { count in
            if store.entriesBeyond(countLimit: count) > 0 { pendingCount = count } else { preferences.retainedCount = count }
        })
    }

    private var pendingRemovals: Int { pendingCount.map { store.entriesBeyond(countLimit: $0) } ?? 0 }

    private var confirmingCount: Binding<Bool> {
        Binding(get: { pendingCount != nil }, set: { if !$0 { pendingCount = nil } })
    }

    private func refreshConflict() {
        edgeConflict = ScreenshotShelfPreferences.edgeConflict(for: preferences.position)
    }

    private func clear() {
        deleteFailed = !store.clear()
    }
}

/// The Open Screenshot History shortcut, listed with the other screenshot shortcuts and dimmed while the feature is off.
struct ScreenshotShelfShortcutRow: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    let manager: HotKeyManager
    let allManagers: [HotKeyManager]
    @State private var recording = false

    var body: some View {
        SettingsShortcutRow(title: L10n.text("screenshotShelf.shortcut"), manager: manager, allManagers: allManagers,
                            isRecording: $recording)
            .disabled(!preferences.isEnabled)
    }
}
