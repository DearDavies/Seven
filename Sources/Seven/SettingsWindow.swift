import AppKit
import Combine
import Observation
import SwiftUI

/// Controls whether the settings view tree stays mounted while the window is hidden, mirroring `HistoryStore.isBrowsing`.
@MainActor @Observable
final class SettingsWindowPresentation {
    var isOpen = true
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private var makeWindow: (() -> NSWindow)?
    private let sectionRequests = CurrentValueSubject<SettingsSection?, Never>(nil)
    private let presentation = SettingsWindowPresentation()
    private let launchAtLogin: LaunchAtLoginController

    init(
        model: TranslationModel,
        inputHotKeyManager: HotKeyManager,
        replacementHotKeyManager: HotKeyManager,
        hotKeyManager: HotKeyManager,
        screenshotHotKeyManager: HotKeyManager,
        imageTranslationHotKeyManager: HotKeyManager,
        historyHotKeyManager: HotKeyManager,
        pinVisibilityHotKeyManager: HotKeyManager, clipboardPinHotKeyManager: HotKeyManager,
        ocrShortcuts:OCRShortcuts? = nil,
        imageEntryShortcuts:ImageEntryShortcuts? = nil,
        closePinHotKeyManager:HotKeyManager? = nil,closeAllPinsHotKeyManager:HotKeyManager? = nil,
        regionCaptureHotKeyManager:HotKeyManager? = nil,fullCaptureHotKeyManager:HotKeyManager? = nil,previousCaptureHotKeyManager:HotKeyManager? = nil,
        screenshotShelfPreferences: ScreenshotShelfPreferences? = nil,
        selectionBubblePreferences: SelectionBubblePreferences? = nil,
        launchAtLogin: LaunchAtLoginController,
        history: HistoryStore,
        dictionaryManager: ECDictionaryManager,
        diagnostics: DiagnosticLogging,
        updater: AppUpdater,
        crashAnalytics: CrashAnalyticsController? = nil,
        onMenuBarVisibilityChange: @escaping (Bool) -> Void = { _ in },
        onMenuBarIconChange: @escaping (MenuBarIcon) -> Void = { _ in }
    ) {
        self.launchAtLogin = launchAtLogin
        let resolvedCrashAnalytics = crashAnalytics ?? CrashAnalyticsController.makeForCurrentApp(defaults: .standard)
        makeWindow = { [sectionRequests, presentation] in
            let window = SettingsCloseConfirmingWindow(
                contentRect: NSRect(x: 0, y: 0, width: Design.Settings.windowWidth, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = L10n.text("sevenSettings")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: Design.Settings.windowWidth, height: Design.Settings.minimumHeight)
            window.contentMaxSize = NSSize(width: Design.Settings.windowWidth, height: Design.Settings.maximumHeight)
            window.setFrameAutosaveName("SevenSettingsWindowV2")
            let host = ChromeHostingView(content: SettingsView(
                model: model,
                replacementHotKeyManager: replacementHotKeyManager,
                inputHotKeyManager: inputHotKeyManager,
                hotKeyManager: hotKeyManager,
                screenshotHotKeyManager: screenshotHotKeyManager,
                imageTranslationHotKeyManager: imageTranslationHotKeyManager,
                historyHotKeyManager: historyHotKeyManager,
                pinVisibilityHotKeyManager: pinVisibilityHotKeyManager, clipboardPinHotKeyManager: clipboardPinHotKeyManager,
                regionCaptureHotKeyManager:regionCaptureHotKeyManager ?? .regionCapture(),
                fullCaptureHotKeyManager:fullCaptureHotKeyManager ?? HotKeyManager(storageKey:"fullCaptureHotKey.v1",identifierID:8,allowsUnset:true),
                previousCaptureHotKeyManager:previousCaptureHotKeyManager ?? HotKeyManager(storageKey:"previousCaptureHotKey.v1",identifierID:9,allowsUnset:true),
                closePinHotKeyManager:closePinHotKeyManager ?? ScreenshotPinShortcuts.closeCurrent(),
                closeAllPinsHotKeyManager:closeAllPinsHotKeyManager ?? ScreenshotPinShortcuts.closeAll(),
                ocrShortcuts:ocrShortcuts ?? OCRShortcuts(),
                imageEntryShortcuts:imageEntryShortcuts ?? ImageEntryShortcuts(),
                toolbarPreferences:.shared,
                screenshotShelfPreferences: screenshotShelfPreferences,
                selectionBubblePreferences: selectionBubblePreferences,
                launchAtLogin: launchAtLogin,
                history: history,
                dictionaryManager: dictionaryManager,
                diagnostics: diagnostics,
                updater: updater,
                crashAnalytics: resolvedCrashAnalytics,
                sectionRequests: sectionRequests,
                onMenuBarVisibilityChange: onMenuBarVisibilityChange,
                onMenuBarIconChange: onMenuBarIconChange,
                presentation: presentation
            ))
            // AppKit owns the window frame while the SwiftUI tree unmounts between openings.
            host.sizingOptions = []
            window.contentView = host
            window.center()
            return window
        }
        super.init(window: nil)
    }

    // Declare on-demand loading identity; loadWindow constructs the window directly without loading a nib.
    override var windowNibName: NSNib.Name? { NSNib.Name("SettingsWindow") }

    override func loadWindow() {
        guard let makeWindow else { return }
        window = makeWindow()
        window?.delegate = self
        self.makeWindow = nil
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        (notification.object as? SettingsCloseConfirmingWindow)?.onClose?()
        presentation.isOpen = false
    }

    override func showWindow(_ sender: Any?) {
        presentation.isOpen = true
        if window?.isVisible == false { launchAtLogin.refresh() }
        super.showWindow(sender)
    }

    func show(section: SettingsSection? = nil) {
        if let section { sectionRequests.send(section) }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
