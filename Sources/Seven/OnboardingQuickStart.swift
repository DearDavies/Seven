import SwiftUI

struct OnboardingShortcuts {
    let translation: HotKeyManager
    let screenshot: HotKeyManager
    let recording: HotKeyManager
    let ocr: HotKeyManager
}

struct OnboardingQuickStart: View {
    let shortcuts: OnboardingShortcuts

    var body: some View {
        VStack(spacing: 0) {
            Feature(section: .translation, title: "translationGroup", detail: "onboarding.translation",
                    command: .selection, manager: shortcuts.translation)
            divider
            Feature(section: .screenshot, title: "screenshot", detail: "onboarding.screenshot",
                    command: .capture, manager: shortcuts.screenshot)
            divider
            Feature(section: .screenRecording, title: "screenRecording.title", detail: "onboarding.recording",
                    command: .record, manager: shortcuts.recording)
            divider
            Feature(section: .ocr, title: "recognizeText", detail: "onboarding.ocr",
                    command: .ocr, manager: shortcuts.ocr)
        }
    }

    private var divider: some View {
        ThemedDivider()
            .padding(.leading, Design.Space.l + Design.Onboarding.featureIconSize + Design.Space.m)
            .padding(.trailing, Design.Space.l)
    }

    private struct Feature: View {
        let section: SettingsSection
        let title: String
        let detail: String
        let command: StatusCommand
        @ObservedObject var manager: HotKeyManager

        var body: some View {
            HStack(spacing: Design.Space.m) {
                section.sidebarIcon
                    .scaleEffect(Design.Onboarding.featureIconSize / Design.Settings.sidebarIconSize)
                    .frame(width: Design.Onboarding.featureIconSize, height: Design.Onboarding.featureIconSize)
                VStack(alignment: .leading, spacing: Design.Space.xs) {
                    Text(L10n.text(title)).font(Design.Text.label.font)
                    Text(L10n.text(detail))
                        .font(Design.Text.body.font)
                        .foregroundStyle(ThemeStyle.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if manager.isRegistered {
                    KeycapRow(keys: manager.shortcut.keyLabels, text: .body)
                        .fixedSize()
                        .help(command.title)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(command.title + " " + manager.shortcut.displayName)
                }
            }
            .padding(.horizontal, Design.Space.l)
            .padding(.vertical, Design.Space.s)
            .frame(minHeight: Design.Onboarding.featureRowHeight)
            .accessibilityElement(children: .combine)
        }
    }
}
