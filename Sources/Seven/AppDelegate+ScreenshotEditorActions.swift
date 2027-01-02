import AppKit

enum ScreenshotEditorSource: CaseIterable {
    case screenshot, scrollingScreenshot, imageTranslation, importedImage, pin, shelf
}

/// Determines which live-capture handoffs are valid from the screenshot editor for a given selection.
enum ScreenshotCaptureHandoffPolicy {
    static func allowsScroll(captureRect: CGRect?, isWindowComposition: Bool) -> Bool {
        captureRect != nil && !isWindowComposition
    }

    static func allowsRecord(captureRect: CGRect?, isWindowComposition: Bool) -> Bool {
        _ = isWindowComposition
        return captureRect != nil
    }
}

extension AppDelegate {
    func configureScreenshotEditor(_ editor: ScreenshotEditorWindowController, source: ScreenshotEditorSource,
                                   captureRect: CGRect? = nil, deliveryTargets: [ScreenshotDeliveryTarget] = []) {
        editor.allowsOneClickRedaction = source == .screenshot || source == .scrollingScreenshot || source == .pin
        editor.configureDelivery(deliveryTargets, coordinator: screenshotDelivery)
        if source == .screenshot || source == .scrollingScreenshot || source == .shelf {
            editor.canOfferScreenshotShelfExport = { [weak self] in self?.screenshotShelfPreferences.isEnabled == true }
            editor.onScreenshotShelfExport = { [weak self] _, image, savedFile in
                self?.screenshotShelfPreferences.store.enqueue(image, savedFile: savedFile)
            }
            editor.onScreenshotShelfBackingExport = { [weak self] _, backing, savedFile in
                self?.screenshotShelfPreferences.store.enqueue(backing, savedFile: savedFile)
            }
        }
        let screen = frozenScreenshotCapture.lastCaptureScreenFrame
        editor.onExportSuccess = { [weak self, weak editor] in
            guard let self, let finalRect = editor?.captureRect ?? captureRect, let screen else { return }
            self.frozenScreenshotCapture.rememberArea(finalRect, on: screen)
        }
        editor.onPin = { [weak self] image, placement in self?.showScreenshotPin(image, placement: placement) }
        editor.onOCR = { [weak self] image in self?.showScreenshotOCR(image) }
        editor.onEditTranslatedImage = { [weak self] image, context, captureRect in
            guard let self else { return nil }
            // The translated bitmap already includes the source annotations and output clip.
            let editor = ScreenshotEditorWindowController(image: image, context: .centered(context), outputCornerRadius: 0)
            self.configureScreenshotEditor(editor, source: .imageTranslation, deliveryTargets: deliveryTargets)
            if let captureRect {
                editor.onExportSuccess = { [weak self] in
                    self?.frozenScreenshotCapture.rememberArea(captureRect, on: context.screenFrame)
                }
            }
            self.presentScreenshotEditor(editor)
            return editor.window
        }
        editor.makeImageTranslationPlan = { [weak self] in
            guard let self else { throw CancellationError() }
            return try self.model.imageTranslationPlan()
        }
        editor.imageTranslationServices = { [weak self] in self?.model.serviceInstances ?? [] }
        editor.makeAlternateImageTranslationPlan = { [weak self] id in
            guard let self else { throw CancellationError() }
            return try self.model.imageTranslationPlan(using: id)
        }
        editor.onOpenImageTranslationSettings = { [weak self] in self?.showImageTranslationServiceSettings() }
        let resolvedCaptureRect = editor.captureRect ?? captureRect
        let isWindowComposition = frozenScreenshotCapture.lastSelectionContext?.isWindowComposition == true
        if ScreenshotCaptureHandoffPolicy.allowsScroll(captureRect: resolvedCaptureRect, isWindowComposition: isWindowComposition) {
            editor.onScroll = { [weak editor, weak self] in
                guard let self, let currentRect = editor?.captureRect ?? captureRect else { return }
                self.startScrollCapture(in: currentRect, deliveryTargets: deliveryTargets)
                self.completeScrollCaptureHandoff(from: editor)
            }
        }
        if ScreenshotCaptureHandoffPolicy.allowsRecord(captureRect: resolvedCaptureRect, isWindowComposition: isWindowComposition) {
            editor.onRecord = { [weak editor, weak self] in
                guard let self, let currentRect = editor?.captureRect ?? captureRect else { return }
                self.startScreenRecording(in: currentRect, deliveryTargets: deliveryTargets)
                self.completeScreenRecordingHandoff(from: editor)
            }
        }

    }
    func completeScrollCaptureHandoff(from editor: ScreenshotEditorWindowController?) {
        guard let replacement = scrollCapture?.window, replacement.isVisible else {
            scrollCapture?.close()
            scrollCapture = nil
            return
        }
        replacement.displayIfNeeded()
        editor?.close()
        CATransaction.flush()
    }

    func startScrollCapture(in rect: CGRect, deliveryTargets: [ScreenshotDeliveryTarget]) {
        hideScreenshotShelf()
        let activeID = UUID()
        let controller = ScreenshotScrollWindowController(rect: rect, sessionID: activeID) { [weak self] image in
            guard let self, let capture = self.scrollCapture, capture.sessionID == activeID else { return }
            let screen = capture.backgroundFrame?.screenFrame ?? NSScreen.screens.first(where: { $0.frame.intersects(rect) })?.frame ?? rect
            let context = ScreenshotCenteredEditorContext(screenFrame: screen, background: capture.backgroundFrame?.image)
            let result = ScreenshotEditorWindowController(image: image, context: .centered(context))
            self.configureScreenshotEditor(result, source: .scrollingScreenshot, deliveryTargets: deliveryTargets)
            result.onDeliveryCopy = { [weak self] in self?.frozenScreenshotCapture.rememberArea(rect, on: screen) }
            let action = capture.outputAction
            if !action.outputsWithoutEditor { self.presentScreenshotEditor(result) }
            // A failed direct output keeps the stitched image reachable in the editor instead of dropping it.
            result.performScrollAction(action) { [weak self, weak result] in
                if let self, let result { self.presentScreenshotEditor(result) }
            }
        }
        controller.configureDelivery(deliveryTargets, coordinator: screenshotDelivery)
        scrollCapture = controller
        ScreenshotAuxiliaryWindows.show(controller, activateApplication: false) { [weak self] in
            if self?.scrollCapture?.sessionID == activeID { self?.scrollCapture = nil }
        }
    }

    func completeScreenRecordingHandoff(from editor: ScreenshotEditorWindowController?) {
        guard let replacement = screenRecording?.window, replacement.isVisible else {
            screenRecording?.cancelAndClose()
            screenRecording = nil
            return
        }
        replacement.displayIfNeeded()
        editor?.close()
        CATransaction.flush()
    }

    func startScreenRecording(in rect: CGRect, deliveryTargets: [ScreenshotDeliveryTarget]) {
        hideScreenshotShelf()
        screenshotShelfEdgeWatcher.pauseWhileBusy()
        let activeID = UUID()
        let controller = ScreenRecordingWindowController(
            rect: rect,
            sessionID: activeID,
            onFinished: { [weak self] clip in
                guard let self else {
                    try? FileManager.default.removeItem(at: clip.workspaceDirectory)
                    return false
                }
                if self.screenRecording?.sessionID == activeID { self.screenRecording = nil }
                return await self.presentScreenRecordingPreview(clip, deliveryTargets: deliveryTargets)
            },
            onDeliveredDirectly: { [weak self] delivered in
                if self?.screenRecording?.sessionID == activeID { self?.screenRecording = nil }
                self?.shelveRecording(delivered)
            },
            onCancel: { [weak self] in
                if self?.screenRecording?.sessionID == activeID { self?.screenRecording = nil }
            }
        )
        controller.configureDelivery(deliveryTargets, coordinator: screenshotDelivery)
        screenRecording = controller
        ScreenshotAuxiliaryWindows.show(controller, activateApplication: false) { [weak self] in
            if self?.screenRecording?.sessionID == activeID { self?.screenRecording = nil }
        }
    }

    func presentScreenRecordingPreview(_ clip: ScreenRecordingClip, deliveryTargets: [ScreenshotDeliveryTarget]) async -> Bool {
        let controller = ScreenRecordingPreviewWindowController(
            clip: clip,
            onFinished: { [weak self] in
                self?.screenRecordingPreview = nil
            }
        )
        controller.configureDelivery(deliveryTargets, coordinator: screenshotDelivery)
        controller.onDelivered = { [weak self] in self?.shelveRecording($0) }
        return await presentScreenRecordingPreview(controller)
    }

    /// Returns false when the preview was closed before it could open.
    @discardableResult
    func presentScreenRecordingPreview(_ controller: ScreenRecordingPreviewWindowController) async -> Bool {
        // Holds the session during the wait, so no other recording can start.
        screenRecordingPreview = controller
        await controller.waitForFirstFrame()
        guard screenRecordingPreview === controller, !controller.isClosed else { return false }
        ScreenshotAuxiliaryWindows.show(controller, activateApplication: false) { [weak self] in
            if self?.screenRecordingPreview === controller { self?.screenRecordingPreview = nil }
        }
        return true
    }
    /// The store ignores it while the shelf is off.
    func shelveRecording(_ delivered: ScreenRecordingDelivered) {
        screenshotShelfPreferences.store.enqueue(delivered.recording, savedFile: delivered.savedFile)
    }

    func presentScreenshotEditor(_ editor: ScreenshotEditorWindowController) {
        let identity = ObjectIdentifier(editor)
        screenshotEditors.append(editor)
        ScreenshotAuxiliaryWindows.show(editor, activateApplication: false) { [weak self] in
            self?.screenshotEditors.removeAll { ObjectIdentifier($0) == identity }
        }
    }
    func showScreenshotOCR(_ image: NSImage, level: NSWindow.Level? = nil) {
        let controller = ScreenshotOCRWindowController(image: image, contentFontSize: .shared, logger: logger)
        presentOCR(controller,level:level)
    }
    @objc func openOCRWindow() {
        let controller = ocrWindowController ?? ScreenshotOCRWindowController(contentFontSize: .shared)
        presentOCR(controller)
    }
    private func presentOCR(_ controller:ScreenshotOCRWindowController,level:NSWindow.Level? = nil) {
        if ocrWindowController !== controller {
            let previous = ocrWindowController
            controller.inheritPinState(from: previous)
            ocrWindowController = controller
            controller.onClose = { [weak self] closed in
                guard let self, self.ocrWindowController === closed else { return }
                self.ocrWindowController = nil
            }
            previous?.close()
        }
        if let level {controller.window?.level=level}
        controller.onOpenImage = { [weak self] in self?.openLocalImageOCR() }
        controller.onOpenFiles = { [weak self] urls in self?.openImageFiles(urls) }
        controller.onOpenOCRServices = { [weak self] in self?.showOCRServiceSettings() }
        controller.aiServices = { OCRAIServiceStore.shared.menuServices() }
        controller.observeAIServiceChanges(OCRAIServiceStore.shared.changes)
        controller.onTranslate = { [weak self] text in
            guard let self else { return }
            self.inputReplacement.cancel()
            self.model.prepareSelectedText(text)
            self.presentPanel(near: NSEvent.mouseLocation)
            self.model.translate()
        }
        ScreenshotAuxiliaryWindows.show(controller)
    }
    func pinFromClipboard(
        _ pasteboard: NSPasteboard = .general,
        presentAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse = { AppAlert.runModal($0) }
    ) {
        do { showScreenshotPin(try ScreenshotClipboardPin.image(from: pasteboard)) }
        catch ScreenshotClipboardPinError.empty { /* Nothing to pin, so the shortcut does nothing. */ }
        catch {
            let alert = NSAlert(); alert.messageText = L10n.text("couldNotPinFromClipboard"); alert.informativeText = error.localizedDescription
            _ = presentAlert(alert)
        }
    }
    func showScreenshotPin(_ image: NSImage, placement: CGRect? = nil) {
        let controller = ScreenshotPinWindowController(image:image,placement:placement,closeShortcut:closePinHotKeyManager,closeAllShortcut:closeAllPinsHotKeyManager)
        controller.onAnnotate = { [weak self, weak controller] image in
            guard let self, let editor = controller?.makeEditor() else { return }
            self.configureScreenshotEditor(editor, source: .pin,
                                           deliveryTargets: self.screenshotRecentApplications.snapshot())
            editor.onOCR={ [weak self,weak controller] image in self?.showScreenshotOCR(image,level:controller?.window?.level) }
            self.presentScreenshotEditor(editor)
            editor.window?.makeKey() // Only let the non-activating editor panel receive input without raising normal windows like Settings.
        }
        controller.onOCR = { [weak self, weak controller] image in self?.showScreenshotOCR(image, level: controller?.window?.level) }
        controller.onCloseAll = { ScreenshotAuxiliaryWindows.closeAllPins() }
        ScreenshotAuxiliaryWindows.show(controller, activateApplication: false)
    }

}

/// Retains each auxiliary window until closed; the notification only removes that window without reading or saving screenshot history.
@MainActor enum ScreenshotAuxiliaryWindows {
    private struct Entry {
        let controller: NSWindowController
        let observer: NSObjectProtocol
        let onClose: (() -> Void)?
    }
    private static var entries: [ObjectIdentifier: Entry] = [:]
    private static var pins: [ScreenshotPinWindowController] {
        entries.values.compactMap { $0.controller as? ScreenshotPinWindowController }.filter { !$0.isClosed }
    }
    static func refreshPinLanguage() {
        pins.forEach { $0.refreshInterfaceLanguage() }
    }

    static func closeAllPins() { for controller in pins { controller.close() } }
    static func togglePins() {
        let current = pins
        let hide = current.contains { $0.window?.isVisible == true }
        for controller in current {
            controller.setVisible(!hide)
        }
    }
    static func show(_ controller: NSWindowController, activateApplication: Bool = true, onClose: (() -> Void)? = nil) {
        guard let window = controller.window else { return }
        let id = ObjectIdentifier(window)
        if let old = entries.removeValue(forKey: id) { NotificationCenter.default.removeObserver(old.observer) }
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            // Retain controller until willClose delegates and other observers finish cleanup.
            DispatchQueue.main.async {
                if let entry = entries.removeValue(forKey: id) {
                    NotificationCenter.default.removeObserver(entry.observer)
                    entry.onClose?()
                }
            }
        }
        entries[id] = Entry(controller: controller, observer: observer, onClose: onClose)
        controller.showWindow(nil)
        if activateApplication {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            // Screenshot overlays/capture panels do not raise regular windows like Settings or History, preserving the original app window order.
            window.orderFrontRegardless()
        }
    }
}
