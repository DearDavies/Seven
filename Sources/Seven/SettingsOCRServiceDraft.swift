import SwiftUI

@MainActor final class SettingsOCRServiceDraft: ObservableObject {
    @Published var service = OCRAIServiceDefinition(provider: .custom) {
        didSet {
            guard !isLoadingDraft else { return }
            if service.configuration != oldValue.configuration { invalidateVerification() }
            if service.baseAddress != oldValue.baseAddress || service.apiStyle != oldValue.apiStyle {
                resetModelCatalog()
            }
        }
    }
    @Published var key = "" {
        didSet {
            guard !isLoadingDraft, key != oldValue else { return }
            invalidateVerification()
            resetModelCatalog()
        }
    }
    @Published private(set) var isLoadingModels = false
    @Published private(set) var modelCatalogIssue: LocalizedMessage?
    @Published private(set) var modelCatalogMessageIsError = false
    private var modelCatalogTask: Task<Void, Never>?
    private var isLoadingDraft = false
    @Published private(set) var selected: UUID?
    @Published private(set) var isCopyDraft = false
    @Published private(set) var isVerifying = false
    @Published private(set) var message: String?
    @Published private(set) var succeeded = false
    @Published var confirmsDeparture = false
    private var baseline: OCRAIServiceDefinition?
    private var baselineKey = ""
    private var canReadKey = true
    private var verification: Task<Void, Never>?
    private var departure: (() -> Void)?

    var hasChanges: Bool {
        guard let baseline else { return false }
        var comparable = service
        comparable.enabled = baseline.enabled
        comparable.fetchedModels = baseline.fetchedModels
        return comparable != baseline || key != baselineKey
    }
    var needsDepartureConfirmation: Bool { isCopyDraft || hasChanges }

    var canSave: Bool {
        guard canReadKey else { return false }
        if hasChanges { return true }
        return isCopyDraft && (try? service.recognizer(key: key)) != nil
    }
    var canVerify: Bool { selected != nil && canReadKey }

    func load(_ value: OCRAIServiceDefinition?, from store: OCRAIServiceStore) {
        guard let value else { clearSelection(); return }
        do { open(value, key: try store.credential(for: value), copied: false) }
        catch {
            open(value, key: "", copied: false)
            canReadKey = false
            report(error)
        }
    }

    private func clearSelection() {
        cancelOperations()
        selected = nil; baseline = nil
        key = ""; baselineKey = ""
        isCopyDraft = false; canReadKey = true
    }

    func openCopy(_ value: OCRAIServiceDefinition, key: String) {
        open(value, key: key, copied: true)
    }

    private func open(_ value: OCRAIServiceDefinition, key: String, copied: Bool) {
        cancelOperations()
        isLoadingDraft = true
        service = value
        self.key = key
        isLoadingDraft = false
        selected = value.id
        isCopyDraft = copied
        baseline = value
        baselineKey = key
        canReadKey = true
    }

    @discardableResult func save(in store: OCRAIServiceStore) -> Bool {
        guard canReadKey else { return false }
        guard needsDepartureConfirmation else { return true }
        do {
            try store.save(service, key: key)
            load(store.services.first { $0.id == service.id }, from: store)
            return true
        } catch {
            invalidateVerification()
            report(error)
            return false
        }
    }

    func verify() {
        guard canVerify, !isVerifying else { return }
        invalidateVerification()
        do {
            let worker = try service.recognizer(key: key)
            isVerifying = true
            verification = Task {
                do {
                    try await OCRAIServiceVerification.verify(worker)
                    guard !Task.isCancelled else { return }
                    succeeded = true
                    message = L10n.text("ocr.verifySuccess")
                } catch {
                    guard !Task.isCancelled else { return }
                    report(error)
                }
                verification = nil
                isVerifying = false
            }
        } catch { report(error) }
    }

    func loadModels(using catalog: AIModelCatalogService = .shared) {
        guard canVerify, !isLoadingModels else { return }
        let config = service.configuration
        let credential = key
        let canUseLocalEndpoint = service.provider == .custom
        isLoadingModels = true
        modelCatalogIssue = nil
        modelCatalogTask = Task { [weak self] in
            do {
                let result = try await catalog.fetchModels(configuration: config, apiKey: credential,
                                                           allowsKeylessLoopback: canUseLocalEndpoint)
                guard let self, !Task.isCancelled else { return }
                self.service.fetchedModels = result.models
                self.modelCatalogIssue = .key("modelCount", .count(result.models.count))
                self.modelCatalogMessageIsError = false
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.modelCatalogIssue = .key("modelCatalogUnavailable")
                self.modelCatalogMessageIsError = true
            }
            self?.modelCatalogTask = nil
            self?.isLoadingModels = false
        }
    }

    func cancelOperations() {
        invalidateVerification()
        cancelModelCatalog()
    }

    private func cancelModelCatalog() {
        modelCatalogTask?.cancel()
        modelCatalogTask = nil
        isLoadingModels = false
        modelCatalogIssue = nil
    }

    private func resetModelCatalog() {
        cancelModelCatalog()
        if !service.fetchedModels.isEmpty { service.fetchedModels = [] }
    }

    func report(_ error: Error) {
        succeeded = false
        message = (error as? TranslationError)?.localizedDescription ?? L10n.text("ocr.servicesError")
    }

    func invalidateVerification() {
        verification?.cancel()
        verification = nil
        isVerifying = false
        message = nil
    }

    func requestDeparture(_ action: @escaping () -> Void) {
        guard departure == nil else { return }
        if needsDepartureConfirmation {
            departure = action
            confirmsDeparture = true
        } else {
            cancelOperations()
            action()
        }
    }

    func finishDeparture(in store: OCRAIServiceStore, saving: Bool) {
        guard !saving || save(in: store) else { cancelDeparture(); return }
        if !saving {
            load(store.services.first { $0.id == selected } ?? store.services.first, from: store)
        }
        let action = departure
        cancelDeparture()
        action?()
    }

    func cancelDeparture() {
        departure = nil
        confirmsDeparture = false
    }
}
