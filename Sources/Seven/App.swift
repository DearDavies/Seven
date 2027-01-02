import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    internal var item: NSStatusItem!
    internal var panel: TranslationPanel?
    internal var selectionMenuItem: NSMenuItem!
    internal var screenshotMenuItem: NSMenuItem!
    internal var settingsWindowController: SettingsWindowController {
        if let existing = settingsWindowControllerStorage { return existing }
        let controller = SettingsWindowController(
            model: model,
            inputHotKeyManager: inputHotKeyManager,
            replacementHotKeyManager: replacementHotKeyManager,
            hotKeyManager: hotKeyManager,
            screenshotHotKeyManager: screenshotHotKeyManager,
            imageTranslationHotKeyManager: imageTranslationHotKeyManager,
            historyHotKeyManager: historyHotKeyManager,
            pinVisibilityHotKeyManager: pinVisibilityHotKeyManager, clipboardPinHotKeyManager: clipboardPinHotKeyManager,
            ocrShortcuts: ocrShortcuts, imageEntryShortcuts: imageEntryShortcuts,
            closePinHotKeyManager: closePinHotKeyManager, closeAllPinsHotKeyManager: closeAllPinsHotKeyManager,
            regionCaptureHotKeyManager: regionCaptureHotKeyManager, fullCaptureHotKeyManager: fullCaptureHotKeyManager,
            previousCaptureHotKeyManager: previousCaptureHotKeyManager,
            screenshotShelfPreferences: screenshotShelfPreferences,
            selectionBubblePreferences: selectionBubblePreferences,
            launchAtLogin: launchAtLogin,
            history: historyStore,
            dictionaryManager: dictionaryManager,
            updater: updater,
            onMenuBarVisibilityChange: { [weak self] in self?.updateStatusItemVisibility($0) },
            onMenuBarIconChange: { [weak self] in self?.updateStatusItemIcon($0) }
        )
        settingsWindowControllerStorage = controller
        return controller
    }
    internal var historyWindowController: HistoryWindowController {
        if let existing = historyWindowControllerStorage { return existing }
        let controller = HistoryWindowController(store: historyStore, speech: model.speech)
        historyWindowControllerStorage = controller
        return controller
    }
    internal private(set) var settingsWindowControllerStorage: SettingsWindowController?
    internal private(set) var historyWindowControllerStorage: HistoryWindowController?
    internal var localKeyMonitor: Any?
    internal var doubleTapPermissionObserver: NSObjectProtocol?
    internal var doubleTapPermissionGrantObserver: NSObjectProtocol?
    internal var lastAccessibilityTrustedForHotKeys: Bool?
    internal var lastActiveApplicationBundleID: String?
    internal var selectionTask: Task<Void, Never>?
    internal var selectionGate = OperationGate()
    internal var screenshotTask: Task<Void, Never>?
    internal var screenshotGate = OperationGate()
    internal var screenshotTermination = ScreenshotTerminationCoordinator { NSApp.reply(toApplicationShouldTerminate: $0) }
    /// Whether the panel has a saved or previously presented position for Remember Last Position.
    internal var hasRememberedPanelPosition = false
    internal static let panelFrameName = "SevenTranslationPanelV2"
    internal var preferredPanelHeight: CGFloat = 440
    internal var preferredPanelWidth = TranslationPanelSize.defaultWidth
    internal var logger: DiagnosticLogging = FileDiagnosticLogger.shared
    private lazy var historyStore = HistoryStore()
    private lazy var dictionaryManager = ECDictionaryManager()
    internal private(set) var modelStorage: TranslationModel?
    internal var model: TranslationModel {
        if let existing = modelStorage { return existing }
        let created = TranslationModel(logger: logger, history: historyStore)
        created.onHide = { [weak self] in self?.panel?.dismiss() }
        created.onOpenSettings = { [weak self] in self?.showSettings() }
        created.onOpenHistory = { [weak self] in self?.showHistory() }
        created.onScreenshotRecognitionDismissed = { [weak self] in self?.cancelScreenshotWork() }
        created.onStartScreenshot = { [weak self] in self?.startScreenshotTranslation() }
        modelStorage = created
        return created
    }
    internal let hotKeyManager = HotKeyManager(defaultShortcut: .selectionDefault, allowsUnset: true)
    internal let screenshotHotKeyManager = HotKeyManager(
        storageKey: "screenshotHotKey.v1",
        defaultShortcut: .screenshotDefault,
        identifierID: 2,
        actionLabel: "截图翻译",
        allowsUnset: true
    )
    internal let imageTranslationHotKeyManager = HotKeyManager(
        storageKey: "imageTranslation.hotKey.v1", identifierID: 20, actionLabel: "原图翻译", allowsUnset: true
    )
    let historyHotKeyManager = HotKeyManager.openHistory()
    internal let regionCaptureHotKeyManager = HotKeyManager.regionCapture()
    lazy var screenshotShelfPreferences = ScreenshotShelfPreferences(store: .production(limits: ScreenshotShelfPreferences.storedLimits()))
    let screenshotShelfEdgeWatcher = ScreenshotShelfEdgeWatcher()
    let screenshotShelfClipboardMonitor = ScreenshotShelfClipboardMonitor()
    var screenshotShelfPanel: ScreenshotShelfPanel?
    internal let fullCaptureHotKeyManager = HotKeyManager(storageKey:"fullCaptureHotKey.v1",identifierID:8,actionLabel:"全屏截图",allowsUnset:true)
    internal let previousCaptureHotKeyManager = HotKeyManager(storageKey:"previousCaptureHotKey.v1",identifierID:9,actionLabel:"截图上次区域",allowsUnset:true)
    internal let pinVisibilityHotKeyManager = HotKeyManager(storageKey: "pinVisibilityHotKey.v1", identifierID: 5, actionLabel: "隐藏／显示钉图", allowsUnset: true)
    internal let clipboardPinHotKeyManager = HotKeyManager(storageKey: "clipboardPinHotKey.v1", identifierID: 6, actionLabel: "从剪贴板钉图", allowsUnset: true)
    internal let imageEntryShortcuts=ImageEntryShortcuts()
    private var openRequestsReady = false
    private var pendingImageURLs: [URL] = []
    private var pendingExternalCommands: [ExternalCommand] = []
    private let externalCommandParser: ExternalCommandURLParser = {
        let urlTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = urlTypes?.first?["CFBundleURLSchemes"] as? [String]
        return ExternalCommandURLParser(scheme: schemes?.first ?? "seven")
    }()
    internal let ocrShortcuts=OCRShortcuts()
    internal lazy var ocrCoordinator=OCRCoordinator(logger: logger)
    internal var ocrWindowController: ScreenshotOCRWindowController?
    internal let closePinHotKeyManager=ScreenshotPinShortcuts.closeCurrent()
    internal let closeAllPinsHotKeyManager=ScreenshotPinShortcuts.closeAll()
    internal let inputHotKeyManager = HotKeyManager(
        storageKey: "inputHotKey.v1",
        defaultShortcut: .inputDefault,
        identifierID: 3,
        actionLabel: "输入翻译",
        allowsUnset: true
    )
    internal let replacementHotKeyManager = HotKeyManager(
        storageKey: "replacementHotKey.v1", defaultShortcut: .replacementDefault,
        identifierID: 4, actionLabel: "翻译并替换", allowsUnset: true
    )
    internal private(set) lazy var inputReplacement: InputReplacementCoordinator = {
        #if DEBUG || SEVEN_DEVELOPMENT
        let trace: (@Sendable (String) -> Void)? = { InputReplacementTarget.trace($0) }
        #else
        let trace: (@Sendable (String) -> Void)? = nil
        #endif
        return InputReplacementCoordinator(trace: trace) { [weak self] in
            TranslationModel(logger: self?.logger ?? FileDiagnosticLogger.shared)
        }
    }()
    internal var replacementMenuItem: NSMenuItem!
    internal var inputMenuItem: NSMenuItem!
    internal lazy var selectionReader = SelectionReader()
    internal let selectionBubblePreferences = SelectionBubblePreferences()
    internal private(set) lazy var selectionBubbleController = SelectionBubbleController(
        preferences: selectionBubblePreferences,
        selectionReader: selectionReader
    )
    let screenshotRecentApplications = ScreenshotRecentApplications()
    let screenshotDelivery = ScreenshotDeliveryCoordinator()
    internal let frozenScreenshotCapture: FrozenScreenshotCaptureCoordinator
    internal var scrollCapture: ScreenshotScrollWindowController?
    internal var screenRecording: ScreenRecordingWindowController?
    internal var screenRecordingPreview: ScreenRecordingPreviewWindowController?
    internal var screenshotEditors: [ScreenshotEditorWindowController] = []
    internal lazy var textRecognizer: TextRecognizing = VisionTextRecognizer()
    private let ocrPreparationNotice = OCRPreparationNotice()
    private lazy var launchAtLogin = LaunchAtLoginController()
    private let onboarding: OnboardingFlow?
    internal private(set) lazy var updater = AppUpdater.makeForCurrentApp(defaults: .standard)
    internal private(set) var onboardingWindowController: OnboardingWindowController?

    init(onboarding: OnboardingFlow? = nil, frozenScreenshotCapture: FrozenScreenshotCaptureCoordinator? = nil) {
        self.onboarding = onboarding
        self.frozenScreenshotCapture = frozenScreenshotCapture ?? FrozenScreenshotCaptureCoordinator()
        super.init()
        self.frozenScreenshotCapture.willCapture = { [weak self] in
            self?.selectionBubbleController.dismissImmediate()
            self?.hideScreenshotShelf()
            self?.screenshotShelfEdgeWatcher.pauseWhileBusy()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let previousLaunch = CrashPrompt.exchange(CrashPrompt.currentLaunch(), defaults: .standard)
        LegacyCrashReportingCleanup.run(
            defaults: .standard,
            dataDirectory: AppDataPaths.directory(variant: AppDataPaths.variant(bundleIdentifier: Bundle.main.bundleIdentifier))
        )
        NSApp.setActivationPolicy(.accessory)
        ThemeManager.shared.start(observing: NSApp)
        OCRPreparation.shared.activate(defaults: .standard, present: { [ocrPreparationNotice] in ocrPreparationNotice.show() },
                                       dismiss: { [ocrPreparationNotice] in ocrPreparationNotice.finish(succeeded: $0) })
        setupMenu()
        setupStatusItem()
        setupHotKeys()
        startSelectionBubble()
        startScreenshotShelf()
        screenshotRecentApplications.start()
        let launchTime = Date()
        Task.detached(priority: .utility) { ScreenshotTemporaryDirectory.removeExpired(now: launchTime) }
        NotificationCenter.default.addObserver(
            self, selector: #selector(interfaceLanguageDidChange(_:)),
            name: InterfaceLanguageState.didChange, object: InterfaceLanguageState.shared
        )
        Task { await logger.record(.info, "app_launched", metadata: [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
        ]) }
        let images = pendingImageURLs
        let commands = pendingExternalCommands
        pendingImageURLs.removeAll()
        pendingExternalCommands.removeAll()
        let shouldShowOnboarding = onboarding?.shouldShow(hasPendingRequests: !images.isEmpty || !commands.isEmpty) == true
        openRequestsReady = true
        if shouldShowOnboarding { showOnboarding() }
        handleOpenRequests(images: images, commands: commands)
        // Onboarding and opened files or commands already own the first window; the export stays available in About.
        if let previousLaunch, !shouldShowOnboarding, images.isEmpty, commands.isEmpty {
            offerCrashReport(after: previousLaunch)
        }
    }

    private func offerCrashReport(after previousLaunch: CrashPrompt.Launch) {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? AppDataPaths.bundleIdentifier
        Task {
            guard let crash = await CrashPrompt.findCrash(of: previousLaunch, bundleIdentifier: bundleIdentifier) else { return }
            CrashPrompt.present { DiagnosticExportPresenter.export(including: crash) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let images = urls.filter(\.isFileURL)
        let commands = urls.compactMap(externalCommandParser.parse)
        guard openRequestsReady else {
            pendingImageURLs.append(contentsOf: images)
            pendingExternalCommands.append(contentsOf: commands)
            return
        }
        handleOpenRequests(images: images, commands: commands)
    }

    private func handleOpenRequests(images: [URL], commands: [ExternalCommand]) {
        if !images.isEmpty { openImageFiles(images) }
        commands.forEach(dispatchExternalCommand)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        screenshotTermination.requestTermination(finishSaves: { await ScreenshotSaveQueue.drain() }, drainWrites: {
            if self.openRequestsReady { await self.screenshotShelfPreferences.store.drain() }
        }) {
            cancelScreenshotWork()
            FrozenSmartAccessibilitySession.captures.finish()
            cancelRecordingForTermination()
            inputReplacement.terminate()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        selectionBubbleController.stop()
        screenshotShelfEdgeWatcher.stop()
        screenshotShelfClipboardMonitor.stop()
        screenshotShelfPreferences.shortcut.stop()
        screenshotRecentApplications.stop()
        screenshotDelivery.cancel()
        if openRequestsReady { screenshotShelfPreferences.store.stopPendingWrites() }
        ScreenshotPasteboard.finishOwnedCopy()
        modelStorage?.cancel()
        cancelSelectionWork()
        cancelScreenshotWork()
        cancelRecordingForTermination()
        imageEntryShortcuts.managers.forEach { $0.stop() }
        ocrWindowController?.close()
        hotKeyManager.stop()
        screenshotHotKeyManager.stop()
        imageTranslationHotKeyManager.stop()
        historyHotKeyManager.stop()
        inputHotKeyManager.stop()
        regionCaptureHotKeyManager.stop();fullCaptureHotKeyManager.stop();previousCaptureHotKeyManager.stop()
        replacementHotKeyManager.stop()
        pinVisibilityHotKeyManager.stop(); clipboardPinHotKeyManager.stop();closeAllPinsHotKeyManager.stop();ocrShortcuts.managers.forEach{$0.stop()}
        ScreenshotAuxiliaryWindows.closeAllPins()
        inputReplacement.terminate()
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        if let doubleTapPermissionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(doubleTapPermissionObserver)
            self.doubleTapPermissionObserver = nil
        }
        if let doubleTapPermissionGrantObserver {
            NotificationCenter.default.removeObserver(doubleTapPermissionGrantObserver)
            self.doubleTapPermissionGrantObserver = nil
        }
    }

    private func showOnboarding() {
        guard let onboarding else { return }
        let controller = OnboardingWindowController(
            flow: onboarding,
            launchAtLogin: launchAtLogin,
            didClose: { [weak self] in self?.onboardingWindowController = nil }
        )
        onboardingWindowController = controller
        controller.show()
    }

}

@main
enum SevenApp {
    @MainActor static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.first == OCRWorkerHost.launchArgument {
            OCRWorkerHost.run(arguments: Array(arguments.dropFirst()))
        }
        if arguments.first == ScreenshotShareHost.launchArgument {
            ScreenshotShareHost.run(arguments: Array(arguments.dropFirst()))
            return
        }
        let defaults = UserDefaults.standard
        let bundleIdentifier = Bundle.main.bundleIdentifier
        PreferencesDomainMigration.migrateIfNeeded(bundleIdentifier: bundleIdentifier, defaults: defaults)
        ConfigurationBackupService.recoverInterruptedImportOnLaunch(
            defaults: defaults,
            bundleIdentifier: bundleIdentifier
        )
        if CommandLine.arguments.contains("--check-credential-access") {
            do {
                let store = CredentialStoreFactory.make()
                let instances = SettingsStore().serviceInstances ?? []
                let present = try instances.filter { !$0.provider.isBuiltIn }.contains { try !store.read(account: $0.configuration.credentialAccount).isEmpty }
                print("credential_present=\(present)")
            } catch {
                try? FileHandle.standardError.write(contentsOf: Data("credential_access_failed\n".utf8))
                Foundation.exit(EXIT_FAILURE)
            }
            return
        }
        // Shortcut setup saves default key bindings, so read pre-upgrade usage markers first.
        let existingUsage = OnboardingFlow.hasExistingUsage(
            preferences: defaults.persistentDomain(forName: bundleIdentifier ?? "Seven") ?? [:],
            dataDirectory: AppDataPaths.directory(variant: AppDataPaths.variant(bundleIdentifier: bundleIdentifier))
        )
        let onboarding = OnboardingFlow(defaults: defaults, hasExistingUsage: existingUsage)
        StatusMenuPreferences.installIfNeeded(in: defaults)
        RecordingOutputPreferences.migrate(in: defaults)
        let app = NSApplication.shared
        let delegate = AppDelegate(onboarding: onboarding)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
