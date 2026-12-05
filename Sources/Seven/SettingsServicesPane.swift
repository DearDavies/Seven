import AppKit
import SwiftUI

extension SettingsView {
    var servicePane: some View {
        SettingsServicePage {
            serviceGuideHeader
        } sidebar: {
            serviceList
        } detail: {
            serviceDetail
        } footer: {
            SettingsServiceActionsRow {
                serviceListActions
            } trailing: {
                if let item = model.instance(selectedService ?? .compatible), !item.provider.isBuiltIn {
                    serviceVerificationRow
                }
            }
        }
        .onChange(of: serviceEditor.apiKey) { _, _ in
            if serviceEditor.hasChanges { pageFeedback.serviceOperation = nil }
        }
        .onChange(of: serviceEditor.value) { _, _ in
            if serviceEditor.hasChanges { pageFeedback.serviceOperation = nil }
        }
        .onChange(of: serviceEditor.sourceRevision) { _, revision in
            if modelCatalogSourceRevision != revision { cancelModelCatalogRequest() }
        }
        .onChange(of: dictionaryManager.state) { _, state in
            if state == .ready { model.setServiceEnabled(.ecdict, enabled: true) }
            model.refreshDictionaryAvailability()
        }
        .confirmationDialog(L10n.format("deleteAndItsAPIKey", String(describing: model.instance(selectedService ?? .compatible)?.displayName ?? L10n.text("service"))), isPresented: $deletingService, titleVisibility: .visible) {
            Button(L10n.text("deleteService"), role: .destructive) { deleteSelectedService() }
            Button(L10n.text("cancel"), role: .cancel) { }
        }
    }

    private var serviceGuideHeader: some View {
        let explanation = L10n.text("enabledServicesAppearInResultsDragTo")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Design.Space.m) {
                SettingsNote(text: explanation).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                SettingsFreeModelsButton()
            }
            VStack(alignment: .trailing, spacing: Design.Space.xs) {
                SettingsFreeModelsButton()
                SettingsNote(text: explanation, multiline: true)
            }
        }
    }
}

private struct SettingsFreeModelsButton: View {
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let title = L10n.text("freeModelsGuide")
        Button(title) {
            NSWorkspace.shared.open(FreeModelsGuide.url(for: L10n.language))
        }
        .buttonStyle(SettingsFreeModelsButtonStyle(isHovered: isHovered, isFocused: isFocused))
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .help(title)
        .fixedSize()
    }
}

private struct SettingsFreeModelsButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let isHovered: Bool
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.guideButton)
        return configuration.label
            .font(Design.Text.title.font)
            .foregroundStyle(ThemeStyle.nativePrimary)
            .padding(.horizontal, Design.Space.m)
            .padding(.vertical, Design.Space.xs)
            .background {
                shape.fill(theme.swiftUI.surfaceRaised.opacity(reduceTransparency ? 1 : 0.8))
                    .overlay {
                        if configuration.isPressed {
                            shape.fill(theme.swiftUI.controlPressedFill)
                        } else if isHovered {
                            shape.fill(theme.swiftUI.controlHoverFill)
                            shape.fill(.linearGradient(
                                colors: [.white.opacity(theme.variant == .dark ? 0.12 : 0.42), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ))
                        }
                    }
            }
            .overlay {
                shape.strokeBorder(
                    isFocused ? theme.swiftUI.focusStroke : theme.swiftUI.separator.opacity(0.55),
                    lineWidth: Design.Layout.dividerWidth
                )
            }
            .contentShape(shape)
    }
}
