import SwiftUI
import AppKit
import Combine
import CoreGraphics
import Observation

/// One-shot feedback for the current settings pane, held separately from saved configuration and system state.
@MainActor @Observable
final class SettingsPageFeedback {
    enum ServiceOperation {
        case saved
        case failed(LocalizedMessage)

        var message: LocalizedMessage {
            switch self {
            case .saved: return .key("saved")
            case .failed(let message): return message
            }
        }

        var isError: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    var serviceOperation: ServiceOperation?
    var keyIsRevealed = false

    func clear() {
        serviceOperation = nil
        keyIsRevealed = false
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case translation, service, speech, history, screenshot, screenRecording, pin, toolbar, ocr, ocrService, general, about
#if DEBUG || SEVEN_DEVELOPMENT
    case diagnostics
#endif

    var id: Self { self }
    var title: String {
        switch self {
        case .translation: return L10n.text("translationSettings")
        case .service: return L10n.text("translationServices")
        case .speech: return L10n.text("textToSpeech")
        case .history: return L10n.text("history.title")
        case .screenshot: return L10n.text("screenshotSettings")
        case .screenRecording: return L10n.text("screenRecording.settingsTitle")
        case .pin: return L10n.text("pinnedImages")
        case .toolbar: return L10n.text("toolbar")
        case .ocr: return L10n.text("ocrSettings")
        case .ocrService: return L10n.text("ocr.servicesTitle")
        case .general: return L10n.text("generalSettings")
        case .about: return L10n.text("about")
#if DEBUG || SEVEN_DEVELOPMENT
        case .diagnostics: return L10n.text("diagnostics")
#endif
        }
    }
    private static let serviceIconTint = Color(red: 0.05, green: 0.54, blue: 0.73)

    var sidebarIcon: SettingsSidebarIcon {
        switch self {
        case .translation:
            return SettingsSidebarIcon(
                "character.book.closed.fill",
                tint: .blue,
                darkTint: Color(red: 0.12, green: 0.48, blue: 0.79),
                symbolSize: Design.Settings.sidebarLargeSymbolSize
            )
        case .service:
            return SettingsSidebarIcon("globe", tint: Self.serviceIconTint)
        case .speech:
            return SettingsSidebarIcon("speaker.wave.2.fill", tint: Color(red: 0.57, green: 0.25, blue: 0.81))
        case .history:
            return SettingsSidebarIcon("clock.fill", tint: .indigo, darkTint: Color(red: 0.36, green: 0.32, blue: 0.70))
        case .screenshot:
            return SettingsSidebarIcon("camera.viewfinder", tint: Color(red: 0.10, green: 0.55, blue: 0.36))
        case .screenRecording:
            return SettingsSidebarIcon("record.circle.fill", tint: .red)
        case .pin:
            return SettingsSidebarIcon("pin.fill", tint: Color(red: 0.82, green: 0.30, blue: 0.31),
                                       symbolSize: Design.Settings.sidebarLargeSymbolSize)
        case .toolbar:
            return SettingsSidebarIcon("slider.horizontal.3", tint: Color(red: 0.07, green: 0.53, blue: 0.53))
        case .ocrService:
            return SettingsSidebarIcon("server.rack", tint: Self.serviceIconTint)
        case .ocr:
            return SettingsSidebarIcon("text.viewfinder", tint: Color(red: 0.80, green: 0.41, blue: 0.12))
        case .general: return SettingsSidebarIcon("gearshape.fill")
        case .about: return SettingsSidebarIcon("info.circle.fill")
#if DEBUG || SEVEN_DEVELOPMENT
        case .diagnostics: return SettingsSidebarIcon("stethoscope")
#endif
        }
    }

    var sidebarTitle: String {
        switch self {
        case .translation: return L10n.text("settings.sidebar.languages")
        case .service: return L10n.text("settings.sidebar.services")
        case .speech: return L10n.text("settings.sidebar.speech")
        case .screenshot: return L10n.text("settings.sidebar.capture")
        case .screenRecording: return L10n.text("screenRecording.title")
        case .pin: return L10n.text("settings.sidebar.pins")
        case .toolbar: return L10n.text("settings.sidebar.toolbar")
        case .ocr: return L10n.text("settings.sidebar.recognition")
        case .ocrService: return L10n.text("service")
        case .general: return L10n.text("settings.sidebar.basics")
        case .about: return L10n.text("settings.sidebar.about")
        default: return title
        }
    }
}

enum SettingsNavigationGroup: String, CaseIterable, Identifiable {
    case translation, screenshot, ocr, general
    var id: Self { self }
    var title: String {
        switch self {
        case .translation: return L10n.text("translationGroup")
        case .screenshot: return L10n.text("settings.group.captureAndRecording")
        case .ocr: return "OCR"
        case .general: return L10n.text("general")
        }
    }
    var sections: [SettingsSection] {
        switch self {
        case .translation: return [.translation, .service, .speech, .history]
        case .screenshot: return [.screenshot, .screenRecording, .pin, .toolbar]
        case .ocr: return [.ocr, .ocrService]
        case .general:
#if DEBUG || SEVEN_DEVELOPMENT
            return [.general, .about, .diagnostics]
#else
            return [.general, .about]
#endif
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: TranslationModel
    @ObservedObject var replacementHotKeyManager: HotKeyManager
    @ObservedObject var inputHotKeyManager: HotKeyManager
    @ObservedObject var hotKeyManager: HotKeyManager
    @ObservedObject var screenshotHotKeyManager: HotKeyManager
    @ObservedObject var imageTranslationHotKeyManager: HotKeyManager
    @ObservedObject var pinVisibilityHotKeyManager: HotKeyManager
    @ObservedObject var clipboardPinHotKeyManager: HotKeyManager
    @ObservedObject var regionCaptureHotKeyManager:HotKeyManager
    @ObservedObject var fullCaptureHotKeyManager:HotKeyManager
    @ObservedObject var previousCaptureHotKeyManager:HotKeyManager
    @ObservedObject var closePinHotKeyManager:HotKeyManager
    @ObservedObject var closeAllPinsHotKeyManager:HotKeyManager
    let ocrShortcuts:OCRShortcuts
    let imageEntryShortcuts:ImageEntryShortcuts
    @ObservedObject var toolbarPreferences:ScreenshotToolbarPreferences
    let screenshotShelfPreferences: ScreenshotShelfPreferences?
    let screenshotShelfHotKey: HotKeyManager?
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    @ObservedObject var history: HistoryStore
    @ObservedObject var dictionaryManager: ECDictionaryManager
    let diagnostics: DiagnosticLogging
    @ObservedObject var updater: AppUpdater
    @ObservedObject var crashAnalytics: CrashAnalyticsController
    let sectionRequests: CurrentValueSubject<SettingsSection?, Never>
    let onMenuBarVisibilityChange: (Bool) -> Void
    let onMenuBarIconChange: (MenuBarIcon) -> Void

    @ObservedObject var interfaceLanguage = InterfaceLanguageState.shared
    @State private var selection: SettingsSection = .translation
    @State var selectedService: TranslationProviderID?
    @StateObject private var ocrDraft = SettingsOCRServiceDraft()
    @StateObject var serviceEditor = SettingsServiceDraft()
    let pageFeedback = SettingsPageFeedback()
    @State var apiKeyFocused = false
    @State var serviceLoadIssue: LocalizedMessage?
    var serviceMessage: String? { (pageFeedback.serviceOperation?.message ?? serviceLoadIssue)?.text }
    var serviceMessageIsError: Bool { pageFeedback.serviceOperation?.isError ?? (serviceLoadIssue != nil) }
    @State var isLoadingModels = false
    @State var modelCatalogIssue: LocalizedMessage?
    var modelCatalogMessage: String? { modelCatalogIssue?.text }
    @State var modelCatalogMessageIsError = false
    @State var modelCatalogRequestID: UUID?
    @State var modelCatalogSourceRevision: UUID?
    @State var addingService = false
    @State var deletingService = false
    @State var recordingInputShortcut = false
    @State var recordingReplacementShortcut = false
    var themeManager = ThemeManager.shared
    @ObservedObject var contentFontSize = ContentFontSize.shared
    @AppStorage(PanelPlacementMode.storageKey) var panelPlacement = PanelPlacementMode.remember
    @AppStorage(SettingsStore.menuBarIconVisibilityKey) var showsMenuBarIcon = true
    @AppStorage(MenuBarIcon.storageKey) var menuBarIcon = MenuBarIcon.standard
    @State var recordingShortcut = false
    @State var recordingScreenshotShortcut = false
    @State var recordingImageTranslationShortcut = false
    @AppStorage(ScreenshotShadowPreferences.captureEnabled) var screenshotShadowEnabled=false
    @AppStorage(ScreenshotShadowPreferences.captureOpacity) var screenshotShadowOpacity=Design.ScreenshotShadow.defaultOpacity
    @AppStorage(ScreenshotShadowPreferences.captureColor) var screenshotShadowColor="000000"
    @AppStorage(ScreenshotShadowPreferences.pinEnabled) var pinShadowEnabled=true
    @AppStorage(ScreenshotShadowPreferences.pinOpacity) var pinShadowOpacity=Design.ScreenshotShadow.defaultOpacity
    @AppStorage(ScreenshotShadowPreferences.pinColor) var pinShadowColor="000000"
    @State var recordingLongCaptureShortcut=false
    @State var recordingScreenRecordingShortcut=false
    @State var recordingLocalImageShortcut=false
    @State var recordingClipboardImageShortcut=false
    @State var recordingClipboardOCRShortcut=false
    @State var recordingFileOCRShortcut=false
    @State var recordingRegionCaptureShortcut=false
    @State var recordingFullCaptureShortcut=false
    @State var recordingPreviousCaptureShortcut=false
    @AppStorage(FrozenCapturePurpose.ocr.smartSelectionKey) var ocrSmartSelectionEnabled = true
    @AppStorage(OCRMode.silentCompletionSoundKey) var silentOCRCompletionSound = OCRMode.defaultSilentCompletionSound
    @AppStorage(FrozenCapturePurpose.translation.smartSelectionKey) var translationSmartSelectionEnabled = true
    @AppStorage(OCRRecognitionLanguages.preferenceKey) var ocrRecognitionLanguage = LanguageCatalog.automatic
    @State var recordingOCRMode:OCRMode?
    @State var recordingOpenOCRShortcut = false
    @State var recordingToolbarAction:ScreenshotToolbarAction?
    @AppStorage(ScreenshotCapturePreferences.completionSoundKey) var screenshotCompletionSound=true
    @AppStorage(ScreenshotCapturePreferences.crosshairKey) var showScreenshotCrosshair=true
    @AppStorage(ScreenshotCapturePreferences.magnifierKey) var showScreenshotMagnifier=true
    @AppStorage(ScreenshotCapturePreferences.hintsKey) var showScreenshotHints=true
    @AppStorage(ScreenRecordingPreferences.countdownSecondsKey) var screenRecordingCountdownSeconds = ScreenRecordingPreferences().countdownDuration.rawValue
    @AppStorage(ScreenRecordingPreferences.gifQualityKey) var screenRecordingGIFQuality = ScreenRecordingGIFQuality.standard
    @AppStorage(ScreenRecordingPreferences.mp4QualityKey) var screenRecordingMP4Quality = ScreenRecordingMP4Quality.standard
    @AppStorage(ScreenRecordingPreferences.frameRateKey) var screenRecordingFrameRate = ScreenRecordingFrameRate.fps30
    @AppStorage(ScreenRecordingPreferences.microphoneDeviceIDKey) var screenRecordingMicrophoneDeviceID = ScreenRecordingMicrophoneDevice.systemDefaultID
    @AppStorage(ScreenRecordingPreferences.showsCursorKey) var screenRecordingShowsCursor = true
    @AppStorage(ScreenRecordingPreferences.showsClickRippleKey) var screenRecordingShowsClickRipple = true
    @AppStorage(ScreenRecordingPreferences.showsKeystrokesKey) var screenRecordingShowsKeystrokes = false
    @AppStorage(ScreenshotCapturePreferences.doubleClickKey) var screenshotDoubleClick=ScreenshotDoubleClickAction.copy
    @AppStorage(ScreenshotSavePreferences.locationKey) var screenshotSaveLocation=ScreenshotSaveLocation.ask
    @AppStorage(ScreenshotSavePreferences.folderKey) var screenshotSaveFolder=""
    @AppStorage(ScreenshotSavePreferences.formatKey) var screenshotSaveFormat=ScreenshotSaveFormat.png
    @State var recordingPinVisibilityShortcut = false
    @State var recordingClosePinShortcut=false
    @State var recordingCloseAllPinsShortcut=false
    @State var recordingClipboardPinShortcut = false
    @AppStorage(ScreenshotPinPreferences.zoomKey) var pinZoomWheel = ScreenshotPinWheel.command
    @AppStorage(ScreenshotPinPreferences.opacityWheelKey) var pinOpacityWheel = ScreenshotPinWheel.option
    @AppStorage(ScreenshotPinPreferences.textSelectionKey) var pinTextSelection = ScreenshotPinPreferences.defaultTextSelectionEnabled
#if DEBUG || SEVEN_DEVELOPMENT
    @State var diagnosticText = ""
    @State var confirmingLogClear = false
#endif
    @State var confirmingDictionaryDelete = false
    @AppStorage(ScreenshotToolPreferences.smartSelectionKey) var smartSelectionEnabled = true
    @State private var smartSelectionAccess = SettingsSmartSelectionAccess()
#if DEBUG || SEVEN_DEVELOPMENT
    @AppStorage(ScreenshotScrollTrace.enabledKey) var scrollDiagnosticsEnabled = false
#endif
    @State var screenCaptureTrusted = CGPreflightScreenCaptureAccess()

    var allHotKeyManagers: [HotKeyManager] { [inputHotKeyManager, hotKeyManager, screenshotHotKeyManager, imageTranslationHotKeyManager, replacementHotKeyManager, pinVisibilityHotKeyManager, clipboardPinHotKeyManager,closePinHotKeyManager,closeAllPinsHotKeyManager,regionCaptureHotKeyManager,fullCaptureHotKeyManager,previousCaptureHotKeyManager]+ocrShortcuts.managers+imageEntryShortcuts.managers + [screenshotShelfHotKey].compactMap { $0 } }

    /// The settings window hosts this in `ChromeHostingView`, which supplies the chrome-scoped theme.
    var body: some View { navigation }

    private var navigation: some View {
        splitNavigation
            .onReceive(sectionRequests.compactMap { $0 }) { section in
                sectionRequests.send(nil)
                sidebarSelection.wrappedValue = section
            }
            .alert(L10n.text("saveChangesToThisService"), isPresented: $serviceEditor.confirmsDeparture) {
                Button(L10n.text("save")) { saveServiceAndDepart() }
                Button(L10n.text("donTSave"), role: .destructive) { serviceEditor.discardAndDepart() }
                Button(L10n.text("cancel"), role: .cancel) { serviceEditor.cancelDeparture() }
            } message: {
                Text(L10n.text("thisServiceHasUnsavedChanges"))
            }
            .alert(L10n.text("saveChangesToThisService"), isPresented: $ocrDraft.confirmsDeparture) {
                Button(L10n.text("save")) { ocrDraft.finishDeparture(in: .shared, saving: true) }
                Button(L10n.text("donTSave"), role: .destructive) { ocrDraft.finishDeparture(in: .shared, saving: false) }
                Button(L10n.text("cancel"), role: .cancel) { ocrDraft.cancelDeparture() }
            } message: {
                Text(L10n.text("thisServiceHasUnsavedChanges"))
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                screenCaptureTrusted = CGPreflightScreenCaptureAccess()
                smartSelectionAccess.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
                if notification.object is SettingsCloseConfirmingWindow { smartSelectionAccess.refresh() }
            }
#if DEBUG || SEVEN_DEVELOPMENT
            .task(id: selection) {
                if selection == .diagnostics { await refreshDiagnostics() }
            }
            .confirmationDialog("清空本地诊断日志？", isPresented: $confirmingLogClear) {
                Button("清空日志", role: .destructive) {
                    Task { await diagnostics.clear(); await refreshDiagnostics() }
                }
                Button("取消", role: .cancel) {}
            }
#endif
            .confirmationDialog(L10n.text("deleteTheOfflineECDICTDictionary"), isPresented: $confirmingDictionaryDelete) {
                Button(L10n.text("deleteDictionary"), role: .destructive) {
                    model.setServiceEnabled(.ecdict, enabled: false)
                    dictionaryManager.delete()
                }
                Button(L10n.text("cancel"), role: .cancel) {}
            }
    }

    private var splitNavigation: some View {
        NavigationSplitView {
            sidebarContent
        } detail: {
            detailContent
        }
        .frame(minWidth: Design.Settings.windowWidth, maxWidth: Design.Settings.windowWidth,
               minHeight: Design.Settings.minimumHeight)
        .onAppear {
            dictionaryManager.refresh()
            screenCaptureTrusted = CGPreflightScreenCaptureAccess()
            smartSelectionAccess.refresh()
            if selectedService == nil { selectedService = model.serviceInstances.first?.id }
            prepareServiceDraft()
        }
        .onChange(of: selectedService) { prepareServiceDraft() }
        .overlay {
            SettingsServiceCloseGuard { window in
                if selection == .ocrService {
                    guard ocrDraft.needsDepartureConfirmation else { return true }
                    ocrDraft.requestDeparture { window.performClose(nil) }
                    return false
                }
                guard serviceEditor.hasChanges else { return true }
                serviceEditor.requestDeparture { window.performClose(nil) }
                return false
            } onClose: {
                ocrDraft.cancelOperations()
                clearPageFeedback()
                launchAtLogin.refresh()
            }
            .frame(width: 0, height: 0)
        }
        .environment(\.locale, L10n.locale)
    }

    func smartSelectionToggle(_ preference: Binding<Bool>) -> some View {
        SettingsToggleRow(L10n.text("smartSelection"), isOn: smartSelectionAccess.binding(for: preference),
                          explanation: L10n.text("detectInterfaceElementsAutomatically"))
    }

    private func requestSettingsDeparture(_ action: @escaping () -> Void) {
        if selection == .ocrService { ocrDraft.requestDeparture(action) }
        else { serviceEditor.requestDeparture(action) }
    }

    private var sidebarSelection: Binding<SettingsSection> {
        Binding(get: { selection }, set: { next in
            guard next != selection else { return }
            requestSettingsDeparture {
                clearPageFeedback()
                if selection == .general || next == .general { launchAtLogin.refresh() }
                selection = next
            }
        })
    }

    private var sidebarContent: some View {
        let language = L10n.language
        return List(selection: sidebarSelection) {
            ForEach(SettingsNavigationGroup.allCases) { group in
                Section {
                    ForEach(group.sections) { section in
                        HStack(spacing: Design.Space.s) {
                            section.sidebarIcon
                            Text(section.sidebarTitle)
                        }
                        .themeSidebarRow(selected: section == selection).tag(section)
                    }
                } header: {
                    Text(group.title)
                        .font(Design.Text.note.font)
                        .foregroundStyle(ThemeStyle.nativeSecondary)
                }
            }
        }
        .listStyle(.sidebar)
        .themeSidebar()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if updater.showsUpdateShortcut {
                SettingsUpdateShortcut(updater: updater)
            }
        }
        // Rebuild the native list's titles and rows when the language changes; the selected pane is owned by the settings window.
        .id(language)
        .navigationSplitViewColumnWidth(
            min: Design.Settings.navigationWidth,
            ideal: Design.Settings.navigationWidth,
            max: Design.Settings.navigationWidth
        )
        .toolbar(removing: .sidebarToggle)
    }

    private var detailContent: some View {
        let title = selection.title
        // Transparent title bar does not obscure scrolled content, and the detail area clips to its own bounds.
        return detail.clipped().themeDetailSurface().navigationTitle(title)
            .settingsOverlayScrollbars()
            .toolbar {
                if #available(macOS 26, *) {
                    pageTitleItem(title).sharedBackgroundVisibility(.hidden)
                } else {
                    pageTitleItem(title)
                }
            }
    }

    private func clearPageFeedback() {
        pageFeedback.clear()
        apiKeyFocused = false
        cancelModelCatalogRequest()
        model.clearConfigurationTestResult()
    }

    private func pageTitleItem(_ title: String) -> some ToolbarContent {
        let palette = themeManager.chromePalette
        return ToolbarItem(id: "settings.pageTitle", placement: .navigation) {
            Text(title)
                .font(Design.Text.settingsPageTitle.font)
                .foregroundStyle(ThemeStyle.nativePrimary)
                .environment(\.theme, palette)
                .padding(.leading, Design.Settings.toolbarTitleLeadingPadding)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .general: generalPane
        case .translation: translationPane
        case .history: historyPane
        case .screenshot: screenshotPane
        case .screenRecording: screenRecordingPane
        case .pin: pinPane
        case .toolbar: toolbarPane
        case .ocr:ocrPane
        case .ocrService: SettingsOCRServices(store: .shared, translations: model, draft: ocrDraft, recognitionLanguage: $ocrRecognitionLanguage)
        case .about: aboutPane
        case .service: servicePane
        case .speech: speechPane
#if DEBUG || SEVEN_DEVELOPMENT
        case .diagnostics: diagnosticsPane
#endif
        }
    }

}

private struct SettingsUpdateShortcut: View {
    @Environment(\.theme) private var theme
    @ObservedObject var updater: AppUpdater

    private var canActivate: Bool { updater.canCheckForUpdates }

    var body: some View {
        Button(action: updater.installAvailableUpdate) {
            let label = Label(L10n.text("about.updateAvailable"), systemImage: "arrow.down.circle")
                .frame(maxWidth: .infinity)
            if theme.usesNativeAccent || !canActivate {
                label
            } else {
                label.foregroundStyle(theme.swiftUI.onAccent)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(theme.swiftUI.accentFill)
        .disabled(!canActivate)
        .padding(Design.Space.m)
    }
}
