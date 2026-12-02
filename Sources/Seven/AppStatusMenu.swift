import AppKit

/// Native flat grouping; rows are supplied by the composition root, preserving action and shortcut ownership.
@MainActor enum AppStatusMenu {
    private static let updateTag = 1
    private static let updateSeparatorTag = 2

    private static var previewsUpdateShortcut: Bool {
#if DEBUG || SEVEN_DEVELOPMENT
        CommandLine.arguments.contains("--preview-update-shortcut")
            || (Bundle.main.object(forInfoDictionaryKey: "SevenPreviewUpdateShortcut") as? Bool == true)
#else
        false
#endif
    }

    static func refreshUpdateShortcut(in menu: NSMenu, updater: AppUpdater, previewRequested: Bool? = nil) {
        guard let update = menu.item(withTag: updateTag) else { return }
        let isPreview = updater.availability == .development && (previewRequested ?? previewsUpdateShortcut)
        let version = isPreview ? "0.17.0" : updater.availableVersion
        update.title = version.map { L10n.format("about.updateAvailableVersion", $0) }
            ?? L10n.text("about.updateAvailable")
        update.isHidden = !isPreview && !updater.showsUpdateShortcut
        update.action = isPreview || updater.canCheckForUpdates ? #selector(AppDelegate.checkForSevenUpdates) : nil
        menu.item(withTag: updateSeparatorTag)?.isHidden = update.isHidden
    }

    /// Uses an app action instead of the system terminate: selector to prevent macOS from auto-attaching the quit icon.
    static func quitItem(target: NSObject?) -> NSMenuItem {
        let row = NSMenuItem(title: L10n.text("app.quit"), action: #selector(AppDelegate.quitSeven), keyEquivalent: "q")
        row.target = target; row.image = nil; row.keyEquivalentModifierMask = .command
        return row
    }
    static func build(translation: [NSMenuItem], screenshots: [NSMenuItem], ocr: [NSMenuItem], settings: NSMenuItem, updater: AppUpdater, target: NSObject?) -> NSMenu {
        let menu = NSMenu()
        let update = NSMenuItem(title: L10n.text("about.updateAvailable"), action: nil, keyEquivalent: "")
        update.image = Design.Icon.symbol("arrow.down.circle")
        update.target = target
        update.tag = updateTag
        menu.addItem(update)
        let updateSeparator = NSMenuItem.separator()
        updateSeparator.tag = updateSeparatorTag
        menu.addItem(updateSeparator)
        refreshUpdateShortcut(in: menu, updater: updater)
        for (index, group) in [(L10n.text("translationGroup"), translation), (L10n.text("screenshot"), screenshots), ("OCR", ocr)].enumerated() {
            let (title, rows) = group
            if index > 0 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: title))
            for row in rows { menu.addItem(row) }
        }
        menu.addItem(.separator()); menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(quitItem(target: target))
        return menu
    }
}
