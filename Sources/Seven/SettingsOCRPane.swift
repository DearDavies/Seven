import SwiftUI

extension SettingsView {
    var ocrPane:some View {
        SettingsForm {
            SettingsGroup(L10n.text("ocr.actionsAndFeedback")) {
                smartSelectionToggle($ocrSmartSelectionEnabled)
                SettingsToggleRow(L10n.text("playSilentOCRCompletionSound"), isOn: $silentOCRCompletionSound)
            }
            OCRRecognitionSettings()
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                ForEach(OCRMode.allCases){mode in
                    SettingsShortcutRow(title:mode.title,manager:ocrShortcuts.manager(mode),allManagers:allHotKeyManagers,
                        isRecording:Binding(get:{recordingOCRMode==mode},set:{recordingOCRMode=$0 ? mode:nil}),explanation:mode.explanation)
                }
                SettingsShortcutRow(title: L10n.text("clipboardOCR"), manager: ocrShortcuts.clipboard, allManagers: allHotKeyManagers, isRecording: $recordingClipboardOCRShortcut)
                SettingsShortcutRow(title: L10n.text("localImageOCR"), manager: ocrShortcuts.file, allManagers: allHotKeyManagers, isRecording: $recordingFileOCRShortcut)
                SettingsShortcutRow(title: L10n.text("openOCRWindow"), manager: ocrShortcuts.openWindow, allManagers: allHotKeyManagers, isRecording: $recordingOpenOCRShortcut)
            }
        }
    }
}

private struct OCRRecognitionSettings: View {
    @AppStorage(OCRPreferences.recognizeQR.rawValue) private var recognizeQR = OCRPreferences.defaultEnabled
    @AppStorage(OCRPreferences.autoCopyResult.rawValue) private var autoCopyResult = OCRPreferences.defaultEnabled
    @AppStorage(OCRPreferences.selectOriginalText.rawValue) private var selectOriginalText = OCRPreferences.defaultEnabled

    var body: some View {
        SettingsGroup(L10n.text("ocr.recognitionAndResults")) {
            SettingsToggleRow(L10n.text("ocr.recognizeQR"), isOn: $recognizeQR)
            SettingsToggleRow(L10n.text("ocr.autoCopyResult"), isOn: $autoCopyResult)
            SettingsToggleRow(L10n.text("ocr.selectOriginalText"), isOn: $selectOriginalText,
                              explanation: L10n.text("ocr.selectOriginalText.detail"))
        }
    }
}
