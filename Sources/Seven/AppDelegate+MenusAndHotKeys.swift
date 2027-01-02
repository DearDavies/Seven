import AppKit

extension AppDelegate {

    internal func setupStatusItem() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let savedIcon = UserDefaults.standard.string(forKey: MenuBarIcon.storageKey)
        updateStatusItemIcon(savedIcon.flatMap(MenuBarIcon.init(rawValue:)) ?? .standard)
        item.button?.setAccessibilityLabel("Seven")
        item.button?.toolTip = "Seven"
        refreshStatusMenu()
        updateStatusItemVisibility(UserDefaults.standard.object(forKey: SettingsStore.menuBarIconVisibilityKey) as? Bool ?? true)
    }

    func updateStatusItemVisibility(_ visible: Bool) {
        item?.isVisible = visible
    }

    func updateStatusItemIcon(_ icon: MenuBarIcon) {
        item?.button?.image = icon.image
    }

    private func refreshStatusMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let preferences = UserDefaults.standard.string(forKey: StatusMenuPreferences.key)
            .map(StatusMenuPreferences.init(rawValue:)) ?? .recommended
        func rows(_ index: Int) -> [NSMenuItem] {
            StatusCommand.groups[index].commands.compactMap { command in
                guard preferences.includes(command, shelfEnabled: screenshotShelfPreferences.isEnabled) else { return nil }
                return menuRow(for: command)
            }
        }
        let settings = NSMenuItem(title: L10n.text("settings"), action: #selector(showSettings), keyEquivalent: "")
        settings.target = self
        _ = AppStatusMenu.build(in: menu, rows: StatusCommand.groups.indices.map(rows),
                                settings: settings, updater: updater, target: self)
    }

    private func menuRow(for command: StatusCommand) -> NSMenuItem {
        func row(_ action: Selector?, _ manager: HotKeyManager? = nil) -> NSMenuItem {
            let entry = NSMenuItem(title: command.title, action: action, keyEquivalent: "")
            entry.target = self
            StatusMenuShortcut.apply(manager?.isRegistered == true ? manager?.shortcut : nil, to: entry)
            return entry
        }
        switch command {
        case .selection:
            selectionMenuItem = row(#selector(selectionTranslate), hotKeyManager)
            return selectionMenuItem
        case .translateScreenshot:
            screenshotMenuItem = row(#selector(screenshotTranslate), screenshotHotKeyManager)
            return screenshotMenuItem
        case .translateImage: return row(#selector(captureImageTranslation), imageTranslationHotKeyManager)
        case .input:
            inputMenuItem = row(#selector(showPanel), inputHotKeyManager)
            return inputMenuItem
        case .replace:
            replacementMenuItem = row(#selector(translateAndReplace), replacementHotKeyManager)
            return replacementMenuItem
        case .history: return row(#selector(showHistory), historyHotKeyManager)
        case .capture: return row(#selector(captureScreenshot), regionCaptureHotKeyManager)
        case .fullScreen: return row(#selector(captureFullScreen), fullCaptureHotKeyManager)
        case .previousArea: return row(#selector(capturePreviousArea), previousCaptureHotKeyManager)
        case .scroll: return row(#selector(captureLongScreenshot), imageEntryShortcuts.scroll)
        case .record:
            let state = recordingMenuState
            let entry = row(state.enabled ? #selector(runRecordingMenuAction(_:)) : nil, imageEntryShortcuts.record)
            entry.title = L10n.text(state.key)
            entry.representedObject = state.key
            entry.isEnabled = state.enabled
            return entry
        case .file: return row(#selector(openLocalImage), imageEntryShortcuts.file)
        case .clipboard: return row(#selector(openClipboardImage), imageEntryShortcuts.clipboard)
        case .shelf: return row(#selector(toggleScreenshotShelf), screenshotShelfPreferences.shortcut)
        case .ocr: return row(#selector(captureOCR), ocrShortcuts.standard)
        case .silentOCR: return row(#selector(runSilentOCR), ocrShortcuts.silent)
        case .clipboardOCR: return row(#selector(clipboardOCR), ocrShortcuts.clipboard)
        case .fileOCR: return row(#selector(openLocalImageOCR), ocrShortcuts.file)
        case .ocrWindow: return row(#selector(openOCRWindow), ocrShortcuts.openWindow)
        }
    }

    private var recordingMenuState: (key: String, enabled: Bool) {
        if screenRecordingPreview != nil { return ("menu.preview", false) }
        guard let recording = screenRecording else { return ("screenRecording.region", canOpenImageEntry) }
        if recording.isConfirmCardVisible { return ("menu.confirm", false) }
        switch recording.phase {
        case .ready: return ("screenRecording.start", true)
        case .countdown: return ("menu.skipCountdown", true)
        case .recording: return ("menu.finishCopy", true)
        case .finishing: return ("screenRecording.finishing", false)
        }
    }

    @objc private func runRecordingMenuAction(_ sender: NSMenuItem) {
        // A countdown can finish while the menu is open. Never turn "start" into "finish".
        let state = recordingMenuState
        guard state.enabled, sender.representedObject as? String == state.key else { return }
        captureScreenRecording()
    }

    @objc private func runSilentOCR() { startOCR(.silent) }

    internal func setupHotKeys() {
        hotKeyManager.onHotKey = { [weak self] in self?.handleSelectionHotKey() }
        screenshotHotKeyManager.onHotKey = { [weak self] in self?.startScreenshotTranslation() }
        historyHotKeyManager.onHotKey = { [weak self] in self?.showHistory() }
        imageTranslationHotKeyManager.onHotKey = { [weak self] in self?.captureImageTranslation() }
        replacementHotKeyManager.onHotKey = { [weak self] in self?.translateAndReplace() }
        inputHotKeyManager.onHotKey = { [weak self] in self?.handleInputHotKey() }
        regionCaptureHotKeyManager.onHotKey = { [weak self] in self?.captureScreenshot() }
        fullCaptureHotKeyManager.onHotKey = { [weak self] in self?.captureFullScreen() }
        previousCaptureHotKeyManager.onHotKey = { [weak self] in self?.capturePreviousArea() }
        pinVisibilityHotKeyManager.onHotKey = { ScreenshotAuxiliaryWindows.togglePins() }
        closeAllPinsHotKeyManager.onHotKey = {ScreenshotAuxiliaryWindows.closeAllPins()}
        clipboardPinHotKeyManager.onHotKey = { [weak self] in self?.pinFromClipboard() }
        imageEntryShortcuts.scroll.onHotKey = { [weak self] in self?.captureLongScreenshot() }
        imageEntryShortcuts.record.onHotKey = { [weak self] in self?.captureScreenRecording() }
        imageEntryShortcuts.file.onHotKey = { [weak self] in self?.openLocalImage() }
        imageEntryShortcuts.clipboard.onHotKey = { [weak self] in self?.openClipboardImage() }
        ocrShortcuts.clipboard.onHotKey = { [weak self] in self?.clipboardOCR() }
        ocrShortcuts.file.onHotKey = { [weak self] in self?.openLocalImageOCR() }
        ocrShortcuts.openWindow.onHotKey = { [weak self] in self?.openOCRWindow() }
        for mode in OCRMode.allCases {ocrShortcuts.manager(mode).onHotKey={ [weak self] in self?.startOCR(mode)}}
        for (manager, _) in shortcutConflictNames {
            manager.canFire = { [weak self, weak manager] in
                guard let self, let manager else { return false }
                return self.canRunShortcut(manager)
            }
        }
        updateShortcutConflictNames()
        hotKeyManager.start()
        screenshotHotKeyManager.start()
        imageTranslationHotKeyManager.start()
        historyHotKeyManager.start()
        inputHotKeyManager.start()
        replacementHotKeyManager.start()
        regionCaptureHotKeyManager.start();fullCaptureHotKeyManager.start();previousCaptureHotKeyManager.start()
        pinVisibilityHotKeyManager.start(); clipboardPinHotKeyManager.start();closeAllPinsHotKeyManager.start()
        ocrShortcuts.managers.forEach{$0.start()}; imageEntryShortcuts.managers.forEach{$0.start()}
        installDoubleTapPermissionObservers()
        installPanelKeyboardMonitor()
    }

    /// A shortcut must not open a window the user can neither see nor reach.
    func canRunShortcut(_ manager: HotKeyManager) -> Bool {
        // Not every file panel is modal, and a shortcut could close the window or capture waiting for its answer.
        if NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0 is NSSavePanel && $0.isVisible }) {
            // A recording keeps running behind an alert or file panel, so it can still be stopped.
            return manager === imageEntryShortcuts.record && screenRecording?.phase.isRecordingActive == true
        }
        guard isCaptureOverlayOpen else { return true }
        // These open no window beneath the overlay, or check for it themselves.
        let allowed = [pinVisibilityHotKeyManager, closeAllPinsHotKeyManager,
                       imageEntryShortcuts.record, screenshotShelfPreferences.shortcut]
        return allowed.contains { $0 === manager }
    }

    private var isCaptureOverlayOpen: Bool {
        frozenScreenshotCapture.isCapturing || screenshotEditors.contains { $0.window?.isVisible == true }
    }

    private func installDoubleTapPermissionObservers() {
        lastAccessibilityTrustedForHotKeys = SelectionReader.isAccessibilityTrusted
        lastActiveApplicationBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if doubleTapPermissionObserver == nil {
            doubleTapPermissionObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let activatedBundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let leftSystemSettings = self.lastActiveApplicationBundleID == "com.apple.systempreferences"
                        && activatedBundleID != "com.apple.systempreferences"
                    self.lastActiveApplicationBundleID = activatedBundleID
                    self.refreshDoubleTapHotKeys(forceReinstall: leftSystemSettings)
                }
            }
        }
        if doubleTapPermissionGrantObserver == nil {
            doubleTapPermissionGrantObserver = NotificationCenter.default.addObserver(
                forName: HotKeyManager.accessibilityPermissionDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshDoubleTapHotKeys(forceReinstall: true) }
            }
        }
    }

    internal func refreshDoubleTapHotKeys(forceReinstall: Bool = false) {
        let trusted = SelectionReader.isAccessibilityTrusted
        guard forceReinstall || lastAccessibilityTrustedForHotKeys != trusted else { return }
        lastAccessibilityTrustedForHotKeys = trusted
        if trusted {
            ModifierDoubleTapMonitor.shared.reinstallIfNeeded()
        }
        for (manager, _) in shortcutConflictNames {
            manager.refreshAccessibilityRegistration()
        }
    }

    private var shortcutConflictNames: [(manager: HotKeyManager, name: LocalizedMessage)] {
        [
            (inputHotKeyManager, .key("translateTypedText")),
            (hotKeyManager, .key("translateSelection")),
            (screenshotHotKeyManager, .key("translateScreenshot")),
            (imageTranslationHotKeyManager, .key("imageTranslation.action")),
            (historyHotKeyManager, .key("history.open")),
            (replacementHotKeyManager, .key("translateAndReplace")),
            (pinVisibilityHotKeyManager, .key("showOrHideAllPins")),
            (clipboardPinHotKeyManager, .key("pinFromClipboard")),
            (regionCaptureHotKeyManager, .key("screenshot")),
            (fullCaptureHotKeyManager, .key("captureFullScreen")),
            (previousCaptureHotKeyManager, .key("capture.previousArea")),
            (closePinHotKeyManager, .key("closePin")),
            (closeAllPinsHotKeyManager, .key("closeAllPins"))
        ] + OCRMode.allCases.map { (ocrShortcuts.manager($0), $0.titleMessage) } + [
            (ocrShortcuts.openWindow, .key("openOCRWindow")),
            (ocrShortcuts.clipboard, .key("clipboardOCR")),
            (ocrShortcuts.file, .key("localImageOCR")),
            (imageEntryShortcuts.scroll, .key("scrollingScreenshot")),
            (imageEntryShortcuts.record, .key("screenRecording.region")),
            (imageEntryShortcuts.file, .key("openLocalImage2")),
            (imageEntryShortcuts.clipboard, .key("openClipboardImage")),
            (screenshotShelfPreferences.shortcut, .key("screenshotShelf.openShelf"))
        ]
    }

    private func updateShortcutConflictNames() {
        for (manager, _) in shortcutConflictNames {
            manager.conflictingAction = { [weak self, weak manager] candidate in
                self?.shortcutConflictNames.first {
                    let other = $0.manager
                    return other !== manager && other.reservesShortcut
                        && other.shortcut.keyCode == candidate.keyCode
                        && other.shortcut.carbonModifiers == candidate.carbonModifiers
                }?.name
            }
        }
    }

    @objc func interfaceLanguageDidChange(_ notification: Notification) {
        screenshotShelfPanel?.refreshLanguage()
        setupMenu()
        refreshStatusMenu()
        modelStorage?.refreshServicePresentation()
        if let settings = settingsWindowControllerStorage, settings.isWindowLoaded {
            settings.window?.title = L10n.text("sevenSettings")
        }
        if let history = historyWindowControllerStorage, history.isWindowLoaded {
            history.window?.title = L10n.text("history.title")
        }
        onboardingWindowController?.refreshInterfaceLanguage()
        (panel?.contentViewController as? AppKitTranslationViewController)?.refreshInterfaceLanguage()
        refreshPanelTitlebarLanguage()
        frozenScreenshotCapture.refreshInterfaceLanguage()
        screenshotEditors.forEach { $0.refreshInterfaceLanguage() }
        scrollCapture?.refreshInterfaceLanguage()
        screenRecording?.refreshInterfaceLanguage()
        screenRecordingPreview?.refreshInterfaceLanguage()
        ocrWindowController?.refreshInterfaceLanguage()
        ScreenshotAuxiliaryWindows.refreshPinLanguage()
        inputReplacement.refreshInterfaceLanguage()
        selectionBubbleController.refreshInterfaceLanguage()
        PermissionGuide.shared.refreshInterfaceLanguage()
    }

    func setupMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        let about = NSMenuItem(title: L10n.text("aboutSeven"), action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: L10n.text("settings"), action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self; appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(AppStatusMenu.quitItem(target: self))
        appItem.submenu = appMenu; main.addItem(appItem)
        let editItem = NSMenuItem(); let edit = NSMenu(title: L10n.text("edit"))
        edit.addItem(withTitle: L10n.text("undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L10n.text("cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.text("copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.text("paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L10n.text("selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit; main.addItem(editItem)
        let windowItem = NSMenuItem(); let window = NSMenu(title: L10n.text("window"))
        window.addItem(withTitle: L10n.text("close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window; main.addItem(windowItem)
        NSApp.mainMenu = main
    }
    @objc func quitSeven() { NSApp.terminate(nil) }
    @objc func showSettings() { presentSettings() }
    func showTranslationSettings() { presentSettings(section: .translation) }
    func showOCRServiceSettings() { presentSettings(section: .ocrService) }
    func showShelfSettings() { presentSettings(section: .shelf) }
    func showImageTranslationServiceSettings() -> NSWindow? {
        presentSettings(section: .service)
        return settingsWindowController.window
    }
    @objc func showAbout() { presentSettings(section: .about) }
    @objc func checkForSevenUpdates() { updater.installAvailableUpdate() }

    private func presentSettings(section: SettingsSection? = nil) {
        selectionBubbleController.dismissImmediate()
        inputReplacement.cancel()
        if modelStorage?.pinned != true { panel?.dismiss() }
        settingsWindowController.show(section: section)
    }
    @objc func showHistory() {
        inputReplacement.cancel()
        if modelStorage?.pinned != true { panel?.dismiss() }
        historyWindowController.show()
    }

    /// Hides the panel if already frontmost (same as Esc); otherwise opens near the mouse and focuses the input field.
    private func handleInputHotKey() {
        if let panel, panel.isVisible, panel.isKeyWindow {
            model.hide()
        } else {
            showPanel()
        }
    }
    func menuWillOpen(_ menu: NSMenu) {
        screenshotShelfEdgeWatcher.menuIsTracking = true
        refreshDoubleTapHotKeys()
    }

    func menuDidClose(_ menu: NSMenu) {
        screenshotShelfEdgeWatcher.menuIsTracking = false
    }

    private func installPanelKeyboardMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isKeyWindow else { return event }
            let textView = panel.firstResponder as? NSTextView
            guard let action = PanelKeyboardRouter.action(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                isEditingText: textView != nil,
                hasMarkedText: textView?.hasMarkedText() == true
            ) else { return event }

            switch action {
            case .translate, .retry:
                self.model.translate()
            case .insertNewline:
                guard let textView else { return event }
                textView.insertNewline(nil)
            case .togglePin:
                self.model.pinned.toggle()
            case .close:
                self.model.hide()
            }
            return nil
        }
    }

}
