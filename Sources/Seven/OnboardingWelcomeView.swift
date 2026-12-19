import SwiftUI

struct OnboardingWelcomeView: View {
    @Environment(\.theme) private var theme
    @AppStorage(MenuBarIcon.storageKey) private var menuIcon = MenuBarIcon.standard
    @AccessibilityFocusState private var headingFocused: Bool
    let page: OnboardingFlow.Page

    var body: some View {
        VStack(spacing: Design.Space.xs) {
            if page == .permissions {
                Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: Design.Onboarding.appIconSize, height: Design.Onboarding.appIconSize)
                    .accessibilityHidden(true)
            } else {
                menuIllustration
            }
            Text(L10n.text(page == .permissions ? "onboarding.welcome" : "onboarding.quickStart"))
                .font(Design.Onboarding.welcomeFont)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
            Text(L10n.text(page == .permissions ? "onboarding.intro" : "onboarding.menuHint"))
                .font(Design.Text.settingsRow.font)
                .foregroundStyle(ThemeStyle.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .onChange(of: page) { headingFocused = true }
    }

    private var icon: Image {
        guard let image = menuIcon.image else { return Image(systemName: "character.bubble") }
        return Image(nsImage: image).renderingMode(.template)
    }

    private var menuIllustration: some View {
        let outline = RoundedRectangle(cornerRadius: Design.Space.l)
        return HStack(spacing: Design.Space.l) {
            Image(systemName: "battery.75percent")
            icon.resizable().scaledToFit()
                .frame(width: Design.Space.xl, height: Design.Space.xl)
                .foregroundStyle(theme.swiftUI.onAccent)
                .padding(.horizontal, Design.Space.m)
                .padding(.vertical, Design.Space.s)
                .background(theme.swiftUI.accentFill, in: RoundedRectangle(cornerRadius: Design.Radius.block))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "cursorarrow")
                        .font(Design.Text.headword.font)
                        .foregroundStyle(ThemeStyle.ink)
                        .offset(y: Design.Space.m)
                }
            Image(systemName: "wifi")
            Image(systemName: "magnifyingglass")
            Image(systemName: "switch.2")
        }
        .font(Design.Text.sectionTitle.font)
        .padding(.horizontal, Design.Layout.pageInset)
        .padding(.vertical, Design.Space.xs)
        .background(ThemeStyle.permissionCardFill, in: outline)
        .overlay { outline.strokeBorder(ThemeStyle.permissionCardStroke) }
        .padding(.bottom, Design.Space.s)
        .accessibilityHidden(true)
    }
}
