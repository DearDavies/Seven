import AppKit
import SwiftUI

struct ScreenshotShelfSettings: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    @ObservedObject var store: ScreenshotShelfStore
    @ObservedObject var shortcut: HotKeyManager
    let allManagers: [HotKeyManager]
    @State private var recording = false
    @State private var confirming = false
    @State private var deleteFailed = false
    @State private var edgeConflict: String?

    var body: some View {
        SettingsGroup(L10n.text("screenshotShelf.title")) {
            SettingsToggleRow(L10n.text("screenshotShelf.collect"), isOn: $preferences.collects)
            SettingsPickerRow(L10n.text("screenshotShelf.position"), selection: $preferences.position, explanation: edgeConflict) {
                ForEach(ScreenshotShelfPosition.allCases) { position in Text(position.title).tag(position) }
            }
            SettingsButtonRow(storageSummary) {
                Button(L10n.text("screenshotShelf.clear")) { confirming = true }
                    .disabled(store.entries.isEmpty)
            }
            SettingsShortcutRow(title: L10n.text("screenshotShelf.shortcut"),
                                manager: shortcut, allManagers: allManagers, isRecording: $recording)
            if deleteFailed { SettingsNote(text: L10n.text("screenshotShelf.deleteFailed"), multiline: true) }
        }
        .onChange(of: preferences.position, initial: true) { refreshConflict() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshConflict() }
        .alert(L10n.text("screenshotShelf.confirmClear"), isPresented: $confirming) {
            Button(L10n.text("cancel"), role: .cancel) {}
            Button(L10n.text("screenshotShelf.clear"), role: .destructive, action: clear)
        }
    }

    private var storageSummary: String {
        let megabytes = Double(store.totalBytes) / 1_000_000
        let bytes = megabytes.formatted(.number.precision(.fractionLength(0...2)).locale(L10n.locale))
        return L10n.format("screenshotShelf.storage", Int64(store.entries.count), bytes)
    }

    private func refreshConflict() {
        edgeConflict = ScreenshotShelfPreferences.edgeConflict(for: preferences.position)
    }

    private func clear() {
        deleteFailed = !store.clear()
    }
}
