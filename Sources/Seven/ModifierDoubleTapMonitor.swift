import AppKit
import Carbon
import CoreGraphics
import Foundation
import IOKit.hidsystem

/// Modifier keys that can act as double-tap global shortcuts regardless of left or right side.
enum DoubleTapModifier: CaseIterable, Equatable, Hashable, Sendable {
    case command
    case option
    case control
    case shift

    /// Canonical virtual key code used when persisting a double-tap shortcut.
    var canonicalKeyCode: UInt32 {
        switch self {
        case .command: return UInt32(kVK_Command)
        case .option: return UInt32(kVK_Option)
        case .control: return UInt32(kVK_Control)
        case .shift: return UInt32(kVK_Shift)
        }
    }

    var symbol: String {
        switch self {
        case .command: return "⌘"
        case .option: return "⌥"
        case .control: return "⌃"
        case .shift: return "⇧"
        }
    }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .command: return .command
        case .option: return .option
        case .control: return .control
        case .shift: return .shift
        }
    }

    var leftKeyCode: UInt16 {
        switch self {
        case .command: return UInt16(kVK_Command)
        case .option: return UInt16(kVK_Option)
        case .control: return UInt16(kVK_Control)
        case .shift: return UInt16(kVK_Shift)
        }
    }

    var rightKeyCode: UInt16 {
        switch self {
        case .command: return UInt16(kVK_RightCommand)
        case .option: return UInt16(kVK_RightOption)
        case .control: return UInt16(kVK_RightControl)
        case .shift: return UInt16(kVK_RightShift)
        }
    }

    /// Hardware side masks in `NSEvent.ModifierFlags.rawValue` used to detect overlapping left+right holds.
    var deviceSideMasks: (left: UInt, right: UInt) {
        switch self {
        case .command: return (UInt(NX_DEVICELCMDKEYMASK), UInt(NX_DEVICERCMDKEYMASK))
        case .option: return (UInt(NX_DEVICELALTKEYMASK), UInt(NX_DEVICERALTKEYMASK))
        case .control: return (UInt(NX_DEVICELCTLKEYMASK), UInt(NX_DEVICERCTLKEYMASK))
        case .shift: return (UInt(NX_DEVICELSHIFTKEYMASK), UInt(NX_DEVICERSHIFTKEYMASK))
        }
    }

    init?(canonicalKeyCode: UInt32) {
        switch canonicalKeyCode {
        case UInt32(kVK_Command): self = .command
        case UInt32(kVK_Option): self = .option
        case UInt32(kVK_Control): self = .control
        case UInt32(kVK_Shift): self = .shift
        default: return nil
        }
    }

    init?(physicalKeyCode: UInt16) {
        switch Int(physicalKeyCode) {
        case kVK_Command, kVK_RightCommand: self = .command
        case kVK_Option, kVK_RightOption: self = .option
        case kVK_Control, kVK_RightControl: self = .control
        case kVK_Shift, kVK_RightShift: self = .shift
        default: return nil
        }
    }

    func hasBothSidesPressed(rawFlags: UInt) -> Bool {
        let masks = deviceSideMasks
        return (rawFlags & masks.left) != 0 && (rawFlags & masks.right) != 0
    }
}

/// Pure state machine shared by runtime global detection and the shortcut recorder popover.
/// Fires on the second release so brief press-then-shortcut combos (such as tapping ⌘ then pressing ⌘C) do not misfire.
struct ModifierDoubleTapStateMachine: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case none
        case awaitingSecond(DoubleTapModifier)
        case secondPressed(DoubleTapModifier)
        case triggered(DoubleTapModifier)
    }

    private enum State: Equatable, Sendable {
        case idle
        case firstPressed(modifier: DoubleTapModifier, physicalKeyCode: UInt16, pressedAt: TimeInterval, keyDownCounter: UInt32)
        case awaitingSecond(modifier: DoubleTapModifier, releasedAt: TimeInterval, keyDownCounter: UInt32)
        case secondPressed(modifier: DoubleTapModifier, physicalKeyCode: UInt16, pressedAt: TimeInterval, keyDownCounter: UInt32)
    }

    static let defaultMaxHoldInterval: TimeInterval = 0.25
    static let defaultMaxGapInterval: TimeInterval = 0.30

    let maxHoldInterval: TimeInterval
    let maxGapInterval: TimeInterval
    private var state: State = .idle

    init(
        maxHoldInterval: TimeInterval = ModifierDoubleTapStateMachine.defaultMaxHoldInterval,
        maxGapInterval: TimeInterval = ModifierDoubleTapStateMachine.defaultMaxGapInterval
    ) {
        self.maxHoldInterval = maxHoldInterval
        self.maxGapInterval = maxGapInterval
    }

    /// Modifier currently awaiting its second tap, used by the recorder UI to keep the first keycap visible.
    var pendingModifier: DoubleTapModifier? {
        switch state {
        case .awaitingSecond(let modifier, _, _), .secondPressed(let modifier, _, _, _):
            return modifier
        case .idle, .firstPressed:
            return nil
        }
    }

    mutating func reset() {
        state = .idle
    }

    /// Cancels any in-progress tap sequence when another key, mouse button, non-momentum scroll, or system media key intervenes.
    mutating func interrupt() {
        state = .idle
    }

    mutating func handleFlagsChanged(
        keyCode: UInt16,
        rawFlags: UInt,
        modifierFlags: NSEvent.ModifierFlags,
        timestamp: TimeInterval,
        keyDownCounter: UInt32,
        mouseButtonsDown: Bool,
        isSecureInput: Bool
    ) -> Outcome {
        guard !isSecureInput else {
            reset()
            return .none
        }

        // Explicitly ignore Caps Lock and numeric pad flags so double-tap works while Caps Lock is active.
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]
        let active = modifierFlags.intersection(relevant)

        if active.contains(.function) {
            reset()
            return .none
        }

        if let physicalModifier = DoubleTapModifier(physicalKeyCode: keyCode),
           physicalModifier.hasBothSidesPressed(rawFlags: rawFlags) {
            reset()
            return .none
        }

        switch state {
        case .idle:
            guard !mouseButtonsDown,
                  let modifier = DoubleTapModifier(physicalKeyCode: keyCode),
                  active == modifier.modifierFlag else {
                return .none
            }
            state = .firstPressed(
                modifier: modifier,
                physicalKeyCode: keyCode,
                pressedAt: timestamp,
                keyDownCounter: keyDownCounter
            )
            return .none

        case .firstPressed(let modifier, let pressedKeyCode, let pressedAt, let counter):
            guard active.isEmpty, keyCode == pressedKeyCode else {
                reset()
                return .none
            }
            let holdInterval = timestamp - pressedAt
            guard holdInterval >= 0, holdInterval <= maxHoldInterval, keyDownCounter == counter else {
                reset()
                return .none
            }
            state = .awaitingSecond(modifier: modifier, releasedAt: timestamp, keyDownCounter: counter)
            return .awaitingSecond(modifier)

        case .awaitingSecond(let modifier, let releasedAt, let counter):
            guard !mouseButtonsDown,
                  let pressedModifier = DoubleTapModifier(physicalKeyCode: keyCode),
                  active == pressedModifier.modifierFlag else {
                reset()
                return .none
            }
            let gapInterval = timestamp - releasedAt
            if pressedModifier == modifier,
               gapInterval >= 0,
               gapInterval <= maxGapInterval,
               keyDownCounter == counter {
                state = .secondPressed(
                    modifier: modifier,
                    physicalKeyCode: keyCode,
                    pressedAt: timestamp,
                    keyDownCounter: counter
                )
                return .secondPressed(modifier)
            } else {
                // Expired gap, different modifier, or an intervening swallowed key starts a fresh first tap.
                state = .firstPressed(
                    modifier: pressedModifier,
                    physicalKeyCode: keyCode,
                    pressedAt: timestamp,
                    keyDownCounter: keyDownCounter
                )
                return .none
            }

        case .secondPressed(let modifier, let pressedKeyCode, let pressedAt, let counter):
            guard active.isEmpty, keyCode == pressedKeyCode else {
                reset()
                return .none
            }
            let holdInterval = timestamp - pressedAt
            reset()
            guard holdInterval >= 0, holdInterval <= maxHoldInterval, keyDownCounter == counter else {
                return .none
            }
            return .triggered(modifier)
        }
    }
}

/// Shared passive NSEvent global + local monitor driving all double-tap modifier shortcuts.
/// Installed only while at least one double-tap shortcut is actively subscribed and Accessibility permission is granted.
@MainActor
final class ModifierDoubleTapMonitor {
    static let shared = ModifierDoubleTapMonitor()

    struct MonitorPair {
        let global: Any?
        let local: Any?
    }

    private struct Subscription {
        let modifier: DoubleTapModifier
        let handler: @MainActor () -> Void
    }

    private static let observedMask: NSEvent.EventTypeMask = [
        .flagsChanged,
        .keyDown,
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .scrollWheel,
        .systemDefined
    ]

    private var subscriptions: [UUID: Subscription] = [:]
    private var stateMachine = ModifierDoubleTapStateMachine()
    private var activeMonitors: MonitorPair?
    private var wakeObserver: NSObjectProtocol?

    private let isAccessibilityTrusted: () -> Bool
    private let keyDownCounterProvider: () -> UInt32
    private let mouseButtonsDownProvider: () -> Bool
    private let isSecureInputProvider: () -> Bool
    private let installMonitors: (@escaping @MainActor (NSEvent) -> Void) -> MonitorPair
    private let removeMonitors: (MonitorPair) -> Void

    init(
        isAccessibilityTrusted: @escaping () -> Bool = { SelectionReader.isAccessibilityTrusted },
        keyDownCounterProvider: @escaping () -> UInt32 = {
            CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
        },
        mouseButtonsDownProvider: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 },
        isSecureInputProvider: @escaping () -> Bool = { IsSecureEventInputEnabled() },
        installMonitors: ((@escaping @MainActor (NSEvent) -> Void) -> MonitorPair)? = nil,
        removeMonitors: ((MonitorPair) -> Void)? = nil
    ) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.keyDownCounterProvider = keyDownCounterProvider
        self.mouseButtonsDownProvider = mouseButtonsDownProvider
        self.isSecureInputProvider = isSecureInputProvider
        self.installMonitors = installMonitors ?? { handler in
            let global = NSEvent.addGlobalMonitorForEvents(matching: Self.observedMask) { event in
                MainActor.assumeIsolated { handler(event) }
            }
            let local = NSEvent.addLocalMonitorForEvents(matching: Self.observedMask) { event in
                MainActor.assumeIsolated { handler(event) }
                return event
            }
            return MonitorPair(global: global, local: local)
        }
        self.removeMonitors = removeMonitors ?? { pair in
            if let global = pair.global { NSEvent.removeMonitor(global) }
            if let local = pair.local { NSEvent.removeMonitor(local) }
        }
    }

    var isMonitoring: Bool { activeMonitors != nil }

    func register(_ modifier: DoubleTapModifier, handler: @escaping @MainActor () -> Void) -> UUID? {
        guard isAccessibilityTrusted() else { return nil }
        let token = UUID()
        subscriptions[token] = Subscription(modifier: modifier, handler: handler)
        ensureMonitorsInstalled()
        return token
    }

    func unregister(_ token: UUID) {
        subscriptions.removeValue(forKey: token)
        if subscriptions.isEmpty {
            tearDownMonitors()
        }
    }

    func resetState() {
        stateMachine.reset()
    }

    /// Reinstalls event monitors after Accessibility permission is newly granted so stale monitors are replaced cleanly.
    func reinstallIfNeeded() {
        stateMachine.reset()
        guard !subscriptions.isEmpty else {
            tearDownMonitors()
            return
        }
        guard isAccessibilityTrusted() else {
            tearDownMonitors()
            return
        }
        tearDownMonitors()
        ensureMonitorsInstalled()
    }

    func processEventForTesting(_ event: NSEvent) {
        handle(event)
    }

    private func ensureMonitorsInstalled() {
        guard activeMonitors == nil, !subscriptions.isEmpty, isAccessibilityTrusted() else { return }
        stateMachine.reset()
        activeMonitors = installMonitors { [weak self] event in
            self?.handle(event)
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.resetState() }
            }
        }
    }

    private func tearDownMonitors() {
        if let pair = activeMonitors {
            removeMonitors(pair)
            activeMonitors = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        stateMachine.reset()
    }

    private func handle(_ event: NSEvent) {
        guard !subscriptions.isEmpty else { return }
        if SelectionReader.isSynthetic(event) { return }

        switch event.type {
        case .flagsChanged:
            let outcome = stateMachine.handleFlagsChanged(
                keyCode: event.keyCode,
                rawFlags: event.modifierFlags.rawValue,
                modifierFlags: event.modifierFlags,
                timestamp: event.timestamp,
                keyDownCounter: keyDownCounterProvider(),
                mouseButtonsDown: mouseButtonsDownProvider(),
                isSecureInput: isSecureInputProvider()
            )
            if case .triggered(let modifier) = outcome {
                let handlers = subscriptions.values
                    .filter { $0.modifier == modifier }
                    .map(\.handler)
                handlers.forEach { $0() }
            }

        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .systemDefined:
            stateMachine.interrupt()

        case .scrollWheel:
            if event.momentumPhase.isEmpty {
                stateMachine.interrupt()
            }

        default:
            break
        }
    }
}
