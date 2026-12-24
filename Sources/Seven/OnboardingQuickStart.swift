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
        VStack(spacing: Design.Onboarding.cardSpacing) {
            HStack(spacing: Design.Onboarding.cardSpacing) {
                Feature(section: .translation, title: "translationGroup", detail: "onboarding.translation",
                        command: .selection, manager: shortcuts.translation)
                Feature(section: .screenshot, title: "screenshot", detail: "onboarding.screenshot",
                        command: .capture, manager: shortcuts.screenshot)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Design.Onboarding.cardSpacing) {
                Feature(section: .screenRecording, title: "screenRecording.title", detail: "onboarding.recording",
                        command: .record, manager: shortcuts.recording)
                Feature(section: .ocr, title: "recognizeText", detail: "onboarding.ocr",
                        command: .ocr, manager: shortcuts.ocr)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Design.Space.s) {
                Self.heading(.shelf, title: "screenshotShelf.title")
                Self.detail("onboarding.shelf")
            }
            .onboardingCard()
            .accessibilityElement(children: .combine)
        }
    }

    private static func heading(_ section: SettingsSection, title: String) -> some View {
        HStack(spacing: Design.Space.s) {
            section.sidebarIcon.sized(Design.Onboarding.iconSize)
            Text(L10n.text(title)).font(Design.Onboarding.cardTitleFont)
        }
    }

    private static func detail(_ key: String) -> some View {
        Text(L10n.text(key))
            .font(Design.Text.body.font)
            .foregroundStyle(ThemeStyle.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private struct Feature: View {
        let section: SettingsSection
        let title: String
        let detail: String
        let command: StatusCommand
        @ObservedObject var manager: HotKeyManager

        var body: some View {
            VStack(alignment: .leading, spacing: Design.Space.s) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Design.Space.xs) {
                        heading(section, title: title)
                        Spacer(minLength: 0)
                        shortcut
                    }
                    VStack(alignment: .leading, spacing: Design.Space.xs) {
                        heading(section, title: title)
                        shortcut
                    }
                }
                OnboardingQuickStart.detail(detail)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .onboardingCard()
            .accessibilityElement(children: .combine)
        }

        @ViewBuilder private var shortcut: some View {
            if manager.isRegistered {
                KeycapRow(keys: manager.shortcut.keyLabels, text: .note)
                    .fixedSize()
                    .help(command.title)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(command.title + " " + manager.shortcut.displayName)
            }
        }
    }
}
