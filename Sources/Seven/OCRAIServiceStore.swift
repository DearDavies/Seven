import AppKit
import Combine

struct OCRAIServiceDefinition: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var provider: ServiceProvider
    var baseAddress: String
    var apiStyle: ServiceAPIStyle
    var model: String
    var enabled = true
    // Optional on disk so configurations saved by the first trial still decode.
    var savedTimeoutSeconds: Int?
    var timeoutSeconds: Int {
        get { savedTimeoutSeconds ?? 60 }
        set { savedTimeoutSeconds = newValue == 60 ? nil : newValue }
    }

    // OCR defaults use documented image-input models (verified 2026-12-01).
    static let presets: [(provider: ServiceProvider, model: String)] = [
        (.openAI, "gpt-5-mini"),             // developers.openai.com/api/docs/models/gpt-5-mini
        (.claude, "claude-haiku-5-5"),       // platform.claude.com/docs/en/models/overview
        (.gemini, "gemini-3.8-flash"),       // aistudio.google.com/docs/models/gemini-3.8-flash
        (.deepSeek, "deepseek-flash"),      // api-docs.deepseek.com/guides/vision/
        (.miniMax, "MiniMax-M3.1-Flash"),    // platform.minimax.io/docs/api-reference/text-chat-openai
        (.zhipu, "glm-4.6v"),               // docs.bigmodel.cn/cn/guide/models/vlm/glm-4.6v
        (.kimi, "kimi-k3.1-pro"),            // huggingface.co/moonshotai/Kimi-K3.1-Pro
        (.qwen, "qwen3-vl-plus"),            // alibabacloud.com/help/en/model-studio/vision
        (.doubao, "doubao-seed-2-0-lite-260428"), // console.volcengine.com/ark/region:cn-beijing/docs/model-list
        (.openRouter, "openai/gpt-5-mini"),  // openrouter.ai/openai/gpt-5-mini
        (.custom, "")
    ]

    private var catalogModelIDs: [String]?
    private var manualModelIDs: [String]?

    var fetchedModels: [String] {
        get { catalogModelIDs ?? [] }
        set { catalogModelIDs = newValue.isEmpty ? nil : newValue }
    }

    var manualModels: [String] {
        get { manualModelIDs ?? [] }
        set { manualModelIDs = newValue.isEmpty ? nil : newValue }
    }

    init(provider: ServiceProvider) {
        id = UUID()
        self.provider = provider
        name = provider.title
        baseAddress = provider.baseAddress
        apiStyle = provider.apiStyle
        model = Self.presets.first { $0.provider == provider }?.model ?? ""
    }

    init(copying service: ServiceInstance) {
        self.init(provider: service.provider)
        name = service.displayName
        baseAddress = service.baseAddress
        apiStyle = service.apiStyle
        model = service.model
        timeoutSeconds = service.timeoutSeconds
    }

    var configuration: ServiceConfiguration {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        var config = ServiceConfiguration(name: name,
            endpoint: ServiceEndpoint.requestAddress(base: baseAddress, style: apiStyle, model: model),
            model: model, timeoutSeconds: timeoutSeconds, apiStyle: apiStyle)
        config.reasoningProvider = provider
        config.instanceID = "ocr-" + id.uuidString
        return config
    }

    func recognizer(key: String) throws -> AIImageTextRecognizer {
        let config = configuration
        let endpoint = try AIImageTextRecognizer.endpoint(for: config)
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(endpoint.host?.lowercased() ?? "")
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !(local && provider == .custom && (apiStyle == .openAICompatible || apiStyle == .openAIResponses)) {
            throw TranslationError.configuration(.key("enterAnAPIKey"))
        }
        try AIImageTextRecognizer.validateCredential(key, for: config)
        return AIImageTextRecognizer(configuration: config, apiKey: key)
    }
}

@MainActor final class OCRAIServiceStore: ObservableObject {
    static let shared = OCRAIServiceStore(defaults: .standard,
        credentials: FileCredentialStore(directory: FileCredentialStore().directory.appending(path: "OCR")))
    static let storageKey = "ocr.ai.services.v1"

    private struct Library: Codable {
        var services: [OCRAIServiceDefinition] = []
    }
    @Published private var library: Library
    private let defaults: UserDefaults
    private let credentials: any CredentialStoring
    var services: [OCRAIServiceDefinition] { library.services }
    private let savedChanges = PassthroughSubject<Void, Never>()
    var changes: AnyPublisher<Void, Never> { savedChanges.eraseToAnyPublisher() }

    init(defaults: UserDefaults, credentials: any CredentialStoring) {
        self.defaults = defaults
        self.credentials = credentials
        library = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(Library.self, from: $0) } ?? Library()
    }

    func credential(for service: OCRAIServiceDefinition) throws -> String {
        try credentials.read(account: service.configuration.credentialAccount)
    }

    func addService(_ provider: ServiceProvider) throws -> OCRAIServiceDefinition {
        var service = OCRAIServiceDefinition(provider: provider)
        service.name = uniqueName(for: service)
        var next = library
        next.services.append(service)
        try persist(next)
        return service
    }

    private func uniqueName(for service: OCRAIServiceDefinition) -> String {
        let trimmed = service.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? service.provider.title : trimmed
        let names = Set(services.filter { $0.id != service.id }.map(\.name))
        var name = base
        var suffix = 2
        while names.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        return name
    }

    func save(_ service: OCRAIServiceDefinition, key: String) throws {
        var service = service
        service.baseAddress = ServiceEndpoint.normalizedBase(service.baseAddress)
        service.name = uniqueName(for: service)
        _ = try service.recognizer(key: key)
        var next = library
        if let index = next.services.firstIndex(where: { $0.id == service.id }) {
            service.enabled = next.services[index].enabled
            next.services[index] = service
        } else {
            next.services.append(service)
        }
        let encoded = try JSONEncoder().encode(next)
        try credentials.save(key.trimmingCharacters(in: .whitespacesAndNewlines), account: service.configuration.credentialAccount)
        defaults.set(encoded, forKey: Self.storageKey)
        library = next
        savedChanges.send()
    }

    func setEnabled(_ service: OCRAIServiceDefinition, _ enabled: Bool) throws {
        var next = library
        guard let index = next.services.firstIndex(where: { $0.id == service.id }) else { return }
        next.services[index].enabled = enabled
        try persist(next)
    }

    func moveServices(from offsets: IndexSet, to destination: Int) throws {
        var next = library
        guard !offsets.isEmpty, offsets.allSatisfy({ next.services.indices.contains($0) }),
              (0...next.services.count).contains(destination) else { return }
        let moving = offsets.map { next.services[$0] }
        for offset in offsets.reversed() { next.services.remove(at: offset) }
        let insertion = destination - offsets.filter { $0 < destination }.count
        next.services.insert(contentsOf: moving, at: insertion)
        if next.services != services { try persist(next) }
    }

    func requiresDeletionConfirmation(for service: OCRAIServiceDefinition) -> Bool {
        credentials.requiresServiceDeletionConfirmation(account: service.configuration.credentialAccount)
    }

    func delete(_ service: OCRAIServiceDefinition) throws {
        var next = library
        next.services.removeAll { $0.id == service.id }
        let encoded = try JSONEncoder().encode(next)
        try credentials.save("", account: service.configuration.credentialAccount)
        defaults.set(encoded, forKey: Self.storageKey)
        library = next
        savedChanges.send()
    }

    private func persist(_ next: Library) throws {
        defaults.set(try JSONEncoder().encode(next), forKey: Self.storageKey)
        library = next
        savedChanges.send()
    }

    func menuServices() -> [OCRAIService] {
        services.compactMap { service in
            guard service.enabled, let key = try? credential(for: service),
                  let recognizer = try? service.recognizer(key: key),
                  let endpoint = try? AIImageTextRecognizer.endpoint(for: recognizer.configuration),
                  let host = endpoint.host else { return nil }
            let presented = recognizer.configuration
            return OCRAIService(id: service.id, name: service.name, host: host, identity: .init(presented)) { [weak self] in
                guard let self, let current = self.services.first(where: { $0.id == service.id && $0.enabled }) else {
                    throw TranslationError.configuration(.key("thisServiceIsNoLongerAvailableSelect"))
                }
                guard OCRAIService.RequestIdentity(current.configuration) == OCRAIService.RequestIdentity(presented) else {
                    throw TranslationError.configuration(.key("ocr.serviceChanged"))
                }
                return try current.recognizer(key: self.credential(for: current))
            }
        }
    }

    static func copyDraft(_ service: ServiceInstance, from model: TranslationModel) throws -> (OCRAIServiceDefinition, String) {
        guard !service.provider.isBuiltIn else {
            throw TranslationError.configuration(.key("thisServiceIsNoLongerAvailableSelect"))
        }
        return (OCRAIServiceDefinition(copying: service), try model.resolvedCredential(for: service.configuration))
    }
}
