import SwiftUI
import AppKit

extension SettingsView {
    var screenshotPane: some View {
        SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                SettingsShortcutRow(title:L10n.text("screenshot"),manager:regionCaptureHotKeyManager,allManagers:allHotKeyManagers,isRecording:$recordingRegionCaptureShortcut)
                SettingsShortcutRow(title:L10n.text("captureFullScreen"),manager:fullCaptureHotKeyManager,allManagers:allHotKeyManagers,isRecording:$recordingFullCaptureShortcut)
                SettingsShortcutRow(title:L10n.text("capture.previousArea"),manager:previousCaptureHotKeyManager,allManagers:allHotKeyManagers,isRecording:$recordingPreviousCaptureShortcut)
                SettingsShortcutRow(title:L10n.text("scrollingScreenshot"),manager:imageEntryShortcuts.scroll,allManagers:allHotKeyManagers,isRecording:$recordingLongCaptureShortcut)
                SettingsShortcutRow(title:L10n.text("openLocalImage2"),manager:imageEntryShortcuts.file,allManagers:allHotKeyManagers,isRecording:$recordingLocalImageShortcut)
                SettingsShortcutRow(title:L10n.text("openClipboardImage"),manager:imageEntryShortcuts.clipboard,allManagers:allHotKeyManagers,isRecording:$recordingClipboardImageShortcut)
                if let screenshotShelfPreferences, let screenshotShelfHotKey {
                    ScreenshotShelfShortcutRow(preferences: screenshotShelfPreferences, manager: screenshotShelfHotKey,
                                               allManagers: allHotKeyManagers)
                }
            }
            SettingsGroup(L10n.text("save")) {
                SettingsPickerRow(L10n.text("saveLocation"),selection:$screenshotSaveLocation) {ForEach(ScreenshotSaveLocation.allCases){Text($0.title).tag($0)}}
                if screenshotSaveLocation == .folder {
                    SettingsFolderRow(path:screenshotSaveFolder) {_ = chooseScreenshotSaveFolder()}
                }
                SettingsPickerRow(L10n.text("saveFormat"),selection:$screenshotSaveFormat,explanation:L10n.text("pngPreservesTransparencyJPGUsesAWhite")) {ForEach(ScreenshotSaveFormat.available){Text($0.title).tag($0)}}
            }
            SettingsGroup(L10n.text("shadow"),description:L10n.text("copiesAndSavedImagesIncludeTheShadow")) {
                SettingsToggleRow(L10n.text("showShadow"),isOn:$screenshotShadowEnabled)
                if screenshotShadowEnabled {
                    SettingsSliderRow(title: L10n.text("intensity"), value: $screenshotShadowOpacity, range: 0...1,
                                      valueLabel: "\(Int(screenshotShadowOpacity * 100))%", widestValueLabel: "100%")
                    SettingsShadowColorRow(title:L10n.text("color"),hex:$screenshotShadowColor)
                }
            }
            if let screenshotShelfPreferences {
                ScreenshotShelfSettings(preferences: screenshotShelfPreferences, store: screenshotShelfPreferences.store)
            }
            SettingsGroup(L10n.text("captureAids")) {
                SettingsToggleRow(L10n.text("playCaptureSound"),isOn:$screenshotCompletionSound)
                SettingsToggleRow(L10n.text("showCrosshair"),isOn:$showScreenshotCrosshair)
                SettingsToggleRow(L10n.text("showMagnifier"),isOn:$showScreenshotMagnifier)
                SettingsToggleRow(L10n.text("showScreenshotShortcuts"),isOn:$showScreenshotHints,explanation:L10n.text("showsAShortcutCardInTheLower"))
            }
            SettingsGroup(L10n.text("actions")) {
                smartSelectionToggle($smartSelectionEnabled)
                SettingsPickerRow(L10n.text("doubleClick"),selection:$screenshotDoubleClick) {ForEach(ScreenshotDoubleClickAction.allCases){Text($0.title).tag($0)}}
            }
        }.onChange(of:screenshotSaveLocation) {oldValue,newValue in
            if newValue == .folder,!chooseScreenshotSaveFolder() {screenshotSaveLocation=oldValue}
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
        let countdownBinding = Binding<ScreenRecordingCountdownDuration>(
            get: { ScreenRecordingCountdownDuration(rawValue: screenRecordingCountdownSeconds) ?? .off },
            set: { picked in
                screenRecordingCountdownSeconds = picked.rawValue
                ScreenRecordingPreferences().countdownDuration = picked
            }
        )
        return SettingsForm {
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                SettingsShortcutRow(
                    title: L10n.text("screenRecording.title"),
                    manager: imageEntryShortcuts.record,
                    allManagers: allHotKeyManagers,
                    isRecording: $recordingScreenRecordingShortcut
                )
            }
            SettingsGroup(L10n.text("screenRecording.recordingGroup")) {
                SettingsPickerRow(L10n.text("screenRecording.countdown"), selection: countdownBinding) {
                    ForEach(ScreenRecordingCountdownDuration.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                SettingsPickerRow(L10n.text("screenRecording.microphoneDevice"), selection: micBinding) {
                    Text(L10n.text("screenRecording.microphoneDevice.default"))
                        .tag(ScreenRecordingMicrophoneDevice.systemDefaultID)
                    ForEach(microphones) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                SettingsToggleRow(L10n.text("screenRecording.showsCursor"), isOn: $screenRecordingShowsCursor)
                SettingsToggleRow(L10n.text("screenRecording.showsClickRipple"), isOn: $screenRecordingShowsClickRipple)
                SettingsToggleRow(
                    L10n.text("screenRecording.showsKeystrokes"),
                    isOn: $screenRecordingShowsKeystrokes,
                    explanation: L10n.text("screenRecording.showsKeystrokes.detail")
                )
            }
            SettingsGroup(L10n.text("screenRecording.exportGroup")) {
                SettingsPickerRow(L10n.text("screenRecording.frameRate"), selection: $screenRecordingFrameRate) {
                    ForEach(ScreenRecordingFrameRate.allCases) { rate in
                        Text(rate.title).tag(rate)
                    }
                }
                SettingsPickerRow(L10n.text("screenRecording.mp4Quality"), selection: $screenRecordingMP4Quality) {
                    ForEach(ScreenRecordingMP4Quality.allCases) { tier in
                        Text(tier.title).tag(tier)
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


    @discardableResult private func chooseScreenshotSaveFolder()->Bool {
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false;panel.canCreateDirectories=true
        if !screenshotSaveFolder.isEmpty {panel.directoryURL=URL(filePath: screenshotSaveFolder, directoryHint: .checkFileSystem)}
        guard panel.runModal() == .OK,let url=panel.url else{return false}
        screenshotSaveFolder=url.fileSystemPath;return true
    }
    var toolbarPane:some View {
        @Bindable var deliveryPreferences = ScreenshotDeliveryPreferences.shared
        return SettingsForm {
            SettingsGroup(L10n.text("capture.deliver.group"), description: L10n.text("capture.deliver.explanation")) {
                SettingsToggleRow(L10n.text("capture.deliver.enabled"), isOn: $deliveryPreferences.isEnabled)
                ScreenshotDeliverySettingsRow(preferences: deliveryPreferences)
                    .disabled(!deliveryPreferences.isEnabled)
            }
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
            SettingsGroup(L10n.text("defaultShadow"),description:L10n.text("changesOnlyOnScreenAppearanceCopiesAnd")) {
                SettingsToggleRow(L10n.text("showShadow"),isOn:$pinShadowEnabled)
                if pinShadowEnabled {
                    SettingsSliderRow(title: L10n.text("intensity"), value: $pinShadowOpacity, range: 0...1,
                                      valueLabel: "\(Int(pinShadowOpacity * 100))%", widestValueLabel: "100%")
                    SettingsShadowColorRow(title:L10n.text("color"),hex:$pinShadowColor)
                }
            }
            SettingsGroup(L10n.text("keyboardShortcuts")) {
                SettingsShortcutRow(title:L10n.text("closePin"),manager:closePinHotKeyManager,allManagers:allHotKeyManagers,isRecording:$recordingClosePinShortcut)
                SettingsShortcutRow(title:L10n.text("closeAllPins"),manager:closeAllPinsHotKeyManager,allManagers:allHotKeyManagers,isRecording:$recordingCloseAllPinsShortcut)
                SettingsShortcutRow(title: L10n.text("showOrHideAllPins"), manager: pinVisibilityHotKeyManager, allManagers: allHotKeyManagers, isRecording: $recordingPinVisibilityShortcut)
                SettingsPickerRow(L10n.text("zoom"), selection: $pinZoomWheel) {
                    ForEach(ScreenshotPinWheel.available(excluding: pinOpacityWheel)) { choice in Text(choice.title).tag(choice) }
                }
                SettingsPickerRow(L10n.text("opacity"), selection: $pinOpacityWheel) {
                    ForEach(ScreenshotPinWheel.available(excluding: pinZoomWheel)) { choice in Text(choice.title).tag(choice) }
                }
                SettingsShortcutRow(title: L10n.text("pinFromClipboard"), manager: clipboardPinHotKeyManager, allManagers: allHotKeyManagers, isRecording: $recordingClipboardPinShortcut, explanation: L10n.text("supportsImagesAndTextImagesTakePriority"))
            }
            SettingsGroup {
                SettingsToggleRow(L10n.text("pin.selectText"), isOn: $pinTextSelection, explanation: L10n.text("pin.selectText.detail"))
            }
        }
    }

    var historyPane: some View {
        SettingsForm {
            SettingsGroup {
                SettingsToggleRow(L10n.text("saveHistory"), isOn: $history.isEnabled)
                SettingsFixedPickerRow(
                    title: L10n.text("history.retention"),
                    selection: $history.retention,
                    options: HistoryRetention.allCases.map { ($0, $0.title) }
                )
                SettingsButtonRow(L10n.text("history.title")) { Button(L10n.text("open")) { model.openHistory() } }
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
