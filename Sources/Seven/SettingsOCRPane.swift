import SwiftUI

extension SettingsView {
    var ocrPane:some View {
        SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                ShortcutColumnTitles()
                ForEach(OCRMode.allCases) { mode in
                    let command: StatusCommand = mode == .standard ? .ocr : .silentOCR
                    SettingsShortcutRow(title: mode.title, manager: ocrShortcuts.manager(mode), allManagers: allHotKeyManagers,
                                        isRecording: Binding(get: { recordingOCRMode == mode }, set: { recordingOCRMode = $0 ? mode : nil }),
                                        explanation: mode.explanation, menuVisibility: $menuChoices[command])
                }
                SettingsShortcutRow(title: StatusCommand.clipboardOCR.title, manager: ocrShortcuts.clipboard,
                                    allManagers: allHotKeyManagers, isRecording: $recordingClipboardOCRShortcut,
                                    menuVisibility: $menuChoices[.clipboardOCR])
                SettingsShortcutRow(title: StatusCommand.fileOCR.title, manager: ocrShortcuts.file,
                                    allManagers: allHotKeyManagers, isRecording: $recordingFileOCRShortcut,
                                    menuVisibility: $menuChoices[.fileOCR])
                SettingsShortcutRow(title: StatusCommand.ocrWindow.title, manager: ocrShortcuts.openWindow,
                                    allManagers: allHotKeyManagers, isRecording: $recordingOpenOCRShortcut,
                                    menuVisibility: $menuChoices[.ocrWindow])
            }
            OCRRecognitionSettings()
        }
    }
}

private struct OCRRecognitionSettings: View {
    @AppStorage(OCRMode.silentCompletionSoundKey) private var silentOCRCompletionSound = OCRMode.defaultSilentCompletionSound
    @AppStorage(OCRPreferences.recognizeQR.rawValue) private var recognizeQR = OCRPreferences.defaultEnabled
    @AppStorage(OCRPreferences.autoCopyResult.rawValue) private var autoCopyResult = OCRPreferences.defaultEnabled
    @AppStorage(OCRPreferences.selectOriginalText.rawValue) private var selectOriginalText = OCRPreferences.defaultEnabled

    var body: some View {
        SettingsGroup(L10n.text("ocr.recognitionAndResults")) {
            SettingsToggleRow(L10n.text("ocr.recognizeQR"), isOn: $recognizeQR)
            SettingsToggleRow(L10n.text("ocr.autoCopyResult"), isOn: $autoCopyResult)
            SettingsToggleRow(L10n.text("ocr.selectOriginalText"), isOn: $selectOriginalText,
                              explanation: L10n.text("ocr.selectOriginalText.detail"))
            SettingsToggleRow(L10n.text("playSilentOCRCompletionSound"), isOn: $silentOCRCompletionSound)
        }
    }
}
