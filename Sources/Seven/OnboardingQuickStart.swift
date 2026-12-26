import SwiftUI

struct OnboardingQuickStart: View {
    var body: some View {
        VStack(spacing: Design.Onboarding.cardSpacing) {
            HStack(spacing: Design.Onboarding.cardSpacing) {
                Feature(section: .translation, title: "translationGroup", detail: "onboarding.translation")
                Feature(section: .screenshot, title: "screenshot", detail: "onboarding.screenshot")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Design.Onboarding.cardSpacing) {
                Feature(section: .screenRecording, title: "screenRecording.title", detail: "onboarding.recording")
                Feature(section: .ocr, title: "recognizeText", detail: "onboarding.ocr")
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

        var body: some View {
            VStack(alignment: .leading, spacing: Design.Space.s) {
                heading(section, title: title)
                OnboardingQuickStart.detail(detail)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .onboardingCard()
            .accessibilityElement(children: .combine)
        }
    }
}
