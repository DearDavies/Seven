import Foundation

extension TranslationModel {
    func imageTranslationPlan(using choice: TranslationProviderID? = nil) throws -> ImageTranslationPlan {
        let selected = if let choice {
            serviceInstances.first { $0.id == choice }
        } else {
            serviceInstances.first
        }
        guard let first = selected else {
            if choice != nil {
                throw TranslationError.configuration(.key("thisServiceIsNoLongerAvailableSelect"))
            }
            throw TranslationError.configuration(.key("imageTranslation.noService"))
        }
        guard first.enabled else {
            throw TranslationError.configuration(.key("imageTranslation.disabledService", .text(first.displayName)))
        }
        let engine: ImageTranslationPlan.Engine
        switch first.provider {
        case .dictionary:
            throw TranslationError.configuration(.key("imageTranslation.dictionaryService"))
        case .apple:
            guard #available(macOS 15, *) else {
                throw TranslationError.configuration(.key("imageTranslation.appleUnavailable"))
            }
            engine = .apple(appleAvailability)
        case .google, .youdao:
            let online = first.provider == .google ? googleService : youdaoService
            engine = .text { text, source, target in
                try await online.translate(.init(text: text, source: source, target: target)).text
            }
        default:
            var configuration = first.configuration
            configuration.mode = .translate
            let fixedConfiguration = configuration
            _ = try fixedConfiguration.validatedURL()
            let key = try resolvedCredential(for: fixedConfiguration)
            if first.provider != .custom, key.isEmpty {
                throw TranslationError.configuration(.key("enterAnAPIKey"))
            }
            engine = .text { [service, primaryLanguage] text, source, target in
                try await service.translateStream(.init(
                    text: text, source: source, target: target, configuration: fixedConfiguration,
                    apiKey: key, firstLanguage: primaryLanguage, translatesImageText: true
                )) { _ in }
            }
        }
        return ImageTranslationPlan(
            service: first.id, serviceName: first.displayName, engine: engine,
            source: requestSource, target: target, primary: primaryLanguage, secondary: secondaryLanguage
        )
    }
}
