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

    private var showingPermissions: Bool { flow.page == .permissions }

    var body: some View {
        VStack(spacing: Design.Space.m) {
            ViewThatFits(in: .vertical) {
                pageContent
                ScrollView { pageContent }
            }
            .id(interfaceLanguage.selection)
            .frame(maxHeight: .infinity)
            footer
        }
        .padding(.horizontal, Design.Space.xl)
        .padding(.bottom, Design.Space.l)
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
        .task(id: isKey && showingPermissions) {
            guard isKey && showingPermissions else { return }
            while !Task.isCancelled {
                accessibilityGranted = SelectionReader.isAccessibilityTrusted
                screenRecordingGranted = CGPreflightScreenCaptureAccess()
                if launchAtLogin.state == .requiresApproval { launchAtLogin.refresh() }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
        }
    }

    private var pageContent: some View {
        let outline = RoundedRectangle(cornerRadius: Design.Space.m)
        return VStack(spacing: Design.Space.l) {
            OnboardingWelcomeView(page: flow.page)
            Group {
                if showingPermissions {
                    settingsCard
                } else {
                    OnboardingQuickStart(shortcuts: shortcuts)
                }
            }
            .background(ThemeStyle.permissionCardFill, in: outline)
            .overlay { outline.strokeBorder(ThemeStyle.permissionCardStroke).allowsHitTesting(false) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var settingsCard: some View {
        VStack(spacing: 0) {
            permissionRow(.accessibility, icon: "accessibility",
                          explanation: L10n.text("onboarding.accessibility"), granted: accessibilityGranted)
            rowDivider
            permissionRow(.screenRecording, icon: "macwindow",
                          explanation: L10n.text("onboarding.screenRecording"), granted: screenRecordingGranted)
            rowDivider
            login
                .padding(.vertical, Design.Space.s)
                .frame(minHeight: Design.Onboarding.permissionRowHeight)
        }
    }

    private var rowDivider: some View {
        ThemedDivider()
            .padding(.leading, Design.Space.m + Design.Onboarding.rowIconWidth + Design.Space.m)
            .padding(.trailing, Design.Space.m)
    }

    private func permissionRow(_ permission: PermissionGuide.Permission, icon: String, explanation: String,
                               granted: Bool) -> some View {
        HStack(spacing: Design.Space.m) {
            featureIcon(icon)
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                Text(permission.title).font(Design.Text.label.font)
                SettingsNote(text: explanation, multiline: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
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
        }
        .padding(.vertical, Design.Space.s)
        .frame(minHeight: Design.Onboarding.permissionRowHeight)
        .padding(.horizontal, Design.Space.m)
    }

    private var login: some View {
        HStack(spacing: Design.Space.m) {
            featureIcon("power")
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                SettingsToggleRow(L10n.text("onboarding.login"), isOn: Binding(
                    get: { launchAtLogin.enabled }, set: { launchAtLogin.setEnabled($0) }
                ))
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
        .environment(\.settingsDetailMode, true)
        .padding(.horizontal, Design.Space.m)
    }

    private func featureIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(Design.Text.sectionTitle.font)
            .foregroundStyle(ThemeStyle.inkSecondary)
            .frame(width: Design.Onboarding.rowIconWidth)
            .accessibilityHidden(true)
    }

    private var footer: some View {
        HStack(spacing: Design.Space.m) {
            Group {
                if !showingPermissions {
                    Button(action: flow.goBack) {
                        HStack(spacing: Design.Space.xs) {
                            Image(systemName: "chevron.left").accessibilityHidden(true)
                            Text(L10n.text("onboarding.back"))
                        }
                    }
                    .controlSize(.large)
                } else if !accessibilityGranted || !screenRecordingGranted {
                    SettingsNote(text: L10n.text("onboarding.later"), multiline: true)
                } else {
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Design.Space.s) {
                ForEach([OnboardingFlow.Page.permissions, .quickStart], id: \.self) { page in
                    Circle()
                        .fill(page == flow.page ? theme.swiftUI.accentFill : theme.swiftUI.inkSecondary.opacity(0.4))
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
