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

/// An Accessibility window element; AXUIElement references are immutable and safe to pass between threads.
struct ScreenshotRestorableWindow: Equatable, @unchecked Sendable {
    let element: AXUIElement

    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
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
    var findMinimizedWindow: (pid_t, Duration) async -> ScreenshotRestorableWindow? = { _, _ in nil }
    var restoreWindow: (ScreenshotRestorableWindow) async -> Bool = { _ in false }
    /// The app key presses go to, which a panel can take without its app coming forward; nil when the system does not say.
    var keyboardOwner: () async -> pid_t? = { nil }
    var raiseFocusedWindow: (pid_t) async -> Void = { _ in }
    /// Whether the window an app names as focused can really be seen: a search bar that closed is still named for a moment.
    var showsFocusedWindow: (pid_t) async -> Bool = { _ in true }
    var handKeyboard: (pid_t) async -> Void = { _ in }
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
        func blocked() -> Result? {
            if Task.isCancelled { return .cancelled }
            guard clipboardCount() == clipboardLease else { return .clipboardChanged }
            guard !interrupted(), now() < deadline, frontmostPID() == pid,
                  windowsClosed(), target.isAvailable else { return .unavailable }
            guard hasPermission() else { return .noPermission }
            return nil
        }
        while now() < deadline {
            if Task.isCancelled { return .cancelled }
            guard clipboardCount() == clipboardLease else { return .clipboardChanged }
            guard !interrupted(), target.isAvailable else { return .unavailable }
            if windowsClosed() {
                if frontmostPID() == pid {
                    didReachTarget = true
                    guard hasPermission() else { return .noPermission }
                    if await focusReady(pid) {
                        if let result = blocked() { return result }
                        return sendPaste(pid) ? .pastePosted : .manualPaste
                    } else if !didRequestRestore {
                        didRequestRestore = true
                        if let result = blocked() { return result }
                        if let window = await findMinimizedWindow(pid, deadline - now()) {
                            if let result = blocked() { return result }
                            guard await restoreWindow(window) else { return blocked() ?? .manualPaste }
                        }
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

    /// Pastes where the cursor was before the shelf took the keyboard, which may be a floating panel over the app in front.
    /// `source` is the app that had it, nil when the system did not say. Ends without a word when that panel has closed or the
    /// user has moved on: what they copied is still on the clipboard.
    func pasteAtCursor(from source: pid_t?, clipboardLease: Int, keyboardReleased: () -> Bool, movedOn: () -> Bool) async {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let deadline = now() + timeout
        let front = frontmostPID()
        guard source != ownPID else { return }
        var home = source
        var wasReleased = false
        var passes = 0
        var misses = 0
        func mayPaste() -> Bool {
            !Task.isCancelled && now() < deadline && clipboardCount() == clipboardLease && !movedOn()
                && frontmostPID() == front && (keyboardReleased() || !wasReleased)
        }
        while mayPaste() {
            if keyboardReleased() {
                wasReleased = true
                let owner = await keyboardOwner() ?? front
                if home == nil, owner != ownPID { home = owner }
                var isBack = false
                if let home, owner == home { isBack = await focusReady(home) }
                if let home, isBack, home != front { isBack = await showsFocusedWindow(home) }
                if let home, isBack {
                    passes += 1
                    misses = 0
                    guard mayPaste() else { return }
                    // The system names the owner before the app itself has noticed, so one sighting is not enough. A panel of
                    // an app that is not in front may even be left without the keyboard until its window is raised.
                    if passes == (home == front ? 2 : 3) { _ = sendPaste(home); return }
                    if passes == 2 { await raiseFocusedWindow(home) }
                } else {
                    passes = 0
                    // A panel that closed when it lost the keyboard is not waited for: opened again, it is for something else.
                    if home != nil, home != front, owner != ownPID { misses += 1 }
                    if misses == Self.missesUntilGone { return }
                }
            }
            await wait()
        }
    }

    private static let missesUntilGone = 4

    /// Gives the keyboard to the app in front when the panel that had it before the shelf has closed, as search bars do once
    /// the user clicks elsewhere. The system then leaves it with nobody, and clicking in the app does not bring it back.
    func returnKeyboard(from source: pid_t, ownWindowHasKeyboard: () -> Bool) async {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let deadline = now() + timeout / 2
        guard let front = frontmostPID(), source != front, source != ownPID, hasPermission() else { return }
        var misses = 0
        while !Task.isCancelled, now() < deadline, frontmostPID() == front {
            let owner = await keyboardOwner()
            if owner == ownPID || ownWindowHasKeyboard() {
                misses = 0
            } else if let owner, owner != source {
                return
            } else {
                var isOpen = false
                if owner == source { isOpen = await showsFocusedWindow(source) }
                misses = isOpen ? 0 : misses + 1
                if misses == Self.missesUntilGone {
                    guard !Task.isCancelled, frontmostPID() == front, !ownWindowHasKeyboard() else { return }
                    await handKeyboard(front)
                    return
                }
            }
            await wait()
        }
    }

    /// The app key presses go to right now. Quick enough to ask before the shelf takes the keyboard.
    nonisolated static func currentKeyboardOwner(timeout: Float = 0.05) -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(unsafeBitCast(value, to: AXUIElement.self), &pid) == .success ? pid : nil
    }

    nonisolated private static func focusedWindow(of pid: pid_t) -> AXUIElement? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = unsafeBitCast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, 0.15)
        return window
    }

    nonisolated private static func focusedWindowIsOnScreen(of pid: pid_t) -> Bool {
        guard let window = focusedWindow(of: pid) else { return false }
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, CFGetTypeID(position) == AXValueGetTypeID(), let size, CFGetTypeID(size) == AXValueGetTypeID()
        else { return false }
        var frame = CGRect.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &frame.origin),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &frame.size) else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid, window[kCGWindowAlpha as String] as? Double ?? 0 > 0,
                  let value = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: value as CFDictionary) else { return false }
            return bounds.intersects(frame)
        }
    }

    /// Activating an app that is in front already does nothing, so Seven comes forward for a moment and steps back.
    private static func handKeyboard(to pid: pid_t) async {
        guard let application = NSRunningApplication(processIdentifier: pid) else { return }
        let open = NSApp.windows.filter(\.isVisible)
        // Once asked to come forward Seven must step back, so calling off the paste or the shelf does not stop this halfway.
        await Task {
            NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<15 where !NSApp.isActive { try? await Task.sleep(for: .milliseconds(20)) }
            guard NSApp.isActive else { return }
            // A window that was open takes the keyboard by itself here; one that was not is where the user went.
            if let window = NSApp.keyWindow, !open.contains(window) { return }
            application.activate(options: [])
        }.value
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

    /// Chooses the window to restore only when the window list was read, is non-empty and every window reads as
    /// minimized. The focused and main windows are preferred when they belong to that list.
    nonisolated static func minimizedWindowToRestore<Window: Equatable>(
        preferred: [Window?], windows: [Window]?, isMinimized: (Window) -> Bool?
    ) -> Window? {
        guard let windows, !windows.isEmpty, windows.allSatisfy({ isMinimized($0) == true }) else { return nil }
        return preferred.compactMap { $0 }.first(where: windows.contains) ?? windows.first
    }

    nonisolated private static func minimizedWindow(of pid: pid_t,
                                                    until end: ContinuousClock.Instant) -> ScreenshotRestorableWindow? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        func element(_ value: CFTypeRef?) -> ScreenshotRestorableWindow? {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return ScreenshotRestorableWindow(element: unsafeBitCast(value, to: AXUIElement.self))
        }
        func attribute(_ name: String) -> CFTypeRef? {
            guard ContinuousClock.now < end else { return nil }
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(application, name as CFString, &value) == .success ? value : nil
        }
        guard let list = attribute(kAXWindowsAttribute), CFGetTypeID(list) == CFArrayGetTypeID() else { return nil }
        let items = (list as? [AnyObject]) ?? []
        let windows = items.compactMap { element($0) }
        guard !windows.isEmpty, windows.count == items.count else { return nil }
        return minimizedWindowToRestore(
            preferred: [element(attribute(kAXFocusedWindowAttribute)), element(attribute(kAXMainWindowAttribute))],
            windows: windows
        ) { window in
            guard ContinuousClock.now < end else { return nil }
            AXUIElementSetMessagingTimeout(window.element, 0.15)
            var minimized: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window.element, kAXMinimizedAttribute as CFString, &minimized) == .success,
                  let minimized, CFGetTypeID(minimized) == CFBooleanGetTypeID() else { return nil }
            return CFBooleanGetValue(unsafeBitCast(minimized, to: CFBoolean.self))
        }
    }

    nonisolated private static func restore(_ window: ScreenshotRestorableWindow) -> Bool {
        AXUIElementSetMessagingTimeout(window.element, 0.15)
        guard AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        else { return false }
        _ = AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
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
             findMinimizedWindow: { pid, budget in
                 let end = ContinuousClock.now + budget
                 guard NSRunningApplication(processIdentifier: pid)?.isHidden == false else { return nil }
                 return await Task.detached(priority: .userInitiated) { minimizedWindow(of: pid, until: end) }.value
             },
             restoreWindow: { window in
                 await Task.detached(priority: .userInitiated) { restore(window) }.value
             },
             keyboardOwner: {
                 await Task.detached(priority: .userInitiated) { currentKeyboardOwner(timeout: 0.15) }.value
             },
             raiseFocusedWindow: { pid in
                 await Task.detached(priority: .userInitiated) {
                     guard let window = focusedWindow(of: pid) else { return }
                     _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                 }.value
             },
             showsFocusedWindow: { pid in
                 await Task.detached(priority: .userInitiated) { focusedWindowIsOnScreen(of: pid) }.value
             },
             handKeyboard: { await handKeyboard(to: $0) })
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
    private var keyboardReturn: (source: pid_t, task: Task<Void, Never>)?
    /// While Seven comes forward only to pass the keyboard on, its shelf must not take it.
    private(set) var isPassingKeyboard = false

    init(attempt: ScreenshotPasteAttempt? = nil) {
        self.attempt = attempt ?? .system
    }

    /// Pastes what was just copied where the user was typing, without switching apps: into a window of Seven's own when one
    /// had the keyboard, otherwise into `source`, the app that had it. Only a missing permission is worth a message; anything
    /// else shows on the user's own screen, such as no cursor in a text field.
    func pasteInPlace(into window: NSWindow?, from source: pid_t? = nil, near origin: CGRect, clipboardLease: Int) {
        // While the keyboard is still on its way back the system names no owner; it is owed to the same app as before.
        let source = source ?? keyboardReturn?.source
        cancel()
        if let window {
            pasteLocally(into: window, clipboardLease: clipboardLease)
            return
        }
        guard attempt.hasPermission() else {
            showFeedback(L10n.text("capture.deliver.manualPaste"), near: origin) {
                PermissionGuide.shared.authorize(.accessibility)
            }
            return
        }
        // Typing goes on where the paste lands and a second click on the card means the same one, so only a click in
        // another app says the user has moved on. One in Seven's own windows takes the keyboard back.
        var movedOn = false
        if let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { _ in
            MainActor.assumeIsolated { movedOn = true }
        }) { listeners.append(clicks) }
        task = Task { [weak self, attempt] in
            await attempt.pasteAtCursor(from: source, clipboardLease: clipboardLease,
                                        keyboardReleased: { NSApp.keyWindow == nil }, movedOn: { movedOn })
            guard let self, !Task.isCancelled else { return }
            task = nil
            removeListeners()
            returnKeyboard(from: source)
        }
    }

    /// Called whenever the shelf lets go of the keyboard; does something only when nobody would have it.
    func returnKeyboard(from source: pid_t?) {
        // A paste under way needs the keyboard to stay put, and sees to this once it is done.
        guard let source, task == nil else { return }
        keyboardReturn?.task.cancel()
        var attempt = attempt
        attempt.handKeyboard = { [weak self, hand = attempt.handKeyboard] pid in
            self?.isPassingKeyboard = true
            await hand(pid)
            self?.isPassingKeyboard = false
        }
        keyboardReturn = (source, Task { [weak self, attempt] in
            await attempt.returnKeyboard(from: source, ownWindowHasKeyboard: { NSApp.keyWindow != nil })
            if !Task.isCancelled { self?.keyboardReturn = nil }
        })
    }

    /// Seven's own windows need no simulated key press, and so no permission.
    private func pasteLocally(into window: NSWindow, clipboardLease: Int) {
        task = Task { [weak self, weak window, attempt] in
            let deadline = attempt.now() + attempt.timeout
            while window?.isKeyWindow != true, attempt.now() < deadline, !Task.isCancelled { await attempt.wait() }
            guard let self, !Task.isCancelled else { return }
            task = nil
            guard window?.isKeyWindow == true, attempt.clipboardCount() == clipboardLease else { return }
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        }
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
        keyboardReturn?.task.cancel()
        keyboardReturn = nil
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
