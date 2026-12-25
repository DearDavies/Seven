import ApplicationServices
import Darwin
import os

/// Runtime AX mode of the target app, not system TCC authorization; never reads titles, text, or input values.
enum FrozenSmartAccessibilityAttribute: String, CaseIterable, Sendable {
    case manual = "AXManualAccessibility"
    case enhanced = "AXEnhancedUserInterface"
}
protocol FrozenSmartAccessibilityAttributes: Sendable {
    func read(_ attribute: FrozenSmartAccessibilityAttribute, in pid: pid_t) -> Bool?
    @discardableResult
    func set(_ value: Bool, for attribute: FrozenSmartAccessibilityAttribute, in pid: pid_t) -> AXError
    func launchDate(of pid: pid_t) -> Date?
}
struct SystemFrozenSmartAccessibilityAttributes: FrozenSmartAccessibilityAttributes {
    /// Read from the kernel: `NSRunningApplication.launchDate` is nil for apps that were not opened through Launch Services.
    func launchDate(of pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }
    private func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        // Mode switches run once per app in the background, and an idle browser can take longer than a hover query's 50 ms to answer.
        AXUIElementSetMessagingTimeout(app, 0.25)
        return app
    }
    func read(_ attribute: FrozenSmartAccessibilityAttribute, in pid: pid_t) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application(pid), attribute.rawValue as CFString, &value) == .success else { return nil }
        return value as? Bool
    }
    func set(_ value: Bool, for attribute: FrozenSmartAccessibilityAttribute, in pid: pid_t) -> AXError {
        // AppKit may return notImplemented even after changing the mode; callers must read back to verify rather than trusting the status code alone.
        AXUIElementSetAttributeValue(application(pid), attribute.rawValue as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
    }
}

/// A selection session owns on-demand AX mode activation; finishing immediately blocks new preparations and restores external state in the background.
/// Closing the screenshot overlay must not block on cross-process AX calls; callers can await the returned task to confirm restoration.
/// Prefers Electron's manual mode; never overwrites a mode that was already true and never guesses prior values of unreadable attributes.
struct FrozenSmartAccessibilitySession: Sendable {
    /// Shared by every capture until Seven quits. Browsers drop their page tree with the mode and take about 2 s to rebuild it,
    /// so restoring after each capture would leave page content unrecognized in the next one too.
    static let captures = FrozenSmartAccessibilitySession()
    // Cold-started WebKit trees take ~2.6s to publish; input replacement waits this long for a focused control.
    static let warmupTimeout: TimeInterval = 3
    /// How long hovering keeps asking a newly enabled app again. Chrome takes about 2 s on an M4; slower Macs get a margin.
    /// Queries only repeat while nothing finer than a container is found and never hold up selecting, so this can be generous.
    static let treePublishTimeout: TimeInterval = 10
    static let warmupInterval: Duration = .milliseconds(100)
    private struct ModeChange: Sendable {
        let attribute: FrozenSmartAccessibilityAttribute
        // Electron may take several polling intervals after enabling before the readback reflects the updated value.
        let restoreWhilePending: Bool
        /// The capture session lasts until Seven quits, long enough for macOS to give a closed app's pid to another one.
        let launchDate: Date?
    }
    private struct State: Sendable {
        var prepared: Set<pid_t> = []
        var changed: [pid_t: ModeChange] = [:]
        var warmupDeadlines: [pid_t: TimeInterval] = [:]
    }
    // Prepare and restore in submission order so finish-then-prepare capture transitions remain serialized.
    // Independent overlapping sessions do not share attribute ownership and cannot guarantee mode lifecycle across arbitrary interleaving.
    // Call synchronous preparation only from background queries; finishing a session only enqueues restoration without waiting on this queue.
    private static let operations = DispatchQueue(label: "Seven.FrozenSmartAccessibility", qos: .userInitiated)
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let cleanup = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    private var isFinished: Bool { cleanup.withLock { $0 != nil } }
    private let attributes: any FrozenSmartAccessibilityAttributes
    private let restorations: FrozenSmartAccessibilityRestorations
    init(attributes: any FrozenSmartAccessibilityAttributes = SystemFrozenSmartAccessibilityAttributes(),
         restorations: FrozenSmartAccessibilityRestorations = .shared) {
        self.attributes = attributes
        self.restorations = restorations
    }
    /// Background thread only: blocks synchronously on the serial queue and cross-process AX; production callers enter via Task.detached.
    /// Returns true if this call actually enabled the mode, indicating the first query should wait for the target process to publish its internal tree.
    @discardableResult
    func prepare(_ pid: pid_t) -> Bool {
        Self.operations.sync { state.withLock { state in
            guard !isFinished, !restorations.isTerminating, state.prepared.insert(pid).inserted else { return false }
            for attribute in FrozenSmartAccessibilityAttribute.allCases {
                guard let previous = attributes.read(attribute, in: pid) else { continue }
                if previous || isFinished || restorations.isTerminating { return false }
                // Read before writing, so a pid reused in between can only skip the restore.
                let launchDate = attributes.launchDate(of: pid)
                attributes.set(true, for: attribute, in: pid)
                if attributes.read(attribute, in: pid) == true {
                    state.changed[pid] = ModeChange(attribute: attribute, restoreWhilePending: false, launchDate: launchDate)
                    state.warmupDeadlines[pid] = ProcessInfo.processInfo.systemUptime + Self.treePublishTimeout
                    return true
                }
            }
            return false
        } }
    }

    /// Whether this session turned the mode on so recently that the app may not have published its tree yet.
    func isWarmingUp(_ pid: pid_t) -> Bool {
        state.withLock { $0.warmupDeadlines[pid].map { ProcessInfo.processInfo.systemUptime < $0 } ?? false }
    }

    /// Keeps enabled modes for the next capture, which checks each app again in case it was relaunched or another tool turned the mode off.
    /// Never waits for the queue, so closing the overlay is not held up by an unresponsive app.
    func endCapture() {
        Self.operations.async { state.withLock { $0.prepared.removeAll() } }
    }

    /// Returns true only when this call issued an enable request, signaling the caller to wait for Electron to publish focus asynchronously.
    func requestManualAccessibility(_ pid: pid_t, report: (@Sendable (String) -> Void)? = nil) -> Bool {
        Self.operations.sync { state.withLock { state in
            guard !isFinished, !restorations.isTerminating, state.prepared.insert(pid).inserted else { return false }
            let previous = attributes.read(.manual, in: pid)
            report?("manual.before.\(Self.modeDescription(previous))")
            guard previous == false, !isFinished, !restorations.isTerminating else {
                return false
            }
            let launchDate = attributes.launchDate(of: pid)
            let status = attributes.set(true, for: .manual, in: pid)
            state.changed[pid] = ModeChange(attribute: .manual, restoreWhilePending: true, launchDate: launchDate)
            report?("manual.enable.\(status.rawValue)")
            return true
        } }
    }

    #if DEBUG || SEVEN_DEVELOPMENT
    func manualAccessibilityState(_ pid: pid_t) -> String {
        Self.operations.sync {
            guard !isFinished, !restorations.isTerminating else { return "ended" }
            return Self.modeDescription(attributes.read(.manual, in: pid))
        }
    }
    #endif

    private static func modeDescription(_ state: Bool?) -> String {
        guard let state else { return "unavailable" }
        return state ? "on" : "off"
    }

    @discardableResult
    func finish() -> Task<Void, Never> {
        cleanup.withLock { task in
            if let task { return task }
            let (completion, signal) = AsyncStream<Void>.makeStream()
            // Enqueue restoration immediately to preserve cross-session ordering without waiting for external IPC or an in-flight preparation.
            Self.operations.async {
                state.withLock { state in
                    for (pid, change) in state.changed where attributes.launchDate(of: pid) == change.launchDate {
                        if change.restoreWhilePending || attributes.read(change.attribute, in: pid) == true {
                            attributes.set(false, for: change.attribute, in: pid)
                        }
                    }
                    state.changed.removeAll(); state.prepared.removeAll(); state.warmupDeadlines.removeAll()
                }
                signal.finish()
            }
            // Exposes only an awaitable completion signal; cancelling the waiter does not cancel restoration.
            let restoration = Task.detached(priority: .utility) { for await _ in completion {} }
            restorations.track(restoration)
            task = restoration
            return restoration
        }
    }
}
