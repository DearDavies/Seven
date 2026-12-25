import SwiftUI

extension SettingsView {
    var youdaoDetail: some View {
        SettingsDetailForm {
            servicePageHeader
        } content: {
            SettingsGroup(L10n.text("dictionaryContent")) {
                SettingsToggleRow(L10n.text("pronunciationAndAudio"), isOn: $model.youdaoShowsPronunciations, explanation: L10n.text("usAndUKPronunciationsWithSeparatePlayback"))
                SettingsDivider()
                SettingsToggleRow(L10n.text("definitions"), isOn: $model.youdaoShowsDefinitions, explanation: L10n.text("examTagsDefinitionsByPartOfSpeech"))
                SettingsDivider()
                SettingsToggleRow(L10n.text("webPhrases"), isOn: $model.youdaoShowsPhrases)
                SettingsDivider()
                SettingsToggleRow(L10n.text("bilingualExamples"), isOn: $model.youdaoShowsExamples, explanation: L10n.text("showEnglishExamplesWithTheirChineseTranslations"))
            }
        }
    }

    var appleDetail: some View {
        SettingsDetailForm {
            servicePageHeader
        } content: {
            SettingsGroup() {
                SettingsStatusActionRow(title: "", status: L10n.text(appleTranslationAvailable ? "onDeviceTranslationLanguagePacksAreRequired" : "requiresMacOS15OrLater")) {
                    Button(L10n.text("manageDownloadedLanguages")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension?translation")!)
                    }
                }
            }
        }
    }

    var googleDetail: some View {
        SettingsDetailForm {
            servicePageHeader
        } content: {
            SettingsGroup() {
                SettingsNote(text: L10n.text("translateTextWithoutAnAPIKey"))
            }
        }
    }

    var appleTranslationAvailable: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }
}
