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
            Group {
                if page == .permissions {
                    Text(L10n.text("onboarding.intro"))
                } else {
                    menuHint
                }
            }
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

    private var menuHint: some View {
        let hint = L10n.text("onboarding.menuHint").components(separatedBy: "%1$@")
        return HStack(spacing: Design.Space.xs) {
            Text(hint.first ?? "")
            icon.resizable().scaledToFit().frame(width: Design.Space.l, height: Design.Space.l)
            Text(hint.last ?? "")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("onboarding.menuHint", "Seven"))
    }

    private var menuIllustration: some View {
        HStack(spacing: Design.Space.l) {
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
                        .shadow(color: theme.swiftUI.keycapShadow, radius: Design.Space.xxs)
                        .offset(y: Design.Space.m)
                }
            Image(systemName: "wifi")
            Image(systemName: "magnifyingglass")
            Image(systemName: "switch.2")
        }
        .font(Design.Text.sectionTitle.font)
        .padding(.horizontal, Design.Layout.pageInset)
        .padding(.vertical, Design.Space.xs)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Design.Space.l))
        .overlay { RoundedRectangle(cornerRadius: Design.Space.l).strokeBorder(ThemeStyle.permissionCardStroke) }
        .shadow(color: theme.swiftUI.keycapShadow, radius: Design.Space.xs, y: Design.Space.xxs)
        .padding(.bottom, Design.Space.s)
        .accessibilityHidden(true)
    }
}
