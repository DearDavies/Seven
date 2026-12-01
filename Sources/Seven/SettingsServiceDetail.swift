import SwiftUI

extension SettingsView {
    @ViewBuilder var serviceDetail: some View {
        if let selectedService, let item = model.instance(selectedService) {
            switch item.provider {
            case .dictionary: dictionaryDetail
            case .apple: appleDetail
            case .youdao: youdaoDetail
            case .google: googleDetail
            default: privateKeyDetail
            }
        } else {
            SettingsServiceEmptyState()
        }
    }

    var servicePageHeader: some View {
        SettingsPageHeader(title: model.instance(serviceEditor.value.id)?.displayName ?? serviceEditor.value.provider.title)
    }

    var privateKeyDetail: some View {
        SettingsDetailForm {
            servicePageHeader
        } content: {
            SettingsAIServiceConnectionFields(provider: serviceEditor.value.provider,
                name: $serviceEditor.value.name, key: $serviceEditor.apiKey, keyFocused: $apiKeyFocused,
                baseAddress: $serviceEditor.value.baseAddress, apiStyle: $serviceEditor.value.apiStyle,
                isKeyRevealed: pageFeedback.keyIsRevealed, revealKey: toggleKeyVisibility) {
                SettingsModelRow(text: $serviceEditor.value.model, models: serviceEditor.value.fetchedModels, manualModels: $serviceEditor.value.manualModels,
                                 isLoading: isLoadingModels, fetch: loadModels,
                                 message: modelCatalogMessage, messageIsError: modelCatalogMessageIsError).id(serviceEditor.value.id)
            }
            SettingsGroup() {
                SettingsSegmentedRow(title: L10n.text("mode"), selection: $serviceEditor.value.mode,
                                       explanation: L10n.text("customPromptsReplaceTheDefaultTranslationInstructions"),
                                       options: TranslationMode.allCases.map { ($0, $0 == .custom ? L10n.text("custom") : $0.title) })
                if serviceEditor.value.mode == .custom {
                    SettingsGroup() {
                        SettingsTextRow(title: L10n.text("service.prompt.title"), text: $serviceEditor.value.prompt,
                                        placeholder: L10n.text("service.prompt.example"),
                                        explanation: L10n.text("service.prompt.help"))
                    } footer: {
                        SettingsPromptVariables()
                    }
                }

                SettingsDivider()
                if !reasoningOptions.isEmpty {
                    SettingsFixedPickerRow(title: L10n.text("reasoningEffort"), selection: Binding(
                        get: { serviceEditor.value.reasoningEffort.flatMap { reasoningOptions.contains($0) ? $0 : nil } },
                        set: { serviceEditor.value.reasoningEffort = $0 }
                    ), explanation: L10n.text("theModelDecidesByDefaultHigherSettings"),
                                           options: [(nil, L10n.text("modelDefault"))] + reasoningOptions.map { (Optional($0), $0.title) })
                }
                if !reasoningOptions.isEmpty { SettingsDivider() }
                SettingsServiceTimeoutRow(seconds: $serviceEditor.value.timeoutSeconds)
            }
        }
    }

    private var reasoningOptions: [ReasoningEffort] {
        let config = serviceEditor.value.configuration
        return ServiceReasoning.options(provider: serviceEditor.value.provider, model: serviceEditor.value.model,
                                        style: config.apiStyle)
    }

    var serviceVerificationRow: some View {
        SettingsVerificationRow(isLoading: model.isTestingConfiguration,
                                message: serviceMessage ?? model.configurationTestMessage,
                                succeeded: serviceMessage == nil && model.configurationTestSucceeded,
                                verify: testService, save: { saveServiceDraft() },
                                canSave: serviceEditor.hasChanges,
                                statusMessage: serviceMessageIsError ? nil : serviceMessage)
    }
}
