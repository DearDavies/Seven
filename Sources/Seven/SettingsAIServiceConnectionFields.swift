import SwiftUI

struct SettingsAIServiceConnectionFields<ModelPicker: View>: View {
    let provider: ServiceProvider
    @Binding var name: String
    @Binding var key: String
    @Binding var keyFocused: Bool
    @Binding var baseAddress: String
    @Binding var apiStyle: ServiceAPIStyle
    let isKeyRevealed: Bool
    let revealKey: () -> Void
    @ViewBuilder var modelPicker: ModelPicker

    var body: some View {
        SettingsGroup {
            SettingsInputRow(title: L10n.text("name"), text: $name,
                             onSubmit: finishName, onEndEditing: finishName)
            SettingsKeyRow(title: "API Key", text: $key, focused: $keyFocused,
                           isRevealed: isKeyRevealed, reveal: revealKey, onSubmit: {})
            SettingsInputRow(title: L10n.text("baseURL"), text: $baseAddress,
                             placeholder: "https://api.example.com/v1",
                             explanation: L10n.text("usesTheOfficialEndpointByDefaultYou"),
                             onSubmit: normalizeAddress,
                             reset: provider.baseAddress.isEmpty ? nil : { baseAddress = provider.baseAddress },
                             defaultValue: provider.baseAddress, onEndEditing: normalizeAddress)
                .onChange(of: baseAddress) { _, value in
                    if let base = ServiceEndpoint.pastedBase(value) {
                        if provider == .openAI, let style = ServiceEndpoint.pastedOpenAIStyle(value) { apiStyle = style }
                        baseAddress = base
                    }
                }
            if provider == .custom {
                SettingsFixedPickerRow(title: L10n.text("apiFormat"), selection: $apiStyle,
                                       options: ServiceAPIStyle.allCases.map { ($0, $0.title) })
            }
            modelPicker
            SettingsDivider()
        } footer: {
            if provider == .doubao {
                SettingsNote(text: L10n.text("copyTheModelIDFromTheInference"))
            }
        }
    }

    private func finishName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmed.isEmpty ? provider.title : trimmed
    }

    private func normalizeAddress() {
        baseAddress = ServiceEndpoint.normalizedBase(baseAddress)
    }
}

struct SettingsServiceTimeoutRow: View {
    @Binding var seconds: Int

    var body: some View {
        SettingsFixedPickerRow(title: L10n.text("timeout"), selection: $seconds,
                               explanation: L10n.text("requestsEndIfTheyExceedTheSelected"),
                               options: options)
    }

    private var options: [(Int, String)] {
        let standard = [30, 60, 120, 300]
        let current = standard.contains(seconds) ? [] : [(seconds, L10n.format("secondsCurrent", String(describing: seconds)))]
        return current + standard.map { ($0, L10n.format("timeoutSeconds", Int64($0))) }
    }
}
