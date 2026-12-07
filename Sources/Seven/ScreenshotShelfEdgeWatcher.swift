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
    private var reopenAfter: ContinuousClock.Instant?
    private var sensors: [(id: CGDirectDisplayID, screen: NSScreen, rect: CGRect)] = []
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

    func suppressReopen(at now: ContinuousClock.Instant = .now) {
        reopenAfter = now.advanced(by: .seconds(1))
        resetDwell()
    }

    func isHoverSuppressed(at now: ContinuousClock.Instant = .now) -> Bool {
        menuIsTracking || reopenAfter.map { now < $0 } == true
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
            return (id, screen, rect)
        }
    }

    private func pointer(_ event: NSEvent, edge: ScreenshotShelfPosition) {
        guard event.type == .mouseMoved else { resetDwell(); return }
        guard NSEvent.pressedMouseButtons == 0, !isHoverSuppressed(),
              canOpen(), let id = hitDisplay(edge: edge) else { resetDwell(); return }
        guard id != candidate else { return }
        resetDwell()
        candidate = id
        dwell = Task { [weak self] in
            do { try await Task.sleep(for: Design.ScreenshotShelf.edgeDwell) } catch { return }
            guard let self else { return }
            self.resetDwell()
            guard self.hitDisplay(edge: edge) == id, NSEvent.pressedMouseButtons == 0, !self.isHoverSuppressed(), self.canOpen(),
                  let screen = NSScreen.screens.first(where: { Self.displayID($0) == id }),
                  !Self.systemUIHasPriority(edge: edge, display: id) else { return }
            self.open(screen)
        }
    }

    private func hitDisplay(edge: ScreenshotShelfPosition) -> CGDirectDisplayID? {
        let pointer = NSEvent.mouseLocation
        return sensors.first { sensor in
            if edge == .top { return sensor.rect.contains(pointer) }
            let frame = sensor.screen.frame
            guard frame.insetBy(dx: 0, dy: -1).contains(pointer) else { return false }
            let offset = max(0, sensor.screen.visibleFrame.minY - frame.minY)
            return sensor.rect.offsetBy(dx: 0, dy: offset).contains(pointer)
        }?.id
    }

    func resetDwell() {
        dwell?.cancel()
        dwell = nil
        candidate = nil
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func systemUIHasPriority(edge: ScreenshotShelfPosition, display: CGDirectDisplayID) -> Bool {
        let windows = onscreenWindows()
        let displayBounds = CGDisplayBounds(display)
        let dock = edge == .bottom ? bottomDockBounds(on: displayBounds, windows: windows, pid: bottomDockPID()) : nil
        return systemUIHasPriority(edge: edge, displayBounds: displayBounds, windows: windows,
                                   presentation: NSApp.currentSystemPresentationOptions,
                                   frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                   dock: dock, pointer: CGEvent(source: nil)?.location)
    }

    static func systemUIHasPriority(edge: ScreenshotShelfPosition, displayBounds: CGRect, windows: [[String: Any]]?,
                                    presentation: NSApplication.PresentationOptions, frontmostPID: pid_t?,
                                    dock: CGRect? = nil, pointer: CGPoint? = nil) -> Bool {
        let windows = windows ?? []
        let menuLayer = CGWindowLevelForKey(.popUpMenuWindow)
        if windows.contains(where: { window in
            window[kCGWindowLayer as String] as? Int32 == menuLayer
                && windowBounds(window)?.intersects(displayBounds) == true
        }) { return true }
        if edge == .bottom, let dock, let pointer,
           dock.insetBy(dx: -1, dy: -1).contains(pointer) { return true }

        // Full-screen mode reserves the top edge on the active application's display.
        guard edge == .top, presentation.contains(.fullScreen) else { return false }
        guard let frontmostPID else { return true }
        let normalLayer = CGWindowLevelForKey(.normalWindow)
        let foregroundWindow = windows.lazy.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == frontmostPID
                && $0[kCGWindowLayer as String] as? Int32 == normalLayer
        }.compactMap { windowBounds($0) }.first { !$0.isEmpty }
        guard let foregroundWindow else { return true }
        return displayBounds.contains(CGPoint(x: foregroundWindow.midX, y: foregroundWindow.midY))
    }

    static func bottomDockTop(on screen: NSScreen) -> CGFloat? {
        guard let id = displayID(screen), let pid = bottomDockPID() else { return nil }
        let display = CGDisplayBounds(id)
        guard let dock = bottomDockBounds(on: display, windows: onscreenWindows(), pid: pid) else { return nil }
        // Window Server coordinates increase downward. Convert the Dock's top back to AppKit.
        return screen.frame.minY + display.maxY - dock.minY
    }

    static func bottomDockBounds(on display: CGRect, windows: [[String: Any]]?, pid: pid_t?) -> CGRect? {
        guard let pid, let windows else { return nil }
        let level = CGWindowLevelForKey(.dockWindow)
        return windows.lazy.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int32 == level
        }.compactMap { windowBounds($0) }.filter {
            $0.intersects(display) && $0.height > 0 && $0.height <= display.height / 3
                && $0.maxY >= display.maxY - Design.ScreenshotShelf.dockEdgeTolerance
        }.max { $0.width < $1.width }
    }

    private static func bottomDockPID() -> pid_t? {
        guard ScreenshotShelfPreferences.dockIsAtBottom else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    private static func onscreenWindows() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }

    private static func windowBounds(_ window: [String: Any]) -> CGRect? {
        guard let value = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: value as CFDictionary)
    }
}
