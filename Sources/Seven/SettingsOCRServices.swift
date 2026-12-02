import SwiftUI

struct SettingsOCRServices: View {
    @ObservedObject var store: OCRAIServiceStore
    @ObservedObject var translations: TranslationModel
    @ObservedObject var draft: SettingsOCRServiceDraft
    @Binding var recognitionLanguage: String
    @State private var adding = false
    @State private var deleting: OCRAIServiceDefinition?
    @State private var keyFocused = false
    @State private var keyRevealed = false
    private static let localRow = "local-ocr"

    var body: some View {
        SettingsServicePage(explanation: L10n.text("ocr.servicesPrivacy")) {
            SettingsListPanel(items: listItems, selection: selection, toggle: toggle, move: move, minimumDropRow: 1)
        } detail: {
            if draft.selected != nil { detail }
            else { localDetail }
        } footer: {
            SettingsServiceActionsRow {
                controls
            } trailing: {
                if draft.selected != nil {
                    SettingsVerificationRow(isLoading: draft.isVerifying, message: draft.message,
                        succeeded: draft.succeeded, verify: { draft.verify() }, save: { draft.save(in: store) },
                        canSave: draft.canSave, canVerify: draft.canVerify, showsFullMessage: true)
                }
            }
        }
        .onDisappear { draft.cancelOperations() }
        .onChange(of: draft.selected) {
            keyRevealed = false
            keyFocused = false
        }
        .confirmationDialog(L10n.format("deleteAndItsAPIKey", deleting?.name ?? L10n.text("service")), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { service in
            Button(L10n.text("deleteService"), role: .destructive) { deleteService(service) }
            Button(L10n.text("cancel"), role: .cancel) {}
        }
    }

    private var listItems: [SettingsSecondaryItem] {
        let local = SettingsSecondaryItem(id: Self.localRow, title: L10n.text("ocr.localResult"),
            image: BrandIconRenderer.image(for: ServiceBrandIconCatalog.localOCR, size: Design.Icon.brand),
            enabled: true, allowsToggle: false, allowsMove: false)
        let services = store.services + (draft.isCopyDraft ? [draft.service] : [])
        return [local] + services.map { service in
            let saved = !draft.isCopyDraft || draft.selected != service.id
            return SettingsSecondaryItem(id: service.id.uuidString, title: service.name,
                image: BrandIconRenderer.image(provider: nil, serviceName: service.provider == .custom ? service.name : service.provider.title, size: Design.Icon.brand),
                enabled: service.enabled, allowsToggle: saved, allowsMove: saved)
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { draft.selected?.uuidString ?? Self.localRow }, set: { raw in
            guard let raw else { return }
            let id = UUID(uuidString: raw)
            guard id != draft.selected else { return }
            draft.requestDeparture { draft.load(store.services.first { $0.id == id }, from: store) }
        })
    }

    private func toggle(_ raw: String, _ enabled: Bool) {
        guard let service = store.services.first(where: { $0.id.uuidString == raw }) else { return }
        perform { try store.setEnabled(service, enabled) }
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        guard offsets.allSatisfy({ $0 > 0 }), destination > 0 else { return }
        perform { try store.moveServices(from: IndexSet(offsets.map { $0 - 1 }), to: min(destination - 1, store.services.count)) }
    }

    private var controls: some View {
        HStack(spacing: Design.Space.s) {
            SettingsListActions(canRemove: draft.selected != nil, add: { adding = true }, remove: requestDeletion)
            .popover(isPresented: $adding, arrowEdge: .bottom) {
                SettingsProviderGrid(addedProviders: [], builtInProviders: [],
                    keyProviders: OCRAIServiceDefinition.presets.map(\.provider)) { provider in
                    adding = false
                    draft.requestDeparture {
                        perform { draft.load(try store.addService(provider), from: store) }
                    }
                }
            }
            SettingsListMenuAction(title: L10n.text("ocr.copyService"),
                items: translations.serviceInstances.filter { !$0.provider.isBuiltIn }.map { ($0.id.rawValue, $0.displayName) },
                choose: copyService)
        }
    }

    private func requestDeletion() {
        if draft.isCopyDraft {
            draft.load(nil, from: store)
            return
        }
        guard let service = store.services.first(where: { $0.id == draft.selected }) else { return }
        if store.requiresDeletionConfirmation(for: service) { deleting = service }
        else { deleteService(service) }
    }

    private func deleteService(_ service: OCRAIServiceDefinition) {
        perform {
            try store.delete(service)
            draft.load(nil, from: store)
        }
    }

    private func copyService(_ id: String) {
        draft.requestDeparture {
            perform {
                guard let current = translations.instance(TranslationProviderID(rawValue: id)) else { return }
                let (value, key) = try OCRAIServiceStore.copyDraft(current, from: translations)
                draft.openCopy(value, key: key)
            }
        }
    }

    private var localDetail: some View {
        SettingsDetailForm {
            SettingsPageHeader(title: L10n.text("ocr.localResult"))
        } content: {
            SettingsGroup {
                SettingsFixedPickerRow(title: L10n.text("ocrLanguage"), selection: $recognitionLanguage,
                    options: [(LanguageCatalog.automatic, L10n.text("detectAutomatically2"))]
                        + OCRRecognitionLanguages.supported().map { ($0, OCRRecognitionLanguages.name($0)) })
            }
        }
    }

    private var detail: some View {
        SettingsDetailForm {
            SettingsPageHeader(title: draft.service.name.isEmpty ? draft.service.provider.title : draft.service.name)
        } content: {
            SettingsAIServiceConnectionFields(provider: draft.service.provider,
                name: $draft.service.name, key: $draft.key, keyFocused: $keyFocused,
                baseAddress: $draft.service.baseAddress, apiStyle: $draft.service.apiStyle,
                isKeyRevealed: keyRevealed, revealKey: { keyRevealed.toggle() }) {
                SettingsModelRow(text: $draft.service.model, models: draft.service.fetchedModels,
                    manualModels: $draft.service.manualModels, isLoading: draft.isLoadingModels,
                    fetch: { draft.loadModels() }, message: draft.modelCatalogIssue?.text,
                    messageIsError: draft.modelCatalogMessageIsError).id(draft.service.id)
            }
            SettingsGroup {
                SettingsServiceTimeoutRow(seconds: $draft.service.timeoutSeconds)
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { draft.report(error) }
    }
}
