import SwiftUI

struct SettingsOCRServices: View {
    @ObservedObject var store: OCRAIServiceStore
    @ObservedObject var translations: TranslationModel
    @ObservedObject var draft: SettingsOCRServiceDraft
    @State private var adding = false
    @State private var deleting: OCRAIServiceDefinition?
    @State private var keyFocused = false
    @State private var keyRevealed = false
    @State private var connectionExpanded = false

    var body: some View {
        SettingsServicePage(explanation: L10n.text("ocr.servicesPrivacy")) {
            SettingsListPanel(items: listItems, selection: selection, toggle: toggle)
        } detail: {
            if draft.selected != nil { detail }
            else { SettingsServiceEmptyState() }
        } footer: {
            SettingsServiceActionsRow {
                controls
            } trailing: {
                if draft.selected != nil {
                    SettingsVerificationRow(isLoading: draft.isVerifying, message: draft.message,
                        succeeded: draft.succeeded, verify: { draft.verify() }, save: { draft.save(in: store) },
                        canSave: draft.canSave, canVerify: draft.canVerify)
                }
            }
        }
        .onAppear {
            if draft.selected == nil { draft.load(store.services.first, from: store) }
            refreshDetail()
        }
        .onDisappear { draft.invalidateVerification() }
        .onChange(of: draft.selected) { refreshDetail() }
        .onChange(of: draft.service.usesCustomConnection) { _, custom in
            if custom { connectionExpanded = true }
        }
        .confirmationDialog(L10n.text("ocr.deleteService"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { service in
            Button(L10n.text("delete"), role: .destructive) {
                perform {
                    try store.delete(service)
                    draft.load(store.services.first, from: store)
                }
            }
            Button(L10n.text("cancel"), role: .cancel) {}
        }
    }

    private var listItems: [SettingsSecondaryItem] {
        let services = store.services + (draft.isNew ? [draft.service] : [])
        return services.map { service in
            SettingsSecondaryItem(id: service.id.uuidString,
                title: store.preferred == service.id ? service.name + " ★" : service.name,
                image: BrandIconRenderer.image(provider: nil, serviceName: service.provider == .custom ? service.name : service.provider.title, size: Design.Icon.brand),
                enabled: service.enabled, allowsToggle: !draft.isNew || draft.selected != service.id)
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { draft.selected?.uuidString }, set: { raw in
            guard let raw, let id = UUID(uuidString: raw), id != draft.selected else { return }
            draft.requestDeparture { draft.load(store.services.first { $0.id == id }, from: store) }
        })
    }

    private func toggle(_ raw: String, _ enabled: Bool) {
        guard let service = store.services.first(where: { $0.id.uuidString == raw }) else { return }
        perform { try store.setEnabled(service, enabled) }
    }

    private var controls: some View {
        HStack(spacing: Design.Space.s) {
            SettingsListActions(canRemove: draft.selected != nil, add: { adding = true }, remove: {
                if draft.isNew { draft.requestDeparture { draft.load(store.services.first, from: store) } }
                else { deleting = store.services.first { $0.id == draft.selected } }
            })
            .popover(isPresented: $adding, arrowEdge: .bottom) {
                SettingsProviderGrid(addedProviders: [], builtInProviders: [],
                    keyProviders: OCRAIServiceDefinition.presets.map(\.provider)) { provider in
                    adding = false
                    draft.requestDeparture { draft.open(.init(provider: provider), key: "", new: true) }
                }
            }
            Menu {
                let eligible = translations.serviceInstances.filter { !$0.provider.isBuiltIn }
                Menu(L10n.text("ocr.copyService")) {
                    ForEach(eligible) { service in
                        Button(service.displayName) {
                            draft.requestDeparture {
                                perform {
                                    guard let current = translations.instance(service.id) else { return }
                                    let (value, key) = try OCRAIServiceStore.copyDraft(current, from: translations)
                                    draft.open(value, key: key, new: true)
                                }
                            }
                        }
                    }
                }.disabled(eligible.isEmpty)
                Button(L10n.text(store.preferred == draft.selected ? "ocr.clearPreferred" : "ocr.setPreferred")) {
                    perform { try store.setPreferred(store.preferred == draft.selected ? nil : draft.selected) }
                }.disabled(!store.services.contains { $0.id == draft.selected && $0.enabled })
            } label: {
                Label(L10n.text("ocr.serviceActions"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var detail: some View {
        SettingsDetailForm {
            SettingsPageHeader(title: draft.service.name.isEmpty ? draft.service.provider.title : draft.service.name)
        } content: {
            SettingsGroup {
                SettingsInputRow(title: L10n.text("name"), text: $draft.service.name, onSubmit: {})
                SettingsInputRow(title: L10n.text("ocr.visionModel"), text: $draft.service.model, onSubmit: {})
                SettingsKeyRow(title: "API Key", text: $draft.key, focused: $keyFocused,
                               isRevealed: keyRevealed, reveal: { keyRevealed.toggle() }, onSubmit: {})
            }
            DisclosureGroup(isExpanded: $connectionExpanded) {
                SettingsGroup {
                    SettingsInputRow(title: L10n.text("baseURL"), text: $draft.service.baseAddress,
                                     placeholder: "https://api.example.com/v1", onSubmit: {})
                    SettingsFixedPickerRow(title: L10n.text("apiFormat"), selection: $draft.service.apiStyle,
                                           options: ServiceAPIStyle.allCases.map { ($0, $0.title) })
                    SettingsFixedPickerRow(title: L10n.text("timeout"), selection: $draft.service.timeoutSeconds,
                                           options: timeoutOptions)
                }.padding(.top, Design.Space.s)
            } label: {
                HStack {
                    Text(L10n.text("ocr.connectionSettings"))
                    Spacer()
                    Text(draft.service.configuration.hostLabel).foregroundStyle(ThemeStyle.inkSecondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            SettingsNote(text: L10n.text("ocr.verifyPrivacy"))
        }
    }

    private var timeoutOptions: [(Int, String)] {
        let options = [30, 60, 120, 300]
        let current = draft.service.timeoutSeconds
        return (options.contains(current) ? options : ([current] + options).sorted())
            .map { ($0, L10n.format("timeoutSeconds", Int64($0))) }
    }

    private func refreshDetail() {
        keyRevealed = false
        keyFocused = false
        connectionExpanded = draft.service.usesCustomConnection
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { draft.report(error) }
    }
}
