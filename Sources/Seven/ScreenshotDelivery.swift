import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct ScreenshotApplicationIdentity: Equatable {
    let bundleID: String
    let pid: pid_t
    let launched: Date?
}

@MainActor struct ScreenshotDeliveryTarget {
    let identity: ScreenshotApplicationIdentity
    let name: String
    let icon: NSImage
    private let isRunning: () -> Bool
    private let isAllowed: () -> Bool
    let activate: () -> Void
    var isAvailable: Bool { isAllowed() && isRunning() }

    init?(application: NSRunningApplication, ownPID: pid_t, ownBundleID: String?,
          isAllowed: @escaping (String) -> Bool = { _ in true }) {
        guard let bundleID = application.bundleIdentifier, bundleID != ownBundleID,
              application.processIdentifier != ownPID, application.activationPolicy == .regular,
              !application.isTerminated, isAllowed(bundleID) else { return nil }
        self.init(
            identity: .init(bundleID: bundleID, pid: application.processIdentifier, launched: application.launchDate),
            name: application.localizedName ?? bundleID,
            icon: application.icon ?? NSWorkspace.shared.icon(for: .application),
            isRunning: {
                !application.isTerminated && NSRunningApplication(processIdentifier: application.processIdentifier)
                    .map { $0.bundleIdentifier == bundleID && $0.launchDate == application.launchDate } == true
            },
            activate: {
                _ = Self.requestActivation(sourceIsActive: NSRunningApplication.current.isActive, cooperative: {
                    NSApp.yieldActivation(to: application)
                    return application.activate(from: .current)
                }, direct: {
                    application.activate(options: [])
                })
            },
            isAllowed: { isAllowed(bundleID) }
        )
    }

    static func requestActivation(sourceIsActive: Bool, cooperative: () -> Bool, direct: () -> Bool) -> Bool {
        if sourceIsActive && cooperative() { return true }
        return direct()
    }

    init(identity: ScreenshotApplicationIdentity, name: String, icon: NSImage,
         isRunning: @escaping () -> Bool, activate: @escaping () -> Void, isAllowed: @escaping () -> Bool = { true }) {
        self.identity = identity
        self.name = name
        self.icon = icon
        self.isRunning = isRunning
        self.activate = activate
        self.isAllowed = isAllowed
    }
}

@MainActor final class ScreenshotRecentApplications {
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let workspace: NSWorkspace
    private let preferences: ScreenshotDeliveryPreferences
    private var entries: [ScreenshotDeliveryTarget] = []
    private var preferenceObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    init(workspace: NSWorkspace = .shared, preferences: ScreenshotDeliveryPreferences? = nil) {
        self.workspace = workspace
        self.preferences = preferences ?? .shared
    }

    func start() {
        guard preferenceObserver == nil else { return }
        preferenceObserver = NotificationCenter.default.addObserver(forName: ScreenshotDeliveryPreferences.changed,
                                                                      object: preferences, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTracking() }
        }
        updateTracking()
    }

    func stop() {
        if let preferenceObserver {
            NotificationCenter.default.removeObserver(preferenceObserver)
            self.preferenceObserver = nil
        }
        stopTracking()
    }

    private func stopTracking() {
        workspaceObservers.forEach(workspace.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        entries.removeAll()
    }

    private func updateTracking() {
        guard preferences.tracksApplications else { stopTracking(); return }
        entries.removeAll { !$0.isAvailable }
        guard workspaceObservers.isEmpty else { return }
        record(workspace.frontmostApplication)
        let center = workspace.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                       object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                self?.record(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            }
        })
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.entries.removeAll { !$0.isAvailable } }
        })
    }

    func snapshot() -> [ScreenshotDeliveryTarget] {
        updateTracking()
        guard preferences.tracksApplications else { return [] }
        record(workspace.frontmostApplication)
        return Self.candidates(from: entries, allowed: preferences.allowedBundleIDs)
    }

    private func record(_ app: NSRunningApplication?) {
        guard let app, let target = ScreenshotDeliveryTarget(
            application: app, ownPID: ownPID, ownBundleID: Bundle.main.bundleIdentifier,
            isAllowed: { [preferences] in preferences.allowsDelivery(to: $0) }
        ) else { return }
        Self.record(target, in: &entries)
    }

    static func candidates(from entries: [ScreenshotDeliveryTarget], allowed: Set<String>) -> [ScreenshotDeliveryTarget] {
        Array(entries.lazy.filter { allowed.contains($0.identity.bundleID) && $0.isAvailable }.prefix(3))
    }

    static func record(_ target: ScreenshotDeliveryTarget, in entries: inout [ScreenshotDeliveryTarget]) {
        entries.removeAll { $0.identity.bundleID == target.identity.bundleID || !$0.isAvailable }
        if target.isAvailable { entries.insert(target, at: 0) }
    }
}

@MainActor struct ScreenshotPasteAttempt {
    enum Result: Equatable {
        case pastePosted, noPermission, manualPaste, unavailable, clipboardChanged, cancelled
    }

    var frontmostPID: () -> pid_t?
    var clipboardCount: () -> Int
    var hasPermission: () -> Bool
    var focusReady: (pid_t) async -> Bool
    var sendPaste: (pid_t) -> Bool
    var restoreMinimizedWindow: (pid_t) async -> Bool = { _ in false }
    var wait: () async -> Void = { try? await Task.sleep(for: .milliseconds(40)) }
    var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
    var timeout: Duration = .seconds(2)

    func run(target: ScreenshotDeliveryTarget, clipboardLease: Int,
             windowsClosed: () -> Bool, interrupted: () -> Bool) async -> Result {
        let deadline = now() + timeout
        let pid = target.identity.pid
        var didRequestActivation = false
        var didReachTarget = false
        var didRequestRestore = false
        while now() < deadline {
            if Task.isCancelled { return .cancelled }
            guard clipboardCount() == clipboardLease else { return .clipboardChanged }
            guard !interrupted(), target.isAvailable else { return .unavailable }
            if windowsClosed() {
                if frontmostPID() == pid {
                    didReachTarget = true
                    guard hasPermission() else { return .noPermission }
                    if await focusReady(pid) {
                        if Task.isCancelled { return .cancelled }
                        guard clipboardCount() == clipboardLease else { return .clipboardChanged }
                        guard !interrupted(), now() < deadline, frontmostPID() == pid,
                              windowsClosed(), target.isAvailable else { return .unavailable }
                        guard hasPermission() else { return .noPermission }
                        return sendPaste(pid) ? .pastePosted : .manualPaste
                    } else if !didRequestRestore {
                        didRequestRestore = true
                        if Task.isCancelled { return .cancelled }
                        guard !interrupted(), frontmostPID() == pid, target.isAvailable else { return .unavailable }
                        _ = await restoreMinimizedWindow(pid)
                        continue
                    }
                } else if didReachTarget {
                    return .unavailable
                } else if !didRequestActivation {
                    didRequestActivation = true
                    target.activate()
                }
            }
            await wait()
        }
        if Task.isCancelled { return .cancelled }
        guard clipboardCount() == clipboardLease else { return .clipboardChanged }
        return didReachTarget && !interrupted() && target.isAvailable && frontmostPID() == pid ? .manualPaste : .unavailable
    }

    nonisolated static func isUsableFocusedWindow(
        _ value: CFTypeRef?, readMinimized: (AXUIElement) -> (AXError, Bool?)
    ) -> Bool {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        let (result, minimized) = readMinimized(unsafeBitCast(value, to: AXUIElement.self))
        switch result {
        case .success: return minimized == false
        case .attributeUnsupported, .noValue: return true
        default: return false
        }
    }

    /// Chooses the window to restore when every window of the target is minimized. Windows with an unreadable
    /// minimized state do not count as visible; the focused and main windows are preferred over the window list.
    nonisolated static func minimizedWindowToRestore<Window>(
        preferred: [Window?], windows: [Window], isMinimized: (Window) -> Bool?
    ) -> Window? {
        guard !windows.contains(where: { isMinimized($0) == false }) else { return nil }
        return (preferred.compactMap { $0 } + windows).first { isMinimized($0) == true }
    }

    nonisolated private static func restoreMinimizedWindow(of pid: pid_t) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        func element(_ attribute: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(application, attribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return unsafeBitCast(value, to: AXUIElement.self)
        }
        var list: CFTypeRef?
        let windows = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &list) == .success
            ? (list as? [AXUIElement]) ?? [] : []
        let window = minimizedWindowToRestore(
            preferred: [element(kAXFocusedWindowAttribute), element(kAXMainWindowAttribute)], windows: windows
        ) { window in
            AXUIElementSetMessagingTimeout(window, 0.15)
            var minimized: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success
            else { return nil }
            return minimized as? Bool
        }
        guard let window,
              AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        else { return false }
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return true
    }

    static var system: Self {
        Self(frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
             clipboardCount: { NSPasteboard.general.changeCount },
             hasPermission: { AXIsProcessTrusted() && CGPreflightPostEventAccess() },
             focusReady: { pid in
                 guard NSRunningApplication(processIdentifier: pid)?.isHidden == false else { return false }
                 return await Task.detached(priority: .userInitiated) {
                     let application = AXUIElementCreateApplication(pid)
                     AXUIElementSetMessagingTimeout(application, 0.15)
                     var focusedWindow: CFTypeRef?
                     guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString,
                                                         &focusedWindow) == .success else { return false }
                     return isUsableFocusedWindow(focusedWindow) { window in
                         AXUIElementSetMessagingTimeout(window, 0.15)
                         var minimized: CFTypeRef?
                         let result = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
                         return (result, minimized as? Bool)
                     }
                 }.value
             },
             sendPaste: { NativeCommandEvent.post(keyCode: UInt16(kVK_ANSI_V), to: $0) },
             restoreMinimizedWindow: { pid in
                 guard NSRunningApplication(processIdentifier: pid)?.isHidden == false else { return false }
                 return await Task.detached(priority: .userInitiated) { restoreMinimizedWindow(of: pid) }.value
             })
    }
}

@MainActor final class ScreenshotDeliveryRequest: Equatable {
    let target: ScreenshotDeliveryTarget
    fileprivate let origin: CGRect
    fileprivate let originalPID: pid_t?
    fileprivate var reachedTarget = false
    fileprivate var interrupted = false
    fileprivate weak var captureWindow: NSWindow?
    private weak var coordinator: ScreenshotDeliveryCoordinator?

    fileprivate init(target: ScreenshotDeliveryTarget, origin: CGRect, owner: NSWindow?,
                     coordinator: ScreenshotDeliveryCoordinator) {
        self.target = target
        self.origin = origin
        self.captureWindow = owner
        self.coordinator = coordinator
        originalPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func copied(clipboardLease: Int, editorWindow: NSWindow?) {
        coordinator?.deliver(self, clipboardLease: clipboardLease, editorWindow: editorWindow)
    }

    func cancel() { coordinator?.cancel(self) }

    nonisolated static func == (lhs: ScreenshotDeliveryRequest, rhs: ScreenshotDeliveryRequest) -> Bool { lhs === rhs }
}

@MainActor final class ScreenshotDeliveryCoordinator {
    private let attempt: ScreenshotPasteAttempt
    private var feedback: ScreenshotFeedback?
    private var current: ScreenshotDeliveryRequest?
    private var task: Task<Void, Never>?
    private var listeners: [Any] = []
    private var activation: NSObjectProtocol?

    init(attempt: ScreenshotPasteAttempt? = nil) {
        self.attempt = attempt ?? .system
    }

    func begin(_ target: ScreenshotDeliveryTarget, from button: NSView) -> ScreenshotDeliveryRequest {
        cancel()
        let bounds = button.convert(button.bounds, to: nil)
        let origin = button.window?.convertToScreen(bounds) ?? CGRect(origin: NSEvent.mouseLocation, size: .zero)
        let request = ScreenshotDeliveryRequest(target: target, origin: origin, owner: button.window,
                                                coordinator: self)
        current = request
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let timestamp = NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak request] event in
            MainActor.assumeIsolated { Self.interrupt(request, for: event, after: timestamp) }
        }) { listeners.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak request] event in
            MainActor.assumeIsolated { Self.interrupt(request, for: event, after: timestamp) }
            return event
        }) { listeners.append(local) }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                        object: nil, queue: .main) { [weak request] note in
            MainActor.assumeIsolated {
                guard let request, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                if app.processIdentifier == request.target.identity.pid { request.reachedTarget = true }
                else if request.reachedTarget || (app.processIdentifier != request.originalPID
                    && app.processIdentifier != ProcessInfo.processInfo.processIdentifier) { request.interrupted = true }
            }
        }
        task = Task { [weak self, weak request] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let request else { return }
            request.interrupted = true
            self?.removeListeners()
        }
        return request
    }

    private static func interrupt(_ request: ScreenshotDeliveryRequest?, for event: NSEvent, after timestamp: TimeInterval) {
        guard event.timestamp > timestamp, !SelectionReader.isSynthetic(event) else { return }
        request?.interrupted = true
    }

    fileprivate func deliver(_ request: ScreenshotDeliveryRequest, clipboardLease: Int, editorWindow: NSWindow?) {
        guard current === request else { return }
        task?.cancel()
        let attempt = self.attempt
        task = Task { [weak self, weak editorWindow] in
            let result = await attempt.run(target: request.target, clipboardLease: clipboardLease, windowsClosed: {
                editorWindow?.isVisible != true && request.captureWindow?.isVisible != true
            }, interrupted: { request.interrupted })
            guard let self, self.current === request, !Task.isCancelled else { return }
            self.cancel()
            switch result {
            case .pastePosted, .cancelled: break
            case .noPermission:
                self.showFeedback(L10n.text("capture.deliver.manualPaste"), near: request.origin) {
                    PermissionGuide.shared.authorize(.accessibility)
                }
            case .manualPaste:
                self.showFeedback(L10n.text("capture.deliver.manualPaste"), near: request.origin)
            case .unavailable:
                self.showFeedback(L10n.format("capture.deliver.switchFailed", request.target.name), near: request.origin)
            case .clipboardChanged:
                self.showFeedback(L10n.text("capture.deliver.clipboardChanged"), near: request.origin)
            }
        }
    }

    func cancel(_ request: ScreenshotDeliveryRequest? = nil) {
        guard request == nil || current === request else { return }
        task?.cancel()
        task = nil
        current = nil
        removeListeners()
        feedback?.close()
    }

    private func showFeedback(_ message: String, near origin: CGRect, help: (() -> Void)? = nil) {
        let feedback = self.feedback ?? ScreenshotFeedback()
        self.feedback = feedback
        feedback.show(message, near: origin, help: help)
    }

    private func removeListeners() {
        listeners.forEach(NSEvent.removeMonitor)
        listeners.removeAll()
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }
}
