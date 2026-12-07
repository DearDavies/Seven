import AppKit
import Combine

@MainActor
final class ScreenshotShelfEdgeWatcher {
    private var global: Any?
    private var local: Any?
    private var positionObservation: AnyCancellable?
    private var screenObservation: AnyCancellable?
    private var spaceObservation: AnyCancellable?
    private var dwell: Task<Void, Never>?
    private var candidate: CGDirectDisplayID?
    private var cooldown: ContinuousClock.Instant = .now
    private var sensors: [(id: CGDirectDisplayID, rect: CGRect)] = []
    var menuIsTracking = false {
        didSet { if menuIsTracking { resetDwell() } }
    }
    var canOpen: () -> Bool = { false }
    var open: (NSScreen) -> Void = { _ in }
    var screenContextChanged: () -> Void = {}

    func start(preferences: ScreenshotShelfPreferences) {
        positionObservation = preferences.$position.removeDuplicates().sink { [weak self] position in
            self?.configure(position)
        }
        screenObservation = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self, weak preferences] _ in
                guard let preferences else { return }
                self?.screenContextChanged()
                self?.rebuildSensors(preferences.position)
            }
        spaceObservation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.screenContextChanged(); self?.suppressReopen() }
    }

    func stop() {
        positionObservation = nil
        screenObservation = nil
        spaceObservation = nil
        removeMonitors()
        resetDwell()
    }

    func suppressReopen() {
        cooldown = .now.advanced(by: .seconds(1))
        resetDwell()
    }

    private func configure(_ position: ScreenshotShelfPosition) {
        screenContextChanged()
        removeMonitors()
        resetDwell()
        rebuildSensors(position)
        guard position != .manual else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.pointer(event, edge: position)
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.pointer(event, edge: position)
            return event
        }
    }

    private func removeMonitors() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
    }

    private func rebuildSensors(_ position: ScreenshotShelfPosition) {
        resetDwell()
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)
        sensors = screens.compactMap { screen in
            guard let id = Self.displayID(screen),
                  let rect = ScreenshotShelfGeometry.triggerRect(for: position, screen: screen.frame, otherScreens: frames)
            else { return nil }
            return (id, rect)
        }
    }

    private func pointer(_ event: NSEvent, edge: ScreenshotShelfPosition) {
        guard event.type == .mouseMoved else { resetDwell(); return }
        guard NSEvent.pressedMouseButtons == 0, !menuIsTracking, ContinuousClock.now >= cooldown,
              let id = hitDisplay(), canOpen() else { resetDwell(); return }
        guard id != candidate else { return }
        resetDwell()
        candidate = id
        dwell = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self else { return }
            self.resetDwell()
            guard self.hitDisplay() == id, NSEvent.pressedMouseButtons == 0, !self.menuIsTracking, self.canOpen(),
                  let screen = NSScreen.screens.first(where: { Self.displayID($0) == id }),
                  !Self.systemUIHasPriority(edge: edge, screen: screen, display: id) else { return }
            self.open(screen)
        }
    }

    private func hitDisplay() -> CGDirectDisplayID? {
        let pointer = NSEvent.mouseLocation
        return sensors.first { $0.rect.contains(pointer) }?.id
    }

    func resetDwell() {
        dwell?.cancel()
        dwell = nil
        candidate = nil
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func systemUIHasPriority(edge: ScreenshotShelfPosition, screen: NSScreen, display: CGDirectDisplayID) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return edge == .top }
        let displayBounds = CGDisplayBounds(display)
        let menuLayer = CGWindowLevelForKey(.popUpMenuWindow)
        let normalLayer = CGWindowLevelForKey(.normalWindow)
        return windows.contains { window in
            guard let layer = window[kCGWindowLayer as String] as? Int32,
                  let value = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: value as CFDictionary),
                  bounds.intersects(displayBounds) else { return false }
            if layer == menuLayer { return true }
            // A full-screen Space can reveal its menu bar during the dwell. Use the visible application
            // surface, rather than a transient change in visibleFrame, to preserve system priority.
            return edge == .top && layer == normalLayer
                && bounds.minX <= displayBounds.minX + 1 && bounds.maxX >= displayBounds.maxX - 1
                && bounds.minY <= displayBounds.minY + screen.safeAreaInsets.top + 1
                && bounds.maxY >= displayBounds.maxY - 1
        }
    }
}
