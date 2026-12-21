import AppKit
import Combine
import CoreGraphics

@MainActor
final class ScreenshotShelfEdgeWatcher {
    private var positionObservation: AnyCancellable?
    private var screenObservation: AnyCancellable?
    private var spaceObservation: AnyCancellable?
    private var dwell: Task<Void, Never>?
    private var dwellGeneration: UInt64 = 0
    private var candidate: CGDirectDisplayID?
    private var reopenAfter: ContinuousClock.Instant?
    private var sensors: [(id: CGDirectDisplayID, screen: NSScreen, rect: CGRect)] = []
    nonisolated(unsafe) private var sensorPanels: [NSPanel] = []
    private var position = ScreenshotShelfPosition.manual
    private var resumeTimer: Timer?
    var menuIsTracking = false {
        didSet {
            guard menuIsTracking != oldValue else { return }
            if menuIsTracking {
                removeSensors()
                resetDwell()
            } else if resumeTimer != nil {
                resumeIfIdle()
            } else if position != .manual {
                if isBusy() {
                    pauseWhileBusy()
                } else {
                    installSensors()
                }
            }
        }
    }
    var canOpen: () -> Bool = { false }
    var open: (NSScreen) -> Void = { _ in }
    var screenContextChanged: () -> Void = {}
    /// True while Seven runs its own capture, editor or modal alert, which follow every pointer move themselves.
    var isBusy: () -> Bool = { false }
    /// Whether the transparent edge sensor panels are installed; they stay out while paused or when no edge opens the shelf.
    var isMonitoring: Bool { !sensorPanels.isEmpty }
    internal var activeSensorPanels: [NSPanel] { sensorPanels }
    internal var now: () -> ContinuousClock.Instant = { .now }
    internal var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    internal var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
    internal var secondsSinceLastMouseDown: () -> Double = ScreenshotShelfEdgeWatcher.systemSecondsSinceLastMouseDown
    internal var dwellDelayLimit: Duration = Design.ScreenshotShelf.edgeDwell
    internal var systemUIPriority: (ScreenshotShelfPosition, CGDirectDisplayID) -> Bool = ScreenshotShelfEdgeWatcher.systemUIHasPriority(edge:display:)

    deinit {
        let panels = sensorPanels
        if !panels.isEmpty {
            DispatchQueue.main.async { panels.forEach { $0.orderOut(nil) } }
        }
    }

    func start(preferences: ScreenshotShelfPreferences) {
        // With the feature off no edge opens the shelf, so no sensor strip is installed.
        positionObservation = preferences.$activePosition.combineLatest(preferences.$isEnabled)
            .map { position, enabled in enabled ? position : .manual }
            .removeDuplicates()
            .sink { [weak self] position in self?.configure(position) }
        screenObservation = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                screenContextChanged()
                rebuildSensors(position)
            }
        spaceObservation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.screenContextChanged(); self?.suppressReopen() }
    }

    func stop() {
        positionObservation = nil
        screenObservation = nil
        spaceObservation = nil
        position = .manual
        sensors = []
        removeSensors()
        resetDwell()
        resumeTimer?.invalidate()
        resumeTimer = nil
    }

    /// Removes the edge sensor strips until Seven's own capture, editor or modal alert ends.
    func pauseWhileBusy() {
        guard resumeTimer == nil else { return }
        removeSensors()
        resetDwell()
        let timer = Timer(timeInterval: Design.ScreenshotShelf.busyPollInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.resumeIfIdle()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resumeTimer = timer
    }

    /// Restores the edge sensor strips once nothing keeps the shelf from opening.
    func resumeIfIdle() {
        guard resumeTimer != nil, !isBusy() else { return }
        resumeTimer?.invalidate()
        resumeTimer = nil
        if !menuIsTracking { installSensors() }
    }

    func suppressReopen(at instant: ContinuousClock.Instant? = nil) {
        reopenAfter = (instant ?? now()).advanced(by: .seconds(1))
        resetDwell()
    }

    func isHoverSuppressed(at instant: ContinuousClock.Instant? = nil) -> Bool {
        let current = instant ?? now()
        return menuIsTracking || reopenAfter.map { current < $0 } == true
    }

    private func configure(_ position: ScreenshotShelfPosition) {
        self.position = position
        screenContextChanged()
        rebuildSensors(position)
    }

    private func rebuildSensors(_ position: ScreenshotShelfPosition) {
        removeSensors()
        resetDwell()
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)
        sensors = screens.compactMap { screen in
            guard let id = Self.displayID(screen),
                  let rect = ScreenshotShelfGeometry.triggerRect(for: position, screen: screen.frame, otherScreens: frames)
            else { return nil }
            return (id, screen, rect)
        }
        guard position != .manual, resumeTimer == nil, !menuIsTracking else { return }
        if isBusy() {
            pauseWhileBusy()
        } else {
            installSensors()
        }
    }

    private func installSensors() {
        guard position != .manual, sensorPanels.isEmpty else { return }
        for sensor in sensors {
            let panelFrame = sensor.rect.intersection(sensor.screen.frame)
            guard !panelFrame.isEmpty else { continue }
            let panel = ScreenshotShelfEdgeSensorPanel(
                contentRect: panelFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.level = .screenSaver
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.sharingType = .none

            let view = ScreenshotShelfEdgeSensorView(frame: CGRect(origin: .zero, size: panelFrame.size))
            view.autoresizingMask = [.width, .height]
            let displayID = sensor.id
            view.onEntered = { [weak self] in self?.pointerEntered(display: displayID) }
            view.onMoved = { [weak self] in self?.pointerMoved(display: displayID) }
            view.onExited = { [weak self] in self?.pointerExited(display: displayID) }
            panel.contentView = view
            panel.setFrame(panelFrame, display: false)
            panel.orderFrontRegardless()
            sensorPanels.append(panel)
        }
    }

    private func removeSensors() {
        for panel in sensorPanels { panel.orderOut(nil) }
        sensorPanels.removeAll()
    }

    internal func pointerEntered(display id: CGDirectDisplayID, at instant: ContinuousClock.Instant? = nil) {
        let enteredAt = instant ?? now()
        guard position != .manual else { return }
        if isBusy() {
            pauseWhileBusy()
            return
        }
        guard pressedMouseButtons() == 0, !menuIsTracking, canOpen() else { resetDwell(); return }
        guard id != candidate else { return }
        resetDwell()
        candidate = id
        let edge = position
        let deadline = dwellDeadline(at: enteredAt)
        dwellGeneration &+= 1
        let generation = dwellGeneration
        dwell = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled, let self, self.dwellGeneration == generation else { return }
            self.finishDwell(display: id, edge: edge, enteredAt: enteredAt)
        }
    }

    /// Sliding along the same edge strip (for instance, out of a side Dock's span) retries dwell if none is running.
    internal func pointerMoved(display id: CGDirectDisplayID, at instant: ContinuousClock.Instant? = nil) {
        guard candidate == nil else { return }
        pointerEntered(display: id, at: instant)
    }

    internal func pointerExited(display id: CGDirectDisplayID) {
        guard candidate == id else { return }
        resetDwell()
    }

    internal func dwellDeadline(at instant: ContinuousClock.Instant? = nil) -> ContinuousClock.Instant {
        let start = instant ?? now()
        let normal = start.advanced(by: dwellDelayLimit)
        guard let reopenAfter, reopenAfter > normal else { return normal }
        return reopenAfter
    }

    private func finishDwell(display id: CGDirectDisplayID, edge: ScreenshotShelfPosition, enteredAt: ContinuousClock.Instant) {
        resetDwell()
        if isBusy() {
            pauseWhileBusy()
            return
        }
        let finishedAt = now()
        guard hitDisplay(edge: edge) == id,
              pressedMouseButtons() == 0,
              !hadRecentMouseDown(since: enteredAt, at: finishedAt),
              !isHoverSuppressed(at: finishedAt),
              canOpen(),
              let screen = NSScreen.screens.first(where: { Self.displayID($0) == id }),
              !systemUIPriority(edge, id) else { return }
        open(screen)
    }

    private func hadRecentMouseDown(since enteredAt: ContinuousClock.Instant, at finishedAt: ContinuousClock.Instant) -> Bool {
        let elapsedSinceClick = secondsSinceLastMouseDown()
        let dwellElapsed = max(0, Self.seconds(from: enteredAt.duration(to: finishedAt)))
        return elapsedSinceClick >= 0 && elapsedSinceClick < dwellElapsed
    }

    private func hitDisplay(edge: ScreenshotShelfPosition) -> CGDirectDisplayID? {
        let pointer = pointerLocation()
        return sensors.first { $0.rect.contains(pointer) }?.id
    }

    func resetDwell() {
        dwellGeneration &+= 1
        dwell?.cancel()
        dwell = nil
        candidate = nil
    }

    private static func seconds(from duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    private static func systemSecondsSinceLastMouseDown() -> Double {
        let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .filter { $0 >= 0 }
            .min() ?? .greatestFiniteMagnitude
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func systemUIHasPriority(edge: ScreenshotShelfPosition, display: CGDirectDisplayID) -> Bool {
        let windows = onscreenWindows()
        let displayBounds = CGDisplayBounds(display)
        let dock = dockBounds(on: displayBounds, edge: edge, windows: windows, pid: dockPID(on: edge))
        return systemUIHasPriority(edge: edge, displayBounds: displayBounds, windows: windows,
                                   presentation: NSApp.currentSystemPresentationOptions,
                                   frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                   dock: dock, pointer: CGEvent(source: nil)?.location)
    }

    /// Window Server coordinates throughout (origin at the top left of the main display, y down).
    static func systemUIHasPriority(edge: ScreenshotShelfPosition, displayBounds: CGRect, windows: [[String: Any]]?,
                                    presentation: NSApplication.PresentationOptions, frontmostPID: pid_t?,
                                    dock: CGRect? = nil, pointer: CGPoint? = nil) -> Bool {
        let windows = windows ?? []
        let menuLayer = CGWindowLevelForKey(.popUpMenuWindow)
        if windows.contains(where: { window in
            window[kCGWindowLayer as String] as? Int32 == menuLayer
                && windowBounds(window)?.intersects(displayBounds) == true
        }) { return true }
        // A Dock on the same side keeps its own span; the edge above and below it still opens the shelf.
        if let dock, let pointer, dock.insetBy(dx: -1, dy: -1).contains(pointer) { return true }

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

    /// The Dock's window when it sits along `edge` of the display, ignoring its other full-display layers.
    static func dockBounds(on display: CGRect, edge: ScreenshotShelfPosition, windows: [[String: Any]]?, pid: pid_t?) -> CGRect? {
        guard let pid, let windows, edge.isVertical else { return nil }
        let level = CGWindowLevelForKey(.dockWindow)
        let tolerance = Design.ScreenshotShelf.dockEdgeTolerance
        return windows.lazy.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int32 == level
        }.compactMap { windowBounds($0) }.filter {
            $0.intersects(display) && $0.width > 0 && $0.width <= display.width / 3
                && (edge == .left ? $0.minX <= display.minX + tolerance : $0.maxX >= display.maxX - tolerance)
        }.max { $0.height < $1.height }
    }

    private static func dockPID(on edge: ScreenshotShelfPosition) -> pid_t? {
        guard edge.isVertical, ScreenshotShelfPreferences.dockSide == edge.rawValue else { return nil }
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

/// Click-through edge strip that sits flush against the physical display border without being pushed under the menu bar.
@MainActor
private final class ScreenshotShelfEdgeSensorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Tracking view hosted inside each edge strip; wakes only while the pointer interacts with the 2pt border strip.
@MainActor
private final class ScreenshotShelfEdgeSensorView: NSView {
    var onEntered: () -> Void = {}
    var onMoved: () -> Void = {}
    var onExited: () -> Void = {}
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { onEntered() }
    override func mouseMoved(with event: NSEvent) { onMoved() }
    override func mouseExited(with event: NSEvent) { onExited() }
    override func isAccessibilityElement() -> Bool { false }
}
