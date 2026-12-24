import AppKit
import CoreGraphics
import SwiftUI

struct OnboardingView: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    @State private var accessibilityGranted = SelectionReader.isAccessibilityTrusted
    @State private var screenRecordingGranted = CGPreflightScreenCaptureAccess()

    @ObservedObject var flow: OnboardingFlow
    let shortcuts: OnboardingShortcuts
    let authorize: (PermissionGuide.Permission) -> Void
    let advance: () -> Void
    @State private var isKey = false

    var body: some View {
        layout(for: flow.page)
            .tint(theme.usesNativeAccent ? nil : theme.swiftUI.accentFill)
            .themeDetailSurface()
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
                guard let window = notification.object as? NSWindow,
                      window.windowController is OnboardingWindowController else { return }
                isKey = true
                launchAtLogin.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
                guard (notification.object as? NSWindow)?.windowController is OnboardingWindowController else { return }
                isKey = false
            }
            .onAppear {
                isKey = NSApp.keyWindow?.windowController is OnboardingWindowController
                launchAtLogin.refresh()
            }
            .task(id: isKey && flow.page == .permissions) {
                guard isKey && flow.page == .permissions else { return }
                while !Task.isCancelled {
                    accessibilityGranted = SelectionReader.isAccessibilityTrusted
                    screenRecordingGranted = CGPreflightScreenCaptureAccess()
                    if launchAtLogin.state == .requiresApproval { launchAtLogin.refresh() }
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                }
            }
    }

    func layout(for page: OnboardingFlow.Page) -> some View {
        VStack(spacing: Design.Space.m) {
            ViewThatFits(in: .vertical) {
                pageContent(for: page)
                ScrollView { pageContent(for: page) }
            }
            .id(interfaceLanguage.selection)
            .frame(maxHeight: .infinity, alignment: .top)
            OnboardingFooter(page: page, goBack: flow.goBack, advance: advance)
        }
        .padding(.horizontal, Design.Space.xl)
        .padding(.bottom, Design.Space.l)
    }

    private func pageContent(for page: OnboardingFlow.Page) -> some View {
        VStack(spacing: Design.Layout.pageInset) {
            OnboardingWelcomeView(page: page)
            if page == .permissions {
                settingsCards
            } else {
                OnboardingQuickStart(shortcuts: shortcuts)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var settingsCards: some View {
        VStack(spacing: Design.Onboarding.cardSpacing) {
            permissionRow(.accessibility, icon: SettingsSidebarIcon("accessibility", tint: .blue),
                          explanation: L10n.text("onboarding.accessibility"), granted: accessibilityGranted)
            permissionRow(.screenRecording, icon: SettingsSidebarIcon("record.circle", tint: .red),
                          explanation: L10n.text("onboarding.screenRecording"), granted: screenRecordingGranted)
            login
        }
    }

    private func permissionRow(_ permission: PermissionGuide.Permission, icon: SettingsSidebarIcon,
                               explanation: String, granted: Bool) -> some View {
        HStack(spacing: Design.Space.m) {
            icon.sized(Design.Onboarding.iconSize)
            settingsLabel(permission.title, explanation: explanation)
            if granted {
                Label {
                    Text(L10n.text("granted2")).foregroundStyle(ThemeStyle.ink)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(theme.swiftUI.permissionGranted)
                }
                .font(Design.Settings.rowFont)
                .accessibilityLabel(L10n.format("granted", permission.title))
                .fixedSize()
            } else {
                Button(L10n.text("grantAccess")) {
                    authorize(permission)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L10n.format("onboarding.authorize", permission.title))
                .fixedSize()
            }
        }
        .onboardingCard()
    }

    private func settingsLabel(_ title: String, explanation: String) -> some View {
        VStack(alignment: .leading, spacing: Design.Space.xs) {
            Text(title).font(Design.Onboarding.cardTitleFont)
            Text(explanation)
                .font(Design.Text.body.font)
                .foregroundStyle(ThemeStyle.inkSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var login: some View {
        HStack(spacing: Design.Space.m) {
            SettingsSidebarIcon("list.bullet").sized(Design.Onboarding.iconSize)
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                Toggle(isOn: Binding(
                    get: { launchAtLogin.enabled }, set: { launchAtLogin.setEnabled($0) }
                )) {
                    settingsLabel(L10n.text("onboarding.login"), explanation: L10n.text("onboarding.loginHint"))
                }
                .toggleStyle(.switch)
                .tint(theme.usesNativeAccent ? nil : theme.swiftUI.switchFill)
                .controlSize(.mini)
                .settingsSmartTarget("AXCheckBox")
                if let message = launchAtLogin.message {
                    HStack(spacing: Design.Space.s) {
                        SettingsNote(text: message, multiline: true)
                            .fixedSize(horizontal: false, vertical: true)
                        if launchAtLogin.state == .requiresApproval {
                            Button(L10n.text("openLoginItemsSettings")) { launchAtLogin.openSystemSettings() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize()
                        }
                    }
                }
            }
        }
        .onboardingCard()
    }
}

private struct OnboardingFooter: View {
    @Environment(\.theme) private var theme
    let page: OnboardingFlow.Page
    let goBack: () -> Void
    let advance: () -> Void

    var body: some View {
        let showingPermissions = page == .permissions
        HStack(spacing: Design.Space.m) {
            Group {
                if !showingPermissions {
                    Button(action: goBack) {
                        HStack(spacing: Design.Space.xs) {
                            Image(systemName: "chevron.left").accessibilityHidden(true)
                            Text(L10n.text("onboarding.back"))
                        }
                    }
                    .controlSize(.large)
                } else {
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Design.Space.s) {
                ForEach([OnboardingFlow.Page.permissions, .quickStart], id: \.self) { step in
                    Circle()
                        .fill(step == page ? theme.swiftUI.accentFill : theme.swiftUI.inkSecondary.opacity(0.4))
                        .frame(width: Design.Onboarding.pageDot, height: Design.Onboarding.pageDot)
                }
            }
            .accessibilityHidden(true)
            Button(action: advance) {
                HStack(spacing: Design.Space.s) {
                    Text(L10n.text(showingPermissions ? "onboarding.continue" : "onboarding.done"))
                    if showingPermissions {
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                }
                .frame(minWidth: Design.Onboarding.primaryLabelWidth)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

extension View {
    func onboardingCard() -> some View {
        let outline = RoundedRectangle(cornerRadius: Design.Space.m, style: .continuous)
        return self
            .padding(.horizontal, Design.Onboarding.cardInset)
            .padding(.vertical, Design.Space.m)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: Design.Onboarding.cardHeight, alignment: .leading)
            .background(ThemeStyle.formCardFill, in: outline)
            .overlay { outline.strokeBorder(ThemeStyle.permissionCardStroke).allowsHitTesting(false) }
    }
}
