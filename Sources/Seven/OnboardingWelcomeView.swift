import SwiftUI

struct OnboardingWelcomeView: View {
    @Environment(\.theme) private var theme
    @AppStorage(MenuBarIcon.storageKey) private var menuIcon = MenuBarIcon.standard
    @AccessibilityFocusState private var headingFocused: Bool
    let page: OnboardingFlow.Page

    var body: some View {
        VStack(spacing: Design.Space.xs + Design.Space.xxs) {
            ZStack {
                if page == .permissions {
                    Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: Design.Onboarding.appIconSize, height: Design.Onboarding.appIconSize)
                } else {
                    menuIllustration
                }
            }
            .frame(height: Design.Onboarding.illustrationHeight)
            .accessibilityHidden(true)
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
        return HStack(spacing: Design.Space.m) {
            Image(systemName: "battery.75percent")
            icon
                .foregroundStyle(theme.swiftUI.onAccent)
                .padding(.horizontal, Design.Space.s)
                .padding(.vertical, Design.Space.xs)
                .background(theme.swiftUI.accentFill, in: RoundedRectangle(cornerRadius: Design.Radius.block))
                .overlay(alignment: .bottomTrailing) {
                    pointer.scaleEffect(Design.Onboarding.pointerScale)
                        .offset(x: Design.Space.m, y: Design.Space.m)
                }
            Image(systemName: "wifi")
            Image(systemName: "magnifyingglass")
            Image(systemName: "switch.2")
        }
        .font(Design.Onboarding.cardTitleFont)
        .padding(.horizontal, Design.Onboarding.cardInset)
        .padding(.vertical, Design.Space.xs)
        .background {
            outline.fill(.regularMaterial)
                .shadow(color: theme.swiftUI.keycapShadow.opacity(0.5),
                        radius: Design.Space.xs, y: Design.Space.xxs)
        }
        .overlay { outline.strokeBorder(ThemeStyle.permissionCardStroke) }
    }

    private var pointer: some View {
        Path { path in
            path.move(to: CGPoint(x: 1, y: 1))
            path.addLine(to: CGPoint(x: 1, y: 23))
            path.addLine(to: CGPoint(x: 7, y: 17))
            path.addLine(to: CGPoint(x: 12, y: 27))
            path.addLine(to: CGPoint(x: 17, y: 25))
            path.addLine(to: CGPoint(x: 12, y: 15))
            path.addLine(to: CGPoint(x: 21, y: 15))
            path.closeSubpath()
        }
        .fill(Design.Onboarding.pointerFill)
        .stroke(Design.Onboarding.pointerOutline, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        .frame(width: 22, height: 28)
    }
}
