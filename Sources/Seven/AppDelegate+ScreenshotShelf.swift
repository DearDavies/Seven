import AppKit

extension AppDelegate {
    func startScreenshotShelf() {
        Task.detached(priority: .utility) { ScreenshotShelfDragExport.removeExpired() }
        screenshotShelfEdgeWatcher.canOpen = { [weak self] in
            guard let self else { return false }
            return self.canOpenScreenshotShelf && self.screenshotShelfPanel?.isVisible != true
                && !self.screenshotShelfPreferences.store.entries.isEmpty
        }
        screenshotShelfEdgeWatcher.open = { [weak self] screen in self?.showScreenshotShelf(on: screen, fromEdge: true) }
        screenshotShelfEdgeWatcher.screenContextChanged = { [weak self] in self?.hideScreenshotShelf() }
        screenshotShelfEdgeWatcher.start(preferences: screenshotShelfPreferences)
    }

    var canOpenScreenshotShelf: Bool {
        canOpenImageEntry && NSApp.modalWindow == nil
    }

    @objc func toggleScreenshotShelf() {
        if screenshotShelfPanel?.isVisible == true {
            hideScreenshotShelf()
        } else if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            showScreenshotShelf(on: screen)
        }
    }

    private func showScreenshotShelf(on screen: NSScreen, fromEdge: Bool = false) {
        guard canOpenScreenshotShelf else { return }
        if screenshotShelfPanel == nil {
            screenshotShelfPanel = ScreenshotShelfPanel(
                store: screenshotShelfPreferences.store,
                pinImage: { [weak self] image in self?.showScreenshotPin(image) },
                editImage: { [weak self] image in self?.editScreenshotFromShelf(image) },
                recognizeImage: { [weak self] image in self?.showScreenshotOCR(image) },
                didDismiss: { [weak self] in self?.screenshotShelfEdgeWatcher.suppressReopen() }
            )
        }
        screenshotShelfPanel?.show(on: screen, position: screenshotShelfPreferences.position, fromEdge: fromEdge)
    }

    func editScreenshotFromShelf(_ image: NSImage) {
        guard canOpenImageEntry,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return }
        ocrWindowController?.hide()
        let context = ScreenshotCenteredEditorContext(screenFrame: screen.frame, background: nil)
        let editor = ScreenshotEditorWindowController(image: image, context: .centered(context), outputCornerRadius: 0)
        configureScreenshotEditor(editor, source: .shelf)
        presentScreenshotEditor(editor)
    }

    func hideScreenshotShelf() {
        screenshotShelfEdgeWatcher.resetDwell()
        screenshotShelfPanel?.dismiss()
    }
}
