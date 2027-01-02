import AppKit

@MainActor
enum AppAlert {
    @discardableResult
    static func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        present(alert.window) { alert.runModal() }
    }

    /// Opens a file chooser or save panel.
    static func runModal(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        present(panel) { panel.runModal() }
    }

    /// For a file panel that opens without blocking the app.
    static func raiseAboveOwnOverlays(_ panel: NSSavePanel) {
        if let level = levelAboveOwnOverlays(for: panel), level > panel.level { panel.level = level }
    }

    private static func present(_ window: NSWindow, run: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        guard let level = levelAboveOwnOverlays(for: window) else {
            NSApp.activate(ignoringOtherApps: true)
            return run()
        }
        let previousKey = NSApp.keyWindow
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // AppKit resets a modal window's level as it opens and whenever the app becomes active or inactive.
        raise(window, to: level)
        let observers = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { raise(window, to: level) }
            }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        NSApp.activate(ignoringOtherApps: true)
        let response = run()
        // Hands the keyboard back, so Esc reaches the overlay again.
        if let previousKey, previousKey.isVisible { previousKey.makeKey() }
        return response
    }

    /// Takes effect on the next turn of the modal run loop, after AppKit has set its own level.
    private static func raise(_ window: NSWindow, to level: NSWindow.Level) {
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated {
                if NSApp.modalWindow === window { window.level = level }
            }
        }
    }

    /// A modal window blocks every other window of the app, so one that opens beneath a capture overlay or a large pin
    /// can neither be seen nor let the overlay be closed. Returns nil when nothing of Seven's would cover it.
    private static func levelAboveOwnOverlays(for window: NSWindow) -> NSWindow.Level? {
        let covering = NSApp.windows.filter { other in
            guard other !== window, other.isVisible, !other.ignoresMouseEvents, other.level >= .modalPanel else { return false }
            // Modal windows open near the middle of a screen; the menu bar item and edge windows never cover them.
            return NSScreen.screens.contains { screen in
                screen.frame.insetBy(dx: screen.frame.width / 8, dy: screen.frame.height / 8).intersects(other.frame)
            }
        }
        // Clears the toolbars and option cards an overlay keeps one or two levels above itself.
        return covering.map(\.level.rawValue).max().map { NSWindow.Level(rawValue: $0 + 5) }
    }

    static func confirmPermission(
        _ permission: PermissionGuide.Permission,
        present: (NSAlert) -> NSApplication.ModalResponse,
        authorize: ((PermissionGuide.Permission) -> Void)?,
        onGranted: (() -> Void)? = nil
    ) {
        let alert = NSAlert()
        let (title, settingsButton) = switch permission {
        case .screenRecording: ("sevenNeedsScreenRecordingPermissionToCapture", "openScreenRecordingSettings")
        case .accessibility: ("accessibilityPermissionRequired", "openAccessibilitySettings")
        }
        alert.messageText = L10n.text(title)
        alert.addButton(withTitle: L10n.text(settingsButton))
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"

        let previousApplication = authorize == nil ? NSWorkspace.shared.frontmostApplication : nil
        guard present(alert) == .alertFirstButtonReturn else { return }
        if let authorize {
            authorize(permission)
        } else {
            PermissionGuide.shared.authorize(permission, returningTo: previousApplication, onGranted: onGranted)
        }
    }
}
