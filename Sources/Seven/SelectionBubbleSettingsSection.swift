import AppKit
import SwiftUI

@MainActor
extension SelectionBubblePreferences {
    func setEnabledFromUser(_ enabled: Bool) {
        isEnabled = enabled
        if enabled && !SelectionReader.isAccessibilityTrusted {
            AppAlert.confirmPermission(.accessibility, present: { AppAlert.runModal($0) }, authorize: nil)
        }
    }
}

@MainActor
struct SelectionBubbleSettingsSection: View {
    @ObservedObject var preferences: SelectionBubblePreferences

    var body: some View {
        SettingsGroup(L10n.text("selectionBubble.group")) {
            SettingsToggleRow(
                L10n.text("selectionBubble.enable"),
                isOn: Binding(get: { preferences.isEnabled }, set: { preferences.setEnabledFromUser($0) })
            )
            Group {
                SettingsPickerRow(
                    L10n.text("selectionBubble.triggerMode"),
                    selection: $preferences.triggerMode
                ) {
                    ForEach(SelectionBubbleTriggerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                SettingsToggleRow(
                    L10n.text("selectionBubble.clipboardFallback"),
                    isOn: $preferences.allowsClipboardFallback,
                    explanation: L10n.text("selectionBubble.clipboardFallbackDescription")
                )
                .help(L10n.text("selectionBubble.clipboardFallbackHelp"))
                SelectionBubbleExcludedAppsRow(preferences: preferences)
            }
            .disabled(!preferences.isEnabled)
        }
    }
}

@MainActor
private struct SelectionBubbleExcludedAppsRow: View {
    @ObservedObject var preferences: SelectionBubblePreferences

    var body: some View {
        SettingsExcludedAppsRow(bundleIDs: preferences.excludedBundleIDs, title: L10n.text("selectionBubble.excludedApps")) {
            SelectionBubbleExcludedAppsPicker(preferences: preferences)
        }
    }
}

@MainActor
struct SelectionBubbleExcludedAppsPicker: View {
    @ObservedObject var preferences: SelectionBubblePreferences

    var body: some View {
        SettingsExcludedAppsPicker(
            bundleIDs: preferences.excludedBundleIDs,
            title: L10n.text("selectionBubble.excludedApps"),
            explanation: L10n.text("selectionBubble.excludedAppsPickerExplanation"),
            emptyMessage: L10n.text("selectionBubble.excludedAppsEmpty"),
            add: { preferences.exclude($0) },
            remove: { preferences.setExcluded(false, bundleID: $0) }
        )
    }
}

/// A settings row that shows the chosen apps' icons and opens a sheet to edit them.
@MainActor
struct SettingsExcludedAppsRow<Picker: View>: View {
    let bundleIDs: Set<String>
    let title: String
    @ViewBuilder let picker: () -> Picker
    @State private var choosingApps = false

    var body: some View {
        let selected = SettingsApplicationEntry.selected(bundleIDs)
        let chooseTitle = L10n.text("capture.deliver.chooseApps")
        let names = selected.map(\.name).joined(separator: "\n")
        return LabeledContent {
            Button {
                choosingApps = true
            } label: {
                if selected.isEmpty {
                    Text(chooseTitle)
                } else {
                    HStack(spacing: Design.Space.s) {
                        HStack(spacing: Design.Space.xs) {
                            ForEach(selected.prefix(3)) { app in
                                Image(nsImage: app.icon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: Design.Icon.brand, height: Design.Icon.brand)
                            }
                        }
                        Image(systemName: "ellipsis")
                            .imageScale(.small)
                    }
                }
            }
            .buttonStyle(.bordered)
            .settingsSmartTarget("AXButton")
            .accessibilityLabel(Text(chooseTitle))
            .accessibilityValue(Text(names))
            .help(names.isEmpty ? chooseTitle : names)
        } label: {
            Text(title)
                .font(Design.Settings.rowFont)
        }
        .sheet(isPresented: $choosingApps, content: picker)
    }
}

/// The sheet behind `SettingsExcludedAppsRow`.
@MainActor
struct SettingsExcludedAppsPicker: View {
    let bundleIDs: Set<String>
    let title: String
    let explanation: String
    let emptyMessage: String
    let add: ([String]) -> Void
    let remove: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            Text(title)
                .font(.headline)
            SettingsApplicationList(
                bundleIDs: bundleIDs,
                title: title,
                explanation: explanation,
                emptyMessage: emptyMessage,
                add: add,
                remove: remove
            )
            .padding(Design.Settings.commonLanguageCardInset)
            .background(ThemeStyle.formCardFill, in: RoundedRectangle(cornerRadius: Design.Radius.block))
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    let label = Text(L10n.text("capture.deliver.done"))
                    if theme.usesNativeAccent { label }
                    else { label.foregroundStyle(theme.swiftUI.onAccent) }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.usesNativeAccent ? nil : theme.swiftUI.accentFill)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Design.Space.l)
        .frame(width: Design.PermissionGuide.width)
    }
}
