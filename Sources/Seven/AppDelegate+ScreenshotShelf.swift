import AppKit

extension AppDelegate {
    func startScreenshotShelf() {
        screenshotShelfEdgeWatcher.canOpen = { [weak self] in
            guard let self else { return false }
            return self.screenshotShelfPreferences.isEnabled && self.canOpenScreenshotShelf
                && self.screenshotShelfPanel?.isPresented != true
                && !self.screenshotShelfPreferences.store.entries.isEmpty
        }
        screenshotShelfEdgeWatcher.open = { [weak self] screen in self?.showScreenshotShelf(on: screen, fromEdge: true) }
        screenshotShelfEdgeWatcher.screenContextChanged = { [weak self] in self?.hideScreenshotShelf() }
        screenshotShelfEdgeWatcher.isBusy = { [weak self] in self?.canOpenScreenshotShelf == false }
        screenshotShelfEdgeWatcher.start(preferences: screenshotShelfPreferences)
        screenshotShelfClipboardMonitor.start(preferences: screenshotShelfPreferences)
        let shortcut = screenshotShelfPreferences.shortcut
        shortcut.onHotKey = { [weak self] in self?.toggleScreenshotShelf() }
        if screenshotShelfPreferences.isEnabled { shortcut.start() }
        screenshotShelfPreferences.enabledChanged = { [weak self] enabled in
            if enabled {
                shortcut.start()
            } else {
                shortcut.stop()
                self?.hideScreenshotShelf()
            }
        }
        // After the picker's menu has closed, so the shelf opens over a settled window.
        screenshotShelfPreferences.lookChanged = { DispatchQueue.main.async { [weak self] in self?.previewScreenshotShelf() } }
    }

    var canOpenScreenshotShelf: Bool {
        canOpenImageEntry && NSApp.modalWindow == nil && !ScreenshotShelfSmartListEditor.isOpen
    }

    /// The shelf closes while a smart list is edited in its own window, and opens again on the list saved.
    private func editShelfSmartList(_ id: UUID?) {
        let screen = screenshotShelfPanel?.screen
        hideScreenshotShelf()
        ScreenshotShelfSmartListEditor.present(id, store: screenshotShelfPreferences.store, on: screen) { [weak self] saved in
            guard let self, let saved, let screen = screen ?? NSScreen.main else { return }
            showScreenshotShelf(on: screen)
            screenshotShelfPanel?.show(.group(saved))
        }
    }

    /// Opens the shelf on the settings window's screen after its style or bar is changed there; one already open is rebuilt.
    private func previewScreenshotShelf() {
        guard let screen = settingsWindowController.window?.screen ?? NSScreen.main else { return }
        showScreenshotShelf(on: screen)
    }

    @objc func toggleScreenshotShelf() {
        // A shelf still fading out counts as closed, so the shortcut turns it around.
        if screenshotShelfPanel?.isPresented == true {
            hideScreenshotShelf()
        } else if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            showScreenshotShelf(on: screen)
        }
    }

    private func showScreenshotShelf(on screen: NSScreen, fromEdge: Bool = false) {
        guard screenshotShelfPreferences.isEnabled, canOpenScreenshotShelf else { return }
        // The hourly check pauses while the Mac sleeps.
        screenshotShelfPreferences.store.removeExpired()
        if let panel = screenshotShelfPanel,
           panel.style != screenshotShelfPreferences.style || panel.bar != screenshotShelfPreferences.bar {
            panel.dismiss()
            screenshotShelfPanel = nil
        }
        if screenshotShelfPanel == nil {
            screenshotShelfPanel = ScreenshotShelfPanel(
                store: screenshotShelfPreferences.store, style: screenshotShelfPreferences.style,
                bar: screenshotShelfPreferences.bar,
                pinImage: { [weak self] image in self?.showScreenshotPin(image) },
                editImage: { [weak self] image in self?.editScreenshotFromShelf(image) },
                recognizeImage: { [weak self] image in self?.showScreenshotOCR(image) },
                translateImage: { [weak self] image in self?.editScreenshotFromShelf(image, translate: true) },
                translateText: { [weak self] text in self?.translateFromShelf(text) },
                openSettings: { [weak self] in self?.showShelfSettings() },
                editSmartList: { [weak self] id in self?.editShelfSmartList(id) },
                didDismiss: { [weak self] in self?.screenshotShelfEdgeWatcher.suppressReopen() },
                didFinishDismiss: { [weak self] in
                    guard let self, let panel = self.screenshotShelfPanel, !panel.isPresented, !panel.isVisible else { return }
                    self.screenshotDelivery.returnKeyboard(from: panel.keyboardSource)
                    self.screenshotShelfPanel = nil
                }
            )
            screenshotShelfPanel?.keyboardOwner = { ScreenshotPasteAttempt.currentKeyboardOwner() }
            screenshotShelfPanel?.mayTakeKeyboard = { [weak self] in self?.screenshotDelivery.isPassingKeyboard != true }
            screenshotShelfPanel?.pastesOnClick = { [weak self] in self?.screenshotShelfPreferences.click == .paste }
            screenshotShelfPanel?.pasteCopied = { [weak self] window, origin in
                self?.screenshotDelivery.pasteInPlace(into: window, from: self?.screenshotShelfPanel?.keyboardSource, near: origin,
                                                      clipboardLease: NSPasteboard.general.changeCount)
            }
            screenshotShelfPanel?.playDeletionSound = { ScreenshotDeletionSound.play() }
            screenshotShelfPanel?.clotheslineTagPosition = screenshotShelfPreferences.clotheslineTagPosition
            screenshotShelfPanel?.order = screenshotShelfPreferences.order
            screenshotShelfPanel?.didReorder = { [weak self] in self?.screenshotShelfPreferences.order = $0 }
            screenshotShelfPanel?.didMoveClotheslineTag = { [weak self] in self?.screenshotShelfPreferences.clotheslineTagPosition = $0 }
            screenshotShelfPanel?.visibleCardsLimit = { [weak self] isVertical in
                guard let preferences = self?.screenshotShelfPreferences else { return nil }
                return isVertical ? preferences.verticalVisibleCards : preferences.horizontalVisibleCards
            }
            screenshotShelfPanel?.didChangeVisibleCardsLimit = { [weak self] isVertical, count in
                guard let preferences = self?.screenshotShelfPreferences else { return }
                if isVertical { preferences.verticalVisibleCards = count } else { preferences.horizontalVisibleCards = count }
            }
            screenshotShelfPanel?.cardWidthLimit = { [weak self] isVertical in
                guard let preferences = self?.screenshotShelfPreferences else { return nil }
                return isVertical ? preferences.verticalCardWidth : preferences.horizontalCardWidth
            }
            screenshotShelfPanel?.didChangeCardWidthLimit = { [weak self] isVertical, width in
                guard let preferences = self?.screenshotShelfPreferences else { return }
                if isVertical { preferences.verticalCardWidth = width } else { preferences.horizontalCardWidth = width }
            }
        }
        screenshotShelfPanel?.show(on: screen, position: screenshotShelfPreferences.activePosition, fromEdge: fromEdge)
    }

    /// Shows a text from the shelf in the translation panel, as text recognized from a screenshot is.
    func translateFromShelf(_ text: String) {
        inputReplacement.cancel()
        model.prepareSelectedText(text)
        presentPanel(near: NSEvent.mouseLocation)
        model.translate()
    }

    /// `translate` opens the editor straight into image translation, as the capture shortcut does.
    func editScreenshotFromShelf(_ image: NSImage, translate: Bool = false) {
        guard canOpenImageEntry,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return }
        ocrWindowController?.hide()
        let context = ScreenshotCenteredEditorContext(screenFrame: screen.frame, background: nil)
        let editor = ScreenshotEditorWindowController(image: image, context: .centered(context), outputCornerRadius: 0)
        configureScreenshotEditor(editor, source: .shelf, deliveryTargets: screenshotRecentApplications.snapshot())
        if translate { editor.beginImageTranslation() }
        presentScreenshotEditor(editor)
    }

    func hideScreenshotShelf() {
        screenshotShelfEdgeWatcher.resetDwell()
        screenshotShelfPanel?.dismiss()
    }
}
