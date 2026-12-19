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
    @State private var choosingApps = false

    var body: some View {
        let selected = SettingsApplicationEntry.selected(preferences.excludedBundleIDs)
        let title = L10n.text("capture.deliver.chooseApps")
        let names = selected.map(\.name).joined(separator: "\n")
        return LabeledContent {
            Button {
                choosingApps = true
            } label: {
                if selected.isEmpty {
                    Text(title)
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
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(names))
            .help(names.isEmpty ? title : names)
        } label: {
            Text(L10n.text("selectionBubble.excludedApps"))
                .font(Design.Settings.rowFont)
        }
        .sheet(isPresented: $choosingApps) {
            SelectionBubbleExcludedAppsPicker(preferences: preferences)
        }
    }
}

@MainActor
struct SelectionBubbleExcludedAppsPicker: View {
    @ObservedObject var preferences: SelectionBubblePreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            Text(L10n.text("selectionBubble.excludedApps"))
                .font(.headline)
            SettingsApplicationList(
                bundleIDs: preferences.excludedBundleIDs,
                title: L10n.text("selectionBubble.excludedApps"),
                explanation: L10n.text("selectionBubble.excludedAppsPickerExplanation"),
                emptyMessage: L10n.text("selectionBubble.excludedAppsEmpty"),
                add: { preferences.exclude($0) },
                remove: { preferences.setExcluded(false, bundleID: $0) }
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
