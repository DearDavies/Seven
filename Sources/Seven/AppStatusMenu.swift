import AppKit

/// Native flat grouping; rows are supplied by the composition root, preserving action and shortcut ownership.
@MainActor enum AppStatusMenu {
    private static let updateTag = 1
    private static let updateSeparatorTag = 2

    static func refreshUpdateShortcut(in menu: NSMenu, updater: AppUpdater) {
        guard let update = menu.item(withTag: updateTag) else { return }
        update.title = updater.availableVersion.map { L10n.format("about.updateAvailableVersion", $0) }
            ?? L10n.text("about.updateAvailable")
        update.isHidden = !updater.showsUpdateShortcut
        update.image = update.isHidden ? nil : (update.image ?? Design.Icon.symbol("arrow.down.circle"))
        update.action = updater.canCheckForUpdates ? #selector(AppDelegate.checkForSevenUpdates) : nil
        menu.item(withTag: updateSeparatorTag)?.isHidden = update.isHidden
    }

    /// Uses an app action instead of the system terminate: selector to prevent macOS from auto-attaching the quit icon.
    static func quitItem(target: NSObject?) -> NSMenuItem {
        let row = NSMenuItem(title: L10n.text("app.quit"), action: #selector(AppDelegate.quitSeven), keyEquivalent: "q")
        row.target = target; row.image = nil; row.keyEquivalentModifierMask = .command
        return row
    }
    static func build(in menu: NSMenu = NSMenu(), translation: [NSMenuItem], screenshots: [NSMenuItem], ocr: [NSMenuItem], settings: NSMenuItem, updater: AppUpdater, target: NSObject?) -> NSMenu {
        menu.removeAllItems()
        let update = NSMenuItem(title: L10n.text("about.updateAvailable"), action: nil, keyEquivalent: "")
        update.target = target
        update.tag = updateTag
        menu.addItem(update)
        let updateSeparator = NSMenuItem.separator()
        updateSeparator.tag = updateSeparatorTag
        menu.addItem(updateSeparator)
        refreshUpdateShortcut(in: menu, updater: updater)
        let groups = zip(StatusCommand.groups, [translation, screenshots, ocr])
        var hasCommands = false
        for (group, rows) in groups where !rows.isEmpty {
            if hasCommands { menu.addItem(.separator()) }
            hasCommands = true
            menu.addItem(.sectionHeader(title: L10n.text(group.title)))
            for row in rows { menu.addItem(row) }
        }
        if hasCommands { menu.addItem(.separator()) }
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(quitItem(target: target))
        return menu
    }
}
