import SwiftUI

struct SettingsOCRServices: View {
    @ObservedObject var store: OCRAIServiceStore
    @ObservedObject var translations: TranslationModel
    @State private var editor: EditRequest?
    @State private var deletion: OCRAIServiceDefinition?
    @State private var failure: String?

    private struct EditRequest: Identifiable {
        let service: OCRAIServiceDefinition
        let key: String
        var id: UUID { service.id }
    }

    var body: some View {
        SettingsGroup(L10n.text("ocr.servicesTitle")) {
            if store.services.isEmpty {
                SettingsNote(text: L10n.text("ocr.servicesEmpty"))
            }
            ForEach(store.services) { service in
                HStack(spacing: Design.Space.s) {
                    VStack(alignment: .leading, spacing: Design.Space.xs) {
                        Text(service.name).font(Design.Settings.controlTextFont)
                        Text(service.configuration.hostLabel + " · " + service.model)
                            .font(Design.Text.note.font).foregroundStyle(ThemeStyle.inkSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Design.Space.s)
                    if store.preferred == service.id {
                        Text(L10n.text("ocr.preferred")).font(Design.Text.note.font).foregroundStyle(ThemeStyle.inkSecondary)
                    }
                    Toggle(L10n.text("ocr.serviceEnabled"), isOn: Binding(
                        get: { service.enabled }, set: { enabled in perform { try store.setEnabled(service, enabled) } }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        .accessibilityLabel(L10n.text("ocr.serviceEnabled"))
                    Menu {
                        Button(L10n.text("edit")) { edit(service) }
                        Button(L10n.text(store.preferred == service.id ? "ocr.clearPreferred" : "ocr.setPreferred")) {
                            perform { try store.setPreferred(store.preferred == service.id ? nil : service.id) }
                        }.disabled(!service.enabled)
                        Button(L10n.text("delete"), role: .destructive) { deletion = service }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L10n.text("ocr.serviceActions"))
                }
                SettingsDivider()
            }
            HStack(spacing: Design.Space.s) {
                Menu(L10n.text("ocr.addService")) {
                    ForEach([ServiceProvider.openAI, .claude, .gemini, .custom]) { provider in
                        Button(provider.title) { editor = EditRequest(service: .init(provider: provider), key: "") }
                    }
                }.fixedSize()
                let eligible = translations.serviceInstances.filter { !$0.provider.isBuiltIn }
                Menu(L10n.text("ocr.copyService")) {
                    ForEach(eligible) { service in
                        Button(service.displayName) {
                            perform {
                                guard let current = translations.instance(service.id) else { return }
                                let (draft, key) = try OCRAIServiceStore.copyDraft(current, from: translations)
                                editor = EditRequest(service: draft, key: key)
                            }
                        }
                    }
                }.fixedSize().disabled(eligible.isEmpty)
            }
            if let failure { SettingsStatus(text: failure, isError: true) }
        } footer: {
            SettingsNote(text: L10n.text("ocr.servicesPrivacy"))
        }
        .sheet(item: $editor) { item in
            SettingsOCRServiceEditor(service: item.service, key: item.key, store: store)
        }
        .confirmationDialog(L10n.text("ocr.deleteService"), isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { service in
            Button(L10n.text("delete"), role: .destructive) { perform { try store.delete(service) } }
        }
    }

    private func edit(_ service: OCRAIServiceDefinition) {
        perform { editor = EditRequest(service: service, key: try store.credential(for: service)) }
    }

    private func perform(_ action: () throws -> Void) {
        failure = nil
        do { try action() }
        catch { failure = ocrSettingsError(error) }
    }
}

struct SettingsOCRServiceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var keyFocused = false
    @State private var keyRevealed = false
    @State private var service: OCRAIServiceDefinition
    @State private var key: String
    @State private var verification: Task<Void, Never>?
    @State private var result: String?
    @State private var succeeded = false
    @State private var confirmsDiscard = false
    let store: OCRAIServiceStore
    private let baseline: OCRAIServiceDefinition
    private let initialKey: String

    init(service: OCRAIServiceDefinition, key: String, store: OCRAIServiceStore) {
        _service = State(initialValue: service)
        _key = State(initialValue: key)
        baseline = service
        initialKey = key
        self.store = store
    }

    private var hasChanges: Bool { service != baseline || key != initialKey }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            SettingsPageHeader(title: L10n.text("ocr.serviceEditor"))
            SettingsGroup {
                SettingsInputRow(title: L10n.text("name"), text: $service.name, onSubmit: {})
                SettingsInputRow(title: L10n.text("baseURL"), text: $service.baseAddress,
                                 placeholder: "https://api.example.com/v1", onSubmit: {})
                SettingsFixedPickerRow(title: L10n.text("apiFormat"), selection: $service.apiStyle,
                                       options: ServiceAPIStyle.allCases.map { ($0, $0.title) })
                SettingsInputRow(title: L10n.text("ocr.visionModel"), text: $service.model, onSubmit: {})
                SettingsKeyRow(title: "API Key", text: $key, focused: $keyFocused,
                               isRevealed: keyRevealed, reveal: { keyRevealed.toggle() }, onSubmit: {})
            } footer: {
                SettingsNote(text: L10n.text("ocr.verifyPrivacy"))
            }
            if let result {
                SettingsStatus(text: result, isError: !succeeded)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(L10n.text("cancel")) {
                    if hasChanges { confirmsDiscard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                if verification != nil {
                    ProgressView().controlSize(.small)
                }
                Button(L10n.text("verify"), action: verify).disabled(verification != nil)
                Button(L10n.text("save"), action: save)
            }
        }
        .padding(Design.Space.l)
        .frame(width: 520)
        .interactiveDismissDisabled()
        .alert(L10n.text("saveChangesToThisService"), isPresented: $confirmsDiscard) {
            Button(L10n.text("save"), action: save)
            Button(L10n.text("donTSave"), role: .destructive) { dismiss() }
            Button(L10n.text("cancel"), role: .cancel) {}
        }
        .onChange(of: service) { _, _ in invalidateVerification() }
        .onChange(of: key) { _, _ in invalidateVerification() }
        .onDisappear { verification?.cancel() }
    }

    private func invalidateVerification() {
        verification?.cancel()
        verification = nil
        result = nil
    }

    private func verify() {
        result = nil
        do {
            let worker = try service.recognizer(key: key)
            verification = Task {
                do {
                    try await OCRAIServiceVerification.verify(worker)
                    guard !Task.isCancelled else { return }
                    succeeded = true
                    result = L10n.text("ocr.verifySuccess")
                } catch {
                    guard !Task.isCancelled else { return }
                    succeeded = false
                    result = ocrSettingsError(error)
                }
                verification = nil
            }
        } catch {
            succeeded = false
            result = ocrSettingsError(error)
        }
    }

    private func save() {
        do {
            try store.save(service, key: key)
            dismiss()
        } catch {
            invalidateVerification()
            succeeded = false
            result = ocrSettingsError(error)
        }
    }
}

private func ocrSettingsError(_ error: Error) -> String {
    if let error = error as? TranslationError { return error.localizedDescription }
    return L10n.text("ocr.servicesError")
}
