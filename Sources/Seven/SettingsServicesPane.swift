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
    @Environment(\.theme) private var theme

    var body: some View {
        let title = L10n.text("freeModelsGuide")
        Button {
            NSWorkspace.shared.open(FreeModelsGuide.url(for: L10n.language))
        } label: {
            let label = Label(title, systemImage: "arrow.up.right")
            if theme.isSystem {
                label
            } else {
                label.foregroundStyle(theme.swiftUI.onAccent)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(theme.swiftUI.accentFill)
        .help(title)
        .fixedSize()
    }
}
