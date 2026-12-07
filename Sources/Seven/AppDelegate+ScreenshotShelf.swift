import AppKit

extension AppDelegate {
    func startScreenshotShelf() {
        screenshotShelfEdgeWatcher.canOpen = { [weak self] in
            guard let self else { return false }
            return self.canOpenScreenshotShelf && self.screenshotShelfPanel?.isVisible != true
                && !self.screenshotShelfPreferences.store.entries.isEmpty
        }
        screenshotShelfEdgeWatcher.open = { [weak self] screen in self?.showScreenshotShelf(on: screen) }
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

    private func showScreenshotShelf(on screen: NSScreen) {
        guard canOpenScreenshotShelf else { return }
        if screenshotShelfPanel == nil {
            screenshotShelfPanel = ScreenshotShelfPanel(
                store: screenshotShelfPreferences.store,
                pinImage: { [weak self] image in self?.showScreenshotPin(image) },
                didDismiss: { [weak self] in self?.screenshotShelfEdgeWatcher.suppressReopen() }
            )
        }
        screenshotShelfPanel?.show(on: screen, position: screenshotShelfPreferences.position)
    }

    func hideScreenshotShelf() {
        screenshotShelfEdgeWatcher.resetDwell()
        screenshotShelfPanel?.dismiss()
    }
}
