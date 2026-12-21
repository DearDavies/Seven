import AppKit
import SwiftUI

struct ScreenshotShelfSettings: View {
    @ObservedObject var preferences: ScreenshotShelfPreferences
    @ObservedObject var store: ScreenshotShelfStore
    @State private var confirming = false
    @State private var deleteFailed = false
    @State private var edgeConflict: String?
    @State private var pendingCount: Int?
    @State private var pendingRecordingBytes: Int64?
    @State private var pendingRetention: Int?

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
        }
        .onChange(of: preferences.activePosition, initial: true) { refreshConflict() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshConflict() }
        SettingsGroup(L10n.text("screenshotShelf.capacity")) {
            Group {
                SettingsPickerRow(L10n.text("screenshotShelf.limit"), selection: countSelection,
                                  explanation: L10n.format("screenshotShelf.storedCount", Int64(store.screenshotCount))) {
                    ForEach(ScreenshotShelfStore.Limits.countOptions, id: \.self) { count in
                        Text(L10n.format("screenshotShelf.count", Int64(count))).tag(count)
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
            .disabled(!preferences.isEnabled)
            // Clearing stays available while the feature is off, since the shelf itself cannot open then.
            SettingsButtonRow(L10n.text("screenshotShelf.clearRow")) {
                Button(L10n.text("screenshotShelf.clear")) { confirming = true }
                    .disabled(store.entries.isEmpty)
            }
            if deleteFailed { SettingsNote(text: L10n.text("screenshotShelf.deleteFailed"), multiline: true) }
        }
        .alert(L10n.text("screenshotShelf.confirmClear"), isPresented: $confirming) {
            Button(L10n.text("cancel"), role: .cancel) {}
            Button(L10n.text("screenshotShelf.clear"), role: .destructive, action: clear)
        } message: {
            Text(Self.clearSummary(store))
        }
        .alert(L10n.format("screenshotShelf.confirmRecordingLimit", Int64(pendingRecordingRemovals)), isPresented: confirmingRecordingBytes) {
            Button(L10n.text("cancel"), role: .cancel) { pendingRecordingBytes = nil }
            Button(L10n.text("delete"), role: .destructive) {
                if let pendingRecordingBytes { preferences.recordingByteLimit = pendingRecordingBytes }
                pendingRecordingBytes = nil
            }
        }
        .alert(L10n.format("screenshotShelf.confirmRetention", Int64(pendingRetention.map(expired(after:)) ?? 0)), isPresented: confirmingRetention) {
            Button(L10n.text("cancel"), role: .cancel) { pendingRetention = nil }
            Button(L10n.text("delete"), role: .destructive) {
                if let pendingRetention { preferences.retentionDays = pendingRetention }
                pendingRetention = nil
            }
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
        edgeConflict ?? (preferences.activePosition == .manual ? nil : L10n.text("screenshotShelf.position.hint"))
    }

    private var positionSelection: Binding<ScreenshotShelfPosition> {
        Binding(get: { preferences.activePosition }, set: { preferences.setActivePosition($0) })
    }

    /// Raising the limit applies at once; a limit that would remove screenshots asks first.
    private var countSelection: Binding<Int> {
        Binding(get: { preferences.retainedCount }, set: { count in
            if store.entriesBeyond(countLimit: count) > 0 { pendingCount = count } else { preferences.retainedCount = count }
        })
    }

    /// A lifetime that would remove entries right away asks first.
    private var retentionSelection: Binding<Int> {
        Binding(get: { preferences.retentionDays }, set: { days in
            if expired(after: days) > 0 { pendingRetention = days } else { preferences.retentionDays = days }
        })
    }

    private func expired(after days: Int) -> Int {
        ScreenshotShelfPreferences.lifetime(days: days).map { store.entriesBeyond(lifetime: $0) } ?? 0
    }

    private var confirmingRetention: Binding<Bool> {
        Binding(get: { pendingRetention != nil }, set: { if !$0 { pendingRetention = nil } })
    }

    private var pendingRemovals: Int { pendingCount.map { store.entriesBeyond(countLimit: $0) } ?? 0 }

    /// Raising the size applies at once; a size that would remove recordings asks first.
    private var recordingSelection: Binding<Int64> {
        Binding(get: { preferences.recordingByteLimit }, set: { bytes in
            if store.recordingsBeyond(byteLimit: bytes) > 0 { pendingRecordingBytes = bytes } else { preferences.recordingByteLimit = bytes }
        })
    }

    private var pendingRecordingRemovals: Int { pendingRecordingBytes.map { store.recordingsBeyond(byteLimit: $0) } ?? 0 }

    private var confirmingRecordingBytes: Binding<Bool> {
        Binding(get: { pendingRecordingBytes != nil }, set: { if !$0 { pendingRecordingBytes = nil } })
    }

    /// Sizes in binary units, so the 1, 2, 5 and 10 GB choices read as whole numbers.
    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// What clearing removes, by kind.
    static func clearSummary(_ store: ScreenshotShelfStore) -> String {
        L10n.format("screenshotShelf.clearSummary", L10n.format("screenshotShelf.screenshotCount", Int64(store.screenshotCount)),
                    L10n.format("screenshotShelf.recordingCount", Int64(store.recordingCount)))
    }

    private var confirmingCount: Binding<Bool> {
        Binding(get: { pendingCount != nil }, set: { if !$0 { pendingCount = nil } })
    }

    private func refreshConflict() {
        edgeConflict = ScreenshotShelfPreferences.edgeConflict(for: preferences.activePosition)
    }

    private func clear() {
        deleteFailed = !store.clear()
        if !deleteFailed { ScreenshotDeletionSound.play() }
    }
}
