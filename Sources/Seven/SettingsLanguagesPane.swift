import SwiftUI
import AppKit

extension SettingsView {
    var translationPane: some View {
        SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                ShortcutColumnTitles()
                SettingsShortcutRow(title: StatusCommand.replace.title, manager: replacementHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingReplacementShortcut,
                                    explanation: L10n.text("replaceTextWithItsTranslationInsideAnother"),
                                    explanationHelp: L10n.text("sevenReplacesSelectedTextOrTheEntire"),
                                    menuVisibility: $menuChoices[.replace])
                SettingsShortcutRow(title: StatusCommand.input.title, manager: inputHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingInputShortcut,
                                    menuVisibility: $menuChoices[.input])
                SettingsShortcutRow(title: StatusCommand.selection.title, manager: hotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingShortcut,
                                    menuVisibility: $menuChoices[.selection])
                SettingsShortcutRow(title: StatusCommand.translateScreenshot.title, manager: screenshotHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingScreenshotShortcut,
                                    menuVisibility: $menuChoices[.translateScreenshot])
                SettingsShortcutRow(title: StatusCommand.translateImage.title, manager: imageTranslationHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingImageTranslationShortcut,
                                    menuVisibility: $menuChoices[.translateImage])
                SettingsShortcutRow(title: L10n.text("history.open"), manager: historyHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingHistoryShortcut,
                                    menuVisibility: $menuChoices[.history])
            }
            if let selectionBubblePreferences {
                SelectionBubbleSettingsSection(preferences: selectionBubblePreferences)
            }
            SettingsGroup(StatusCommand.replace.title) {
                SettingsServiceMenuRow(title: L10n.text("imageTranslation.translationService")) {
                    SettingsServiceMenu(
                        title: L10n.text("imageTranslation.translationService"),
                        selection: Binding(
                            get: { model.inputReplacementService },
                            set: { model.setInputReplacementService($0) }
                        ),
                        items: inputReplacementServiceMenuItems
                    )
                }
            }
            SettingsGroup(L10n.text("automaticTargetLanguage")) {
                SettingsPickerRow(L10n.text("detectionMethod"), selection: $model.languageDetectionMode) {
                    ForEach(LanguageDetectionMode.allCases) { Text($0.title).tag($0) }
                }
                SettingsLanguagePickerRow(title: L10n.text("firstLanguage"), model: model, selection: Binding(get: { model.primaryLanguage }, set: model.setPrimaryLanguage),
                                          titleNote: L10n.text("whenTheTargetIsSetToChoose"))
                SettingsLanguagePickerRow(title: L10n.text("secondLanguage"), model: model, selection: Binding(get: { model.secondaryLanguage }, set: model.setSecondaryLanguage))
            }
            SettingsGroup(L10n.text("window")) {
                SettingsToggleRow(L10n.text("clearTranslationWhenOpeningWindow"), isOn: $model.clearTranslationOnDismiss)
                SettingsToggleRow(L10n.text("translation.markdown.setting"), isOn: $model.rendersCustomResultsAsMarkdown)
                SettingsPickerRow(L10n.text("windowPosition"), selection: $panelPlacement) {
                    ForEach(PanelPlacementMode.allCases) { Text($0.title).tag($0) }
                }
                .help(L10n.text("windowPositionDescription"))
                SettingsSliderRow(
                    title: L10n.text("maximumInputHeight"),
                    value: Binding(
                        get: { Double(model.inputMaximumHeight) },
                        set: { model.setInputMaximumHeight(Int($0.rounded())) }
                    ),
                    range: Double(TranslationWindowLayoutPreferences.minimumInputMaximumHeight)...Double(TranslationWindowLayoutPreferences.maximumInputMaximumHeight),
                    valueLabel: L10n.format("approximateLineCount", Int64(approximateInputLineCount)),
                    explanation: L10n.text("maximumInputHeightDescription"),
                    widestValueLabel: L10n.format("approximateLineCount", Int64(maximumApproximateInputLineCount))
                )
                .help(L10n.text("theInputGrowsWithYourTextIt"))
                SettingsSliderRow(
                    title: L10n.text("maximumWindowHeight"),
                    value: Binding(
                        get: { model.maximumWindowHeightRatio },
                        set: { model.setMaximumWindowHeightRatio($0) }
                    ),
                    range: TranslationWindowLayoutPreferences.minimumWindowHeightRatio...TranslationWindowLayoutPreferences.maximumWindowHeightRatio,
                    valueLabel: model.maximumWindowHeightRatio.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale)),
                    explanation: L10n.text("maximumWindowHeightDescription"),
                    accessibilityValueLabel: L10n.format("ofScreenHeight", String(Int((model.maximumWindowHeightRatio * 100).rounded())))
                )
            }
            SettingsGroup(L10n.text("settings.historyAndFavorites")) {
                SettingsToggleRow(L10n.text("saveHistory"), isOn: $history.isEnabled)
                if history.isEnabled {
                    SettingsFixedPickerRow(
                        title: L10n.text("history.retention"),
                        selection: $history.retention,
                        options: HistoryRetention.allCases.map { ($0, $0.title) }
                    )
                }
            }
            SettingsGroup(L10n.text("favoriteLanguages")) {
                SettingsCommonLanguages(model: model)
            }
        }
    }
    private var inputReplacementServiceMenuItems: [SettingsServiceMenuItem<TranslationProviderID?>] {
        var items: [SettingsServiceMenuItem<TranslationProviderID?>] = [
            .option(nil, L10n.text("imageTranslation.firstService"))
        ]
        let candidates = model.inputReplacementServiceCandidates
        let unavailableSelection: TranslationProviderID? = {
            guard let selected = model.inputReplacementService,
                  !candidates.contains(where: { $0.id == selected }) else { return nil }
            return selected
        }()
        if !candidates.isEmpty || unavailableSelection != nil {
            items.append(.separator)
        }
        for service in candidates {
            items.append(.option(service.id, service.displayName))
        }
        if let unavailableSelection {
            let name = model.instance(unavailableSelection)?.displayName ?? L10n.text("service")
            items.append(.option(unavailableSelection, L10n.format("inputReplacement.serviceUnavailableLabel", name)))
        }
        return items
    }

    private var approximateInputLineCount: Int {
        Self.approximateInputLineCount(maximumHeight: model.inputMaximumHeight, fontSize: CGFloat(contentFontSize.points))
    }

    private var maximumApproximateInputLineCount: Int {
        Self.approximateInputLineCount(
            maximumHeight: TranslationWindowLayoutPreferences.maximumInputMaximumHeight,
            fontSize: CGFloat(ContentFontSize.range.lowerBound)
        )
    }

    static func approximateInputLineCount(maximumHeight: Int, fontSize: CGFloat) -> Int {
        let lineHeight = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: fontSize))
        return max(1, Int(((CGFloat(maximumHeight) - Design.Space.m * 2) / lineHeight).rounded()))
    }
}
