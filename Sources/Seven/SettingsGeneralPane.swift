import SwiftUI

extension SettingsView {
    var generalPane: some View {
        SettingsForm {
            SettingsGroup {
                SettingsPickerRow(L10n.text("interfaceLanguage"), selection: Binding(
                    get: { interfaceLanguage.selection },
                    set: { interfaceLanguage.select($0) }
                )) {
                    ForEach(InterfaceLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                SettingsToggleRow(L10n.text("showMenuBarIcon"), isOn: $showsMenuBarIcon,
                                  explanation: L10n.text("showMenuBarIconDescription"))
                    .onChange(of: showsMenuBarIcon) { _, visible in onMenuBarVisibilityChange(visible) }
                SettingsPickerRow(L10n.text("menuBarIcon.title"), selection: $menuBarIcon) {
                    ForEach(MenuBarIcon.allCases) { icon in
                        Label {
                            Text(icon.title)
                        } icon: {
                            if let image = icon.image {
                                Image(nsImage: image)
                            }
                        }
                        .labelStyle(.iconOnly)
                        .tag(icon)
                    }
                }
                .onChange(of: menuBarIcon) { _, icon in onMenuBarIconChange(icon) }
                VStack(alignment: .leading, spacing: Design.Space.xs) {
                    SettingsToggleRow(L10n.text("launchAtLogin"), isOn: Binding(
                        get: { launchAtLogin.enabled }, set: { launchAtLogin.setEnabled($0) }
                    ), explanation: launchAtLogin.message)
                    if launchAtLogin.state == .requiresApproval {
                        SettingsButtonRow(L10n.text("loginItems")) {
                            Button(L10n.text("openLoginItemsSettings")) { launchAtLogin.openSystemSettings() }
                        }
                    }
                }
            }
            SettingsGroup(L10n.text("appearance")) {
                SettingsAppearanceModeRow(manager: themeManager)
                SettingsThemePickerRow(variant: .light, manager: themeManager)
                SettingsThemePickerRow(variant: .dark, manager: themeManager)
                SettingsSliderRow(
                    title: L10n.text("contentFontSize"),
                    value: $contentFontSize.sliderValue,
                    range: ContentFontSize.range,
                    valueLabel: L10n.format("pointSizeValue", String(Int(contentFontSize.points))),
                    step: 1,
                    explanation: L10n.text("contentFontSizeDescription")
                )
            }
            SettingsGroup(L10n.text("permissions")) {
                SettingsPermissionRow(title: L10n.text("accessibility"), granted: SelectionReader.isAccessibilityTrusted) {
                    PermissionGuide.shared.authorize(.accessibility)
                }
                SettingsPermissionRow(title: L10n.text("screenRecording"), granted: screenCaptureTrusted) {
                    PermissionGuide.shared.authorize(.screenRecording)
                }
            }
        }
    }
}
