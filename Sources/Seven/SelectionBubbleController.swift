import AppKit
import ApplicationServices
import Combine
import Foundation

/// Monitors global pointer selection gestures with minimal idle overhead and shows the floating translation badge.
@MainActor
final class SelectionBubbleController {
    var isSuppressed: () -> Bool = { false }
    var onTranslate: ((SelectedText, NSPoint) -> Void)?
    var onOpenSettings: (() -> Void)?

    private let preferences: SelectionBubblePreferences
    private let selectionReader: SelectionReader
    private let badgePanel = SelectionBubblePanel()
    private var enabledObservation: AnyCancellable?
    private var globalSelectionMonitor: Any?
    private var dismissGlobalMonitor: Any?
    private var dismissLocalMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?

    private struct MouseDownContext {
        let quartzPoint: CGPoint
        let timestamp: TimeInterval
        let pid: pid_t
        let windowOwnerPID: pid_t?
        let bundleID: String?
        let appName: String?
        let clickCount: Int
        let modifiers: NSEvent.ModifierFlags
    }

    private struct DownProbeResult: Sendable {
        let ax: SelectionReader.BubbleAccessibilityResult
        let windowFrame: CGRect?
    }

    private struct PendingSelection {
        let selection: SelectedText
        let anchor: NSPoint
        let bundleID: String?
        let appName: String?
    }

    private var mouseDown: MouseDownContext?
    private var downProbe: Task<DownProbeResult, Never>?
    private var inspectTask: Task<Void, Never>?
    private var pending: PendingSelection?

    var isMonitoring: Bool { globalSelectionMonitor != nil }

    init(preferences: SelectionBubblePreferences, selectionReader: SelectionReader) {
        self.preferences = preferences
        self.selectionReader = selectionReader
    }

    func start() {
        enabledObservation = preferences.$isEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.syncMonitoring(enabled: enabled)
            }
    }

    func stop() {
        enabledObservation = nil
        teardownAll()
    }

    func dismissImmediate() {
        cancelInspection()
        hideBadge()
    }

    func refreshInterfaceLanguage() {
        badgePanel.refreshInterfaceLanguage()
    }

    private func syncMonitoring(enabled: Bool) {
        if enabled {
            installSelectionMonitorIfNeeded()
        } else {
            teardownAll()
        }
    }

    private func installSelectionMonitorIfNeeded() {
        guard globalSelectionMonitor == nil else { return }
        globalSelectionMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleGlobalMouseEvent(event)
            }
        }
    }

    private func teardownAll() {
        dismissImmediate()
        if let monitor = globalSelectionMonitor {
            NSEvent.removeMonitor(monitor)
            globalSelectionMonitor = nil
        }
    }

    private func cancelInspection() {
        mouseDown = nil
        downProbe?.cancel()
        downProbe = nil
        inspectTask?.cancel()
        inspectTask = nil
        if !badgePanel.isVisible {
            removeDismissMonitors()
        }
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard preferences.isEnabled else { teardownAll(); return }
        guard SelectionReader.isAccessibilityTrusted else { dismissImmediate(); return }
        guard !isSuppressed() else { dismissImmediate(); return }
        guard !badgePanel.isContextMenuOpen else { return }

        let appKitPointer = NSEvent.mouseLocation
        if event.type == .leftMouseDown, isPointerOverBadge(appKitPointer) {
            return
        }

        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        func flipY(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: primaryMaxY - point.y) }
        let quartzPoint = event.cgEvent?.location ?? flipY(appKitPointer)

        switch event.type {
        case .leftMouseDown:
            dismissImmediate()
            let ownerPID = Self.windowOwnerPID(at: appKitPointer)
            let targetApp: NSRunningApplication?
            if let ownerPID,
               ownerPID != ProcessInfo.processInfo.processIdentifier,
               let ownerApp = NSRunningApplication(processIdentifier: ownerPID) {
                targetApp = ownerApp
            } else {
                targetApp = externalFrontmostApp()
            }
            guard let app = targetApp,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  !preferences.isExcluded(app.bundleIdentifier),
                  !SelectionBubblePolicy.isBlockedHostBundleID(app.bundleIdentifier) else { return }

            let pid = app.processIdentifier
            let blocked = SelectionBubblePolicy.blockedModifiers(forBundleID: app.bundleIdentifier)
            guard event.modifierFlags.intersection(blocked).isEmpty else { return }

            let start = MouseDownContext(
                quartzPoint: quartzPoint,
                timestamp: event.timestamp,
                pid: pid,
                windowOwnerPID: ownerPID,
                bundleID: app.bundleIdentifier,
                appName: app.localizedName,
                clickCount: event.clickCount,
                modifiers: event.modifierFlags
            )
            mouseDown = start
            // Install dismiss monitors as soon as a gesture starts so a scroll wheel immediately after leftMouseUp cannot outrun monitor registration.
            installDismissMonitors()
            let reader = selectionReader
            let treatsEmptyTextAreaAsUnavailable = SelectionBubblePolicy.hasUnreliableCaretTextArea(bundleID: start.bundleID)
            downProbe = Task.detached(priority: .userInitiated) {
                let windowFrame = reader.focusedWindowFrame(applicationPID: pid)
                var result = reader.probeBubbleAccessibility(
                    applicationPID: pid,
                    at: quartzPoint,
                    isIgnoredChromeRole: SelectionBubblePolicy.isIgnoredChromeRole,
                    treatsEmptyTextAreaAsUnavailable: treatsEmptyTextAreaAsUnavailable
                )
                // If the pointer already moved or released before the probe finished, treat it as unavailable so new text is not filtered as stale.
                if case .text = result {
                    let alreadyMoved = await MainActor.run { () -> Bool in
                        let current = flipY(NSEvent.mouseLocation)
                        return (NSEvent.pressedMouseButtons & 1) == 0
                            || hypot(current.x - quartzPoint.x, current.y - quartzPoint.y) >= SelectionBubblePolicy.minimumDragDistance
                    }
                    if alreadyMoved { result = .unavailable }
                }
                return DownProbeResult(ax: result, windowFrame: windowFrame)
            }

        case .leftMouseUp:
            guard let start = mouseDown, let priorTask = downProbe else { return }
            mouseDown = nil

            // Reject gestures that began over a non-activating overlay whose process never became frontmost.
            if let ownerPID = start.windowOwnerPID,
               let frontPID = externalFrontmostApp()?.processIdentifier,
               ownerPID != frontPID {
                cancelInspection()
                return
            }

            let clicks = max(start.clickCount, event.clickCount)
            let dragDistance = hypot(quartzPoint.x - start.quartzPoint.x, quartzPoint.y - start.quartzPoint.y)
            let combinedModifiers = start.modifiers.union(event.modifierFlags)
            let duration = event.timestamp - start.timestamp
            guard SelectionBubblePolicy.shouldInspect(
                dragDistance: dragDistance,
                duration: duration,
                clickCount: clicks,
                modifiers: combinedModifiers,
                bundleID: start.bundleID
            ) else {
                cancelInspection()
                return
            }

            let isShiftClick = clicks == 1 && combinedModifiers.contains(.shift)
            let allowOption = SelectionBubblePolicy.allowsOptionSelectionDrag(forBundleID: start.bundleID)
            let treatsEmptyTextAreaAsUnavailable = SelectionBubblePolicy.hasUnreliableCaretTextArea(bundleID: start.bundleID)
            let fallbackPoints: [CGPoint]
            if dragDistance >= SelectionBubblePolicy.minimumDragDistance {
                let midpoint = CGPoint(
                    x: (start.quartzPoint.x + quartzPoint.x) / 2,
                    y: (start.quartzPoint.y + quartzPoint.y) / 2
                )
                fallbackPoints = [midpoint, start.quartzPoint]
            } else {
                fallbackPoints = []
            }
            let anchor = flipY(quartzPoint)
            installDismissMonitors()

            let reader = selectionReader
            inspectTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if !Task.isCancelled {
                        self.downProbe = nil
                        self.inspectTask = nil
                        if !self.badgePanel.isVisible {
                            self.removeDismissMonitors()
                        }
                    }
                }

                let prior = await priorTask.value
                guard prior.ax != .blocked else { return }

                // 1) Pure Accessibility path (never reads the pasteboard here).
                let delays: [Duration] = clicks == 2
                    ? [.milliseconds(65), .milliseconds(95)]
                    : [.milliseconds(30), .milliseconds(90)]
                for delay in delays {
                    do { try await Task.sleep(for: delay) } catch { return }
                    guard self.activeSourceApp(expectedPID: start.pid, allowOptionHeld: allowOption) != nil else { return }

                    let (result, afterFrame) = await Self.runDetachedCancellable {
                        let axResult = reader.probeBubbleAccessibility(
                            applicationPID: start.pid,
                            at: quartzPoint,
                            fallbackPoints: fallbackPoints,
                            isIgnoredChromeRole: SelectionBubblePolicy.isIgnoredChromeRole,
                            treatsEmptyTextAreaAsUnavailable: treatsEmptyTextAreaAsUnavailable
                        )
                        guard !Task.isCancelled else { return (SelectionReader.BubbleAccessibilityResult.blocked, CGRect?.none) }
                        let frame = reader.focusedWindowFrame(applicationPID: start.pid)
                        return (axResult, frame)
                    }
                    guard let app = self.activeSourceApp(expectedPID: start.pid, allowOptionHeld: allowOption) else { return }
                    guard !SelectionBubblePolicy.didWindowGeometryChange(before: prior.windowFrame, after: afterFrame) else { return }

                    switch result {
                    case .blocked, .none:
                        return
                    case .text(let selection):
                        let changedFromPrior: Bool
                        if case .text(let priorSelection) = prior.ax {
                            changedFromPrior = SelectionBubblePolicy.selectionChanged(current: selection, prior: priorSelection)
                        } else {
                            changedFromPrior = true
                        }
                        guard clicks >= 2 || isShiftClick || changedFromPrior,
                              SelectionBubblePolicy.isValidSelectionText(selection.text) else { return }
                        self.presentBadge(selection, anchor: anchor, app: app)
                        return
                    case .unavailable:
                        continue
                    }
                }

                // 2) Optional active clipboard fallback (strictly skipped when disabled; never reads passive background changes).
                guard self.preferences.allowsClipboardFallback,
                      SelectionBubblePolicy.allowsClipboardFallback(forBundleID: start.bundleID),
                      self.activeSourceApp(expectedPID: start.pid, allowOptionHeld: allowOption) != nil else { return }

                let (afterFrame, menuProbe, role) = await Self.runDetachedCancellable {
                    let frame = reader.focusedWindowFrame(applicationPID: start.pid)
                    guard !Task.isCancelled else {
                        return (CGRect?.none, SelectionReader.CopyMenuProbe.unavailable, String?.none)
                    }
                    let probe = reader.probeCopyMenuItem(applicationPID: start.pid)
                    guard !Task.isCancelled else {
                        return (frame, SelectionReader.CopyMenuProbe.unavailable, String?.none)
                    }
                    let hitRole = reader.elementRole(applicationPID: start.pid, at: quartzPoint)
                    return (frame, probe, hitRole)
                }
                guard !Task.isCancelled,
                      !SelectionBubblePolicy.didWindowGeometryChange(before: prior.windowFrame, after: afterFrame) else { return }

                let allowsKeystroke = SelectionBubblePolicy.allowsSyntheticCopyKey(bundleID: start.bundleID, targetRole: role)
                let plan = SelectionBubblePolicy.clipboardCommandPlan(menu: menuProbe.availability, allowsKeystroke: allowsKeystroke)
                guard plan != .skip,
                      self.activeSourceApp(expectedPID: start.pid, allowOptionHeld: allowOption) != nil else { return }

                let command = SelectionReader.BubbleCopyCommand(plan: plan, menuItem: menuProbe.item)
                let grabbed = await reader.readBubbleUsingClipboardFallback(
                    applicationPID: start.pid,
                    command: command,
                    waitModifiers: start.modifiers.contains(.option) || allowOption,
                    rejectUnverifiableEditorMetadata: treatsEmptyTextAreaAsUnavailable,
                    targetIsFrontmost: { [weak self] in
                        self?.isTargetFrontmostProcess(expectedPID: start.pid) == true
                    }
                )
                if let grabbed,
                   let app = self.activeSourceApp(expectedPID: start.pid, allowOptionHeld: true),
                   SelectionBubblePolicy.isValidSelectionText(grabbed) {
                    self.presentBadge(
                        SelectedText(text: grabbed, appKitBounds: nil, route: .copy),
                        anchor: anchor,
                        app: app
                    )
                }
            }

        default:
            break
        }
    }

    private func presentBadge(_ selection: SelectedText, anchor: NSPoint, app: NSRunningApplication) {
        pending = PendingSelection(
            selection: selection,
            anchor: anchor,
            bundleID: app.bundleIdentifier,
            appName: app.localizedName
        )
        installDismissMonitors()
        badgePanel.show(
            near: anchor,
            triggerMode: preferences.triggerMode,
            sourceAppName: app.localizedName,
            canDisableSourceApp: app.bundleIdentifier != nil,
            actions: SelectionBubblePanel.Actions(
                onTrigger: { [weak self] in self?.triggerPendingTranslation() },
                onOpenSettings: { [weak self] in
                    self?.dismissImmediate()
                    self?.onOpenSettings?()
                },
                onDisableInApp: { [weak self] in
                    guard let self else { return }
                    if let bundleID = self.pending?.bundleID {
                        self.preferences.exclude([bundleID])
                    }
                    self.dismissImmediate()
                },
                onDisableFeature: { [weak self] in
                    self?.preferences.isEnabled = false
                    self?.dismissImmediate()
                }
            )
        )
    }

    private func triggerPendingTranslation() {
        guard let current = pending else {
            dismissImmediate()
            return
        }
        dismissImmediate()
        onTranslate?(current.selection, current.anchor)
    }

    private func installDismissMonitors() {
        if dismissGlobalMonitor == nil {
            dismissGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
            ) { [weak self] event in
                if event.type == .keyDown, SelectionReader.isSynthetic(event) { return }
                MainActor.assumeIsolated {
                    guard let self, !self.badgePanel.isContextMenuOpen else { return }
                    self.dismissImmediate()
                }
            }
        }
        if dismissLocalMonitor == nil {
            dismissLocalMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, !self.badgePanel.isContextMenuOpen else { return }
                    let screenPoint = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
                    let isClickInsideTile = (event.type == .leftMouseDown || event.type == .rightMouseDown)
                        && self.badgePanel.containsWindow(event.window)
                        && self.badgePanel.containsTilePoint(screenPoint)
                    if !isClickInsideTile {
                        self.dismissImmediate()
                    }
                }
                return event
            }
        }
        if appSwitchObserver == nil {
            appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Allow a click on an inactive external window to activate its own app without cancelling the drag.
                    if !self.badgePanel.isVisible,
                       let pendingPID = self.mouseDown?.pid,
                       activatedPID == pendingPID {
                        return
                    }
                    self.dismissImmediate()
                }
            }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = dismissGlobalMonitor { NSEvent.removeMonitor(monitor); dismissGlobalMonitor = nil }
        if let monitor = dismissLocalMonitor { NSEvent.removeMonitor(monitor); dismissLocalMonitor = nil }
        if let observer = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appSwitchObserver = nil
        }
    }

    private func hideBadge() {
        removeDismissMonitors()
        badgePanel.hide()
        pending = nil
    }

    private func externalFrontmostApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    /// Checks only whether `expectedPID` is still the frontmost external process, independent of UI task cancellation.
    internal func isTargetFrontmostProcess(expectedPID: pid_t) -> Bool {
        externalFrontmostApp()?.processIdentifier == expectedPID
    }

    private func activeSourceApp(expectedPID: pid_t, allowOptionHeld: Bool) -> NSRunningApplication? {
        let blocked: NSEvent.ModifierFlags = allowOptionHeld ? [.command, .control] : [.command, .control, .option]
        guard !Task.isCancelled,
              preferences.isEnabled,
              !isSuppressed(),
              SelectionReader.isAccessibilityTrusted,
              NSEvent.modifierFlags.intersection(blocked).isEmpty,
              let app = externalFrontmostApp(),
              app.processIdentifier == expectedPID,
              !preferences.isExcluded(app.bundleIdentifier),
              !SelectionBubblePolicy.isBlockedHostBundleID(app.bundleIdentifier) else { return nil }
        return app
    }

    private func isPointerOverBadge(_ appKitPoint: NSPoint) -> Bool {
        guard let badgeNumber = badgePanel.windowNumber,
              badgePanel.containsTilePoint(appKitPoint) else { return false }
        return NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0) == badgeNumber
    }

    private static func runDetachedCancellable<T: Sendable>(
        _ operation: @escaping @Sendable () -> T
    ) async -> T {
        let task = Task.detached(priority: .userInitiated, operation: operation)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func windowOwnerPID(at appKitPoint: NSPoint) -> pid_t? {
        let windowNumber = NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0)
        guard windowNumber > 0, let windowID = CGWindowID(exactly: windowNumber) else { return nil }
        let options: CGWindowListOption = [.optionOnScreenAboveWindow, .optionIncludingWindow]
        let windows = CGWindowListCopyWindowInfo(options, windowID) as? [[String: Any]]
        guard let match = windows?.last, match[kCGWindowNumber as String] as? CGWindowID == windowID else { return nil }
        return match[kCGWindowOwnerPID as String] as? pid_t
    }
}
