import SwiftUI
import AppKit

extension SettingsView {
    var screenshotPane: some View {
        SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                ShortcutColumnTitles()
                SettingsShortcutRow(title: StatusCommand.capture.title, manager: regionCaptureHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingRegionCaptureShortcut,
                                    menuVisibility: $menuChoices[.capture])
                SettingsShortcutRow(title: StatusCommand.fullScreen.title, manager: fullCaptureHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingFullCaptureShortcut,
                                    menuVisibility: $menuChoices[.fullScreen])
                SettingsShortcutRow(title: StatusCommand.previousArea.title, manager: previousCaptureHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingPreviousCaptureShortcut,
                                    menuVisibility: $menuChoices[.previousArea])
                SettingsShortcutRow(title: StatusCommand.scroll.title, manager: imageEntryShortcuts.scroll,
                                    allManagers: allHotKeyManagers, isRecording: $recordingLongCaptureShortcut,
                                    menuVisibility: $menuChoices[.scroll])
                SettingsShortcutRow(title: L10n.text("openLocalImage2"), manager: imageEntryShortcuts.file,
                                    allManagers: allHotKeyManagers, isRecording: $recordingLocalImageShortcut,
                                    menuVisibility: $menuChoices[.file])
                SettingsShortcutRow(title: StatusCommand.clipboard.title, manager: imageEntryShortcuts.clipboard,
                                    allManagers: allHotKeyManagers, isRecording: $recordingClipboardImageShortcut,
                                    menuVisibility: $menuChoices[.clipboard])
            }
            SettingsGroup(L10n.text("capture.actionsAndDisplay")) {
                SettingsPickerRow(L10n.text("doubleClick"), selection: $screenshotDoubleClick,
                                  explanation: L10n.text("capture.doubleClickHint")) {
                    ForEach(ScreenshotDoubleClickAction.allCases) { Text($0.title).tag($0) }
                }
                SettingsToggleRow(L10n.text("playCaptureSound"), isOn: $screenshotCompletionSound)
                SettingsToggleRow(L10n.text("showCrosshair"), isOn: $showScreenshotCrosshair)
                SettingsToggleRow(L10n.text("showMagnifier"), isOn: $showScreenshotMagnifier)
                SettingsToggleRow(L10n.text("showShadow"), isOn: $screenshotShadowEnabled,
                                  explanation: L10n.text("copiesAndSavedImagesIncludeTheShadow"))
                if screenshotShadowEnabled {
                    SettingsSliderRow(title: L10n.text("capture.shadowIntensity"), value: $screenshotShadowOpacity, range: 0...1,
                                      valueLabel: "\(Int(screenshotShadowOpacity * 100))%", widestValueLabel: "100%")
                    SettingsShadowColorRow(title: L10n.text("capture.shadowColor"), hex: $screenshotShadowColor)
                }
            }
            SettingsGroup(L10n.text("save")) {
                SaveLocationRows(location: $screenshotSaveLocation, folder: $screenshotSaveFolder)
                SettingsPickerRow(L10n.text("saveFormat"),selection:$screenshotSaveFormat,explanation:L10n.text("capture.saveFormatHint")) {ForEach(ScreenshotSaveFormat.available){Text($0.title).tag($0)}}
            }
        }
    }

    var shelfPane: some View {
        SettingsForm {
            if let screenshotShelfPreferences {
                ScreenshotShelfSettings(preferences: screenshotShelfPreferences, store: screenshotShelfPreferences.store)
            }
            SettingsGroup(L10n.text("settings.video")) {
                SettingsNote(text: L10n.text("settings.videoPlaceholder"), multiline: true)
            }
        }
    }

    var screenRecordingPane: some View {
        let microphones = ScreenRecordingMicrophoneDevice.availableDevices()
        let effectiveMicID = microphones.contains(where: { $0.id == screenRecordingMicrophoneDeviceID })
            ? screenRecordingMicrophoneDeviceID
            : ScreenRecordingMicrophoneDevice.systemDefaultID
        let micBinding = Binding<String>(
            get: { effectiveMicID },
            set: { screenRecordingMicrophoneDeviceID = $0 }
        )
        return SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                ShortcutColumnTitles()
                SettingsShortcutRow(title: StatusCommand.record.title, manager: imageEntryShortcuts.record,
                                    allManagers: allHotKeyManagers, isRecording: $recordingScreenRecordingShortcut,
                                    menuVisibility: $menuChoices[.record])
            }
            SettingsGroup(L10n.text("screenRecording.recordingGroup")) {
                SettingsPickerRow(L10n.text("screenRecording.microphoneDevice"), selection: micBinding) {
                    Text(L10n.text("screenRecording.microphoneDevice.default"))
                        .tag(ScreenRecordingMicrophoneDevice.systemDefaultID)
                    ForEach(microphones) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                SettingsToggleRow(L10n.text("screenRecording.showsCursor"), isOn: $screenRecordingShowsCursor)
                SettingsToggleRow(L10n.text("settings.recordingSound"), isOn: $recordingSound)
            }
            SettingsGroup(L10n.text("screenRecording.exportGroup")) {
                SaveLocationRows(location: $recordingLocation, folder: $recordingFolder)
                SettingsPickerRow(L10n.text("screenRecording.mp4Quality"), selection: $screenRecordingMP4Quality) {
                    ForEach(ScreenRecordingMP4Quality.allCases) { tier in
                        Text(tier.title).tag(tier)
                    }
                }
                SettingsPickerRow(L10n.text("screenRecording.frameRate"), selection: $screenRecordingFrameRate) {
                    ForEach(ScreenRecordingFrameRate.allCases) { rate in
                        Text(rate.title).tag(rate)
                    }
                }
                SettingsPickerRow(L10n.text("screenRecording.gifQuality"), selection: $screenRecordingGIFQuality) {
                    ForEach(ScreenRecordingGIFQuality.allCases) { tier in
                        Text(tier.title).tag(tier)
                    }
                }
            }
        }
    }

    var deliveryPane: some View {
        @Bindable var deliveryPreferences = ScreenshotDeliveryPreferences.shared
        return SettingsForm {
            SettingsGroup {
                ScreenshotDeliveryIntroduction()
            }
            SettingsGroup {
                SettingsToggleRow(L10n.text("capture.deliver.enabled"), isOn: $deliveryPreferences.isEnabled)
            }
            SettingsGroup(L10n.text("capture.deliver.setting")) {
                ScreenshotDeliverySettingsRow(preferences: deliveryPreferences)
            }
        }
    }

    var toolbarPane: some View {
        SettingsForm {
            SettingsGroup(L10n.text("annotationTools")) {ForEach(ScreenshotToolbarAction.tools){action in SettingsToolbarRow(action:action,preferences:toolbarPreferences,allManagers:allHotKeyManagers,recordingAction:$recordingToolbarAction)}}
            SettingsGroup(L10n.text("actions")) {
                ForEach(ScreenshotToolbarAction.editableOperations) { action in
                    SettingsToolbarRow(action: action, preferences: toolbarPreferences,
                                       allManagers: allHotKeyManagers, recordingAction: $recordingToolbarAction)
                }
            }
            SettingsGroup(L10n.text("builtInActions")) {
                ForEach(ScreenshotToolbarAction.builtInOperations){action in SettingsToolbarRow(action:action,preferences:toolbarPreferences,allManagers:allHotKeyManagers,recordingAction:$recordingToolbarAction)}
                SettingsToolbarRow(action:.drag,preferences:toolbarPreferences,allManagers:allHotKeyManagers,recordingAction:$recordingToolbarAction)
            }
        }
    }

    var pinPane: some View {
        SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                ShortcutColumnTitles()
                SettingsShortcutRow(title: StatusCommand.closePin.title, manager: closePinHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingClosePinShortcut,
                                    menuVisibility: $menuChoices[.closePin])
                SettingsShortcutRow(title: StatusCommand.closeAllPins.title, manager: closeAllPinsHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingCloseAllPinsShortcut,
                                    menuVisibility: $menuChoices[.closeAllPins])
                SettingsShortcutRow(title: StatusCommand.togglePins.title, manager: pinVisibilityHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingPinVisibilityShortcut,
                                    menuVisibility: $menuChoices[.togglePins])
                SettingsShortcutRow(title: StatusCommand.pin.title, manager: clipboardPinHotKeyManager,
                                    allManagers: allHotKeyManagers, isRecording: $recordingClipboardPinShortcut,
                                    explanation: L10n.text("supportsImagesAndTextImagesTakePriority"),
                                    menuVisibility: $menuChoices[.pin])
            }
            SettingsGroup(L10n.text("capture.actionsAndDisplay")) {
                SettingsPickerRow(L10n.text("zoom"), selection: $pinZoomWheel) {
                    ForEach(ScreenshotPinWheel.available(excluding: pinOpacityWheel)) { choice in Text(choice.title).tag(choice) }
                }
                SettingsPickerRow(L10n.text("opacity"), selection: $pinOpacityWheel) {
                    ForEach(ScreenshotPinWheel.available(excluding: pinZoomWheel)) { choice in Text(choice.title).tag(choice) }
                }
                SettingsToggleRow(L10n.text("pin.selectText"), isOn: $pinTextSelection,
                                  explanation: L10n.text("pin.selectText.detail"))
                SettingsToggleRow(L10n.text("showShadow"), isOn: $pinShadowEnabled,
                                  explanation: L10n.text("changesOnlyOnScreenAppearanceCopiesAnd"))
                if pinShadowEnabled {
                    SettingsSliderRow(title: L10n.text("capture.shadowIntensity"), value: $pinShadowOpacity, range: 0...1,
                                      valueLabel: "\(Int(pinShadowOpacity * 100))%", widestValueLabel: "100%")
                    SettingsShadowColorRow(title: L10n.text("capture.shadowColor"), hex: $pinShadowColor)
                }
            }
        }
    }

    var aboutPane: some View {
        SettingsForm(header: { SettingsAboutSummary() }) {
            SettingsGroup {
                SettingsButtonRow(L10n.format("version", SettingsAboutSummary.version), explanation: updateStatus) {
                    Button(L10n.text("about.checkForUpdates"), action: updater.checkForUpdates)
                        .disabled(!updater.canCheckForUpdates)
                }
                SettingsButtonRow(L10n.text("about.whatsNew")) {
                    Button(L10n.text("open")) { NSWorkspace.shared.open(updater.releaseNotesURL) }
                }
                SettingsToggleRow(L10n.text("about.automaticDownloads"), isOn: $updater.automaticDownloadsEnabled)
                SettingsToggleRow(
                    L10n.text("about.crashReports"),
                    isOn: crashAnalytics.availability == .supported ? $crashAnalytics.isEnabled : .constant(false),
                    explanation: crashReportsExplanation
                )
                .disabled(crashAnalytics.availability != .supported)
                SettingsButtonRow("GitHub") {
                    Link(L10n.text("about.openGitHub"), destination: AppUpdateConfiguration.repositoryURL)
                }
            }
        }
    }

    private var updateStatus: String? {
        switch updater.availability {
        case .development: return L10n.text("about.developmentUpdatesUnavailable")
        case .unconfigured: return L10n.text("about.updatesUnconfigured")
        case .supported:
            if updater.isChecking { return L10n.text("about.checkingForUpdates") }
            return nil
        }
    }

    private var crashReportsExplanation: String {
        switch crashAnalytics.availability {
        case .supported: return L10n.text("about.crashReportsDescription")
        case .development: return L10n.text("about.crashReportsDevelopmentUnavailable")
        case .unconfigured: return L10n.text("about.crashReportsUnconfigured")
        }
    }
}

/// Screenshot and recording save rows share layout but keep their own stored location and folder.
private struct SaveLocationRows: View {
    @Binding var location: ScreenshotSaveLocation
    @Binding var folder: String

    var body: some View {
        SettingsPickerRow(L10n.text("saveLocation"), selection: $location) {
            ForEach(ScreenshotSaveLocation.allCases) { Text($0.title).tag($0) }
        }
        // Write the previous choice back on cancel so the native menu never keeps showing an unsaved option.
        .onChange(of: location) { oldValue, newValue in
            if newValue == .folder, !chooseFolder() { location = oldValue }
        }
        if location == .folder {
            SettingsFolderRow(path: folder) { _ = chooseFolder() }
        }
    }

    private func chooseFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if !folder.isEmpty { panel.directoryURL = URL(filePath: folder, directoryHint: .isDirectory) }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        folder = url.fileSystemPath
        return true
    }
}
