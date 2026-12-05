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
        Button {
            NSWorkspace.shared.open(FreeModelsGuide.url(for: L10n.language))
        } label: {
            Label(title, systemImage: "sparkles")
        }
        .buttonStyle(SettingsFreeModelsButtonStyle(isHovered: isHovered, isFocused: isFocused))
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .help(title)
        .fixedSize()
    }
}

/// Accent-tinted capsule so the guide stands out from the neutral page controls.
private struct SettingsFreeModelsButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isHovered: Bool
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let tint = theme.isSystem ? Color.accentColor : theme.swiftUI.accentFill
        let fillOpacity = configuration.isPressed ? 0.28 : isHovered ? 0.2 : 0.13
        return HStack(spacing: Design.Space.xs) {
            configuration.label.labelStyle(.titleAndIcon)
        }
        .font(Design.Settings.rowFont.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, Design.Space.m)
        .padding(.vertical, Design.Space.xs)
        .background(Capsule().fill(tint.opacity(fillOpacity)))
        .overlay {
            Capsule().strokeBorder(
                isFocused ? theme.swiftUI.focusStroke : tint.opacity(0.3),
                lineWidth: Design.Layout.dividerWidth
            )
        }
        .contentShape(Capsule())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}
