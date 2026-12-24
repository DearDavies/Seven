import AppKit
import Carbon
import IOKit.hidsystem
import XCTest
@testable import Seven

final class ModifierDoubleTapAndFunctionKeyTests: XCTestCase {
    private func keyEvent(
        keyCode: Int,
        characters: String = "",
        flags: NSEvent.ModifierFlags = [],
        timestamp: TimeInterval = 0
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: timestamp,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: UInt16(keyCode)
        ))
    }

    private func flagsEvent(
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        timestamp: TimeInterval = 0
    ) throws -> NSEvent {
        let source = try XCTUnwrap(CGEventSource(stateID: .hidSystemState))
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: !flags.isEmpty))
        cgEvent.type = .flagsChanged
        var cgFlags: CGEventFlags = []
        if flags.contains(.command) { cgFlags.insert(.maskCommand) }
        if flags.contains(.option) { cgFlags.insert(.maskAlternate) }
        if flags.contains(.control) { cgFlags.insert(.maskControl) }
        if flags.contains(.shift) { cgFlags.insert(.maskShift) }
        if flags.contains(.capsLock) { cgFlags.insert(.maskAlphaShift) }
        if flags.contains(.function) { cgFlags.insert(.maskSecondaryFn) }
        cgEvent.flags = cgFlags
        cgEvent.timestamp = UInt64(timestamp * 1_000_000_000)
        return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
    }

    // MARK: - Bare and Shift-Modified F1-F12

    func testFunctionKeysF1ThroughF12AreRecordableWithOrWithoutModifiers() throws {
        let functionKeys: [(Int, String)] = [
            (kVK_F1, "F1"), (kVK_F2, "F2"), (kVK_F3, "F3"), (kVK_F4, "F4"),
            (kVK_F5, "F5"), (kVK_F6, "F6"), (kVK_F7, "F7"), (kVK_F8, "F8"),
            (kVK_F9, "F9"), (kVK_F10, "F10"), (kVK_F11, "F11"), (kVK_F12, "F12")
        ]
        for (code, expectedLabel) in functionKeys {
            let bare = try XCTUnwrap(KeyboardShortcut(event: try keyEvent(keyCode: code)))
            XCTAssertEqual(bare.displayName, expectedLabel)
            XCTAssertEqual(bare.keyLabels, [expectedLabel])
            XCTAssertTrue(bare.isFunctionKey)
            XCTAssertTrue(bare.isRecordable)
            XCTAssertFalse(bare.isDoubleTap)
            XCTAssertFalse(bare.conflictsWithSystemShortcut)

            let shifted = try XCTUnwrap(KeyboardShortcut(event: try keyEvent(keyCode: code, flags: .shift)))
            XCTAssertEqual(shifted.displayName, "⇧\(expectedLabel)")
            XCTAssertEqual(shifted.keyLabels, ["⇧", expectedLabel])
            XCTAssertTrue(shifted.isFunctionKey)
            XCTAssertTrue(shifted.isRecordable)
            XCTAssertFalse(shifted.isDoubleTap)
        }

        // Shift-only regular keys and bare F13+ remain rejected.
        XCTAssertNil(KeyboardShortcut(event: try keyEvent(keyCode: kVK_ANSI_A, characters: "a", flags: .shift)))
        XCTAssertNil(KeyboardShortcut(event: try keyEvent(keyCode: kVK_F13)))
        XCTAssertFalse(KeyboardShortcut(keyCode: UInt32(kVK_F13), carbonModifiers: 0, keyLabel: "F13").isRecordable)
    }

    @MainActor
    func testBareFunctionKeyPersistsAcrossRestartAndMatchesLocalShortcut() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let storageKey = "test.bareF5.v1"
        let manager = HotKeyManager(
            defaults: defaults,
            storageKey: storageKey,
            defaultShortcut: nil,
            identifierID: 501,
            allowsUnset: true,
            scope: .local
        )
        let f5 = try XCTUnwrap(KeyboardShortcut(event: try keyEvent(keyCode: kVK_F5)))
        XCTAssertTrue(manager.update(f5))

        let reloaded = HotKeyManager(
            defaults: defaults,
            storageKey: storageKey,
            defaultShortcut: nil,
            identifierID: 501,
            allowsUnset: true,
            scope: .local
        )
        XCTAssertTrue(reloaded.isEnabled)
        XCTAssertEqual(reloaded.shortcut, f5)
        XCTAssertTrue(reloaded.matches(try keyEvent(keyCode: kVK_F5)))
        XCTAssertFalse(reloaded.matches(try keyEvent(keyCode: kVK_F5, flags: .shift)))

        let menuItem = NSMenuItem(title: "Test", action: nil, keyEquivalent: "")
        StatusMenuShortcut.apply(f5, to: menuItem)
        XCTAssertEqual(menuItem.keyEquivalent, String(try XCTUnwrap(UnicodeScalar(NSF5FunctionKey))))
        XCTAssertEqual(menuItem.keyEquivalentModifierMask, [])
    }

    // MARK: - Double-Tap Encoding, Menu Fallback, and Conflict Detection

    @MainActor
    func testDoubleTapShortcutEncodingDisplayAndMenuBlanking() throws {
        let expected: [(DoubleTapModifier, String, [String])] = [
            (.command, "⌘⌘", ["⌘", "⌘"]),
            (.option, "⌥⌥", ["⌥", "⌥"]),
            (.control, "⌃⌃", ["⌃", "⌃"]),
            (.shift, "⇧⇧", ["⇧", "⇧"])
        ]
        for (modifier, display, labels) in expected {
            let shortcut = KeyboardShortcut.doubleTap(modifier)
            XCTAssertEqual(shortcut.carbonModifiers, 0)
            XCTAssertEqual(shortcut.doubleTapModifier, modifier)
            XCTAssertTrue(shortcut.isDoubleTap)
            XCTAssertTrue(shortcut.isRecordable)
            XCTAssertFalse(shortcut.hasPrimaryModifier)
            XCTAssertFalse(shortcut.conflictsWithSystemShortcut)
            XCTAssertEqual(shortcut.displayName, display)
            XCTAssertEqual(shortcut.keyLabels, labels)

            let encoded = try JSONEncoder().encode(shortcut)
            let decoded = try JSONDecoder().decode(KeyboardShortcut.self, from: encoded)
            XCTAssertEqual(decoded, shortcut)

            // Status menu native shortcut column cannot render double-tap modifiers and must stay blank.
            let menuItem = NSMenuItem(title: "Action", action: nil, keyEquivalent: "x")
            menuItem.keyEquivalentModifierMask = .command
            StatusMenuShortcut.apply(shortcut, to: menuItem)
            XCTAssertEqual(menuItem.keyEquivalent, "")
            XCTAssertEqual(menuItem.keyEquivalentModifierMask, [])
        }
    }

    // MARK: - Double-Tap State Machine

    func testStateMachineFiresOnSecondReleaseForAllFourModifiers() {
        for modifier in DoubleTapModifier.allCases {
            var machine = ModifierDoubleTapStateMachine(maxHoldInterval: 0.25, maxGapInterval: 0.30)
            let keyCode = modifier.leftKeyCode
            let flag = modifier.modifierFlag

            XCTAssertEqual(machine.handleFlagsChanged(
                keyCode: keyCode, rawFlags: flag.rawValue, modifierFlags: flag,
                timestamp: 1.00, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
            ), .none)
            XCTAssertEqual(machine.handleFlagsChanged(
                keyCode: keyCode, rawFlags: 0, modifierFlags: [],
                timestamp: 1.08, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
            ), .awaitingSecond(modifier))
            XCTAssertEqual(machine.pendingModifier, modifier)

            // Pressing the second tap signals secondPressed (cancelling any gap timeout) and must not trigger early.
            XCTAssertEqual(machine.handleFlagsChanged(
                keyCode: keyCode, rawFlags: flag.rawValue, modifierFlags: flag,
                timestamp: 1.28, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
            ), .secondPressed(modifier))
            // Releasing the second tap at 1.40 (gap 0.20s + hold 0.12s = 0.32s > 0.30s) still triggers cleanly.
            XCTAssertEqual(machine.handleFlagsChanged(
                keyCode: keyCode, rawFlags: 0, modifierFlags: [],
                timestamp: 1.40, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
            ), .triggered(modifier))
            XCTAssertNil(machine.pendingModifier)
        }
    }

    func testStateMachineAcceptsAlternatingSidesAndCapsLockButRejectsOverlappingSides() {
        var machine = ModifierDoubleTapStateMachine(maxHoldInterval: 0.25, maxGapInterval: 0.30)

        // Left Command tap followed by Right Command tap while Caps Lock is on.
        let cmdCaps: NSEvent.ModifierFlags = [.command, .capsLock]
        let capsOnly: NSEvent.ModifierFlags = [.capsLock]
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: cmdCaps.rawValue | UInt(NX_DEVICELCMDKEYMASK),
            modifierFlags: cmdCaps, timestamp: 2.00, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .none)
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: capsOnly.rawValue,
            modifierFlags: capsOnly, timestamp: 2.07, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .awaitingSecond(.command))
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_RightCommand), rawFlags: cmdCaps.rawValue | UInt(NX_DEVICERCMDKEYMASK),
            modifierFlags: cmdCaps, timestamp: 2.18, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .secondPressed(.command))
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_RightCommand), rawFlags: capsOnly.rawValue,
            modifierFlags: capsOnly, timestamp: 2.25, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .triggered(.command))

        // Overlapping Left + Right Command press cancels the sequence.
        let bothRaw = NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICELCMDKEYMASK) | UInt(NX_DEVICERCMDKEYMASK)
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICELCMDKEYMASK),
            modifierFlags: .command, timestamp: 3.00, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .none)
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_RightCommand), rawFlags: bothRaw,
            modifierFlags: .command, timestamp: 3.05, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .none)
        XCTAssertEqual(machine.handleFlagsChanged(
            keyCode: UInt16(kVK_RightCommand), rawFlags: 0,
            modifierFlags: [], timestamp: 3.10, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .none)
        XCTAssertNil(machine.pendingModifier)
    }

    func testStateMachineRejectsLongHoldExpiredGapSwallowedKeySecureInputAndInterruptions() {
        // 1. Swallowed hotkey increments keyDownCounter between press and release (e.g. rapid ⌥D twice).
        var swallowed = ModifierDoubleTapStateMachine()
        _ = swallowed.handleFlagsChanged(
            keyCode: UInt16(kVK_Option), rawFlags: NSEvent.ModifierFlags.option.rawValue,
            modifierFlags: .option, timestamp: 1.00, keyDownCounter: 5, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(swallowed.handleFlagsChanged(
            keyCode: UInt16(kVK_Option), rawFlags: 0,
            modifierFlags: [], timestamp: 1.08, keyDownCounter: 6, mouseButtonsDown: false, isSecureInput: false
        ), .none, "Swallowed keyDown during first tap must cancel sequence")

        // Swallowed key during second tap must also cancel.
        _ = swallowed.handleFlagsChanged(
            keyCode: UInt16(kVK_Option), rawFlags: NSEvent.ModifierFlags.option.rawValue,
            modifierFlags: .option, timestamp: 2.00, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(swallowed.handleFlagsChanged(
            keyCode: UInt16(kVK_Option), rawFlags: 0,
            modifierFlags: [], timestamp: 2.08, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
        ), .awaitingSecond(.option))
        _ = swallowed.handleFlagsChanged(
            keyCode: UInt16(kVK_Option), rawFlags: NSEvent.ModifierFlags.option.rawValue,
            modifierFlags: .option, timestamp: 2.18, keyDownCounter: 10, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(swallowed.handleFlagsChanged(
            keyCode: UInt16(kVK_Option), rawFlags: 0,
            modifierFlags: [], timestamp: 2.25, keyDownCounter: 11, mouseButtonsDown: false, isSecureInput: false
        ), .none, "Swallowed keyDown during second tap must not trigger")

        // 2. Secure input ignores flagsChanged even if system delivers them.
        var secure = ModifierDoubleTapStateMachine()
        _ = secure.handleFlagsChanged(
            keyCode: UInt16(kVK_Shift), rawFlags: NSEvent.ModifierFlags.shift.rawValue,
            modifierFlags: .shift, timestamp: 1.00, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: true
        )
        XCTAssertEqual(secure.handleFlagsChanged(
            keyCode: UInt16(kVK_Shift), rawFlags: 0,
            modifierFlags: [], timestamp: 1.06, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: true
        ), .none)

        // 3. Long hold (> 0.25s) does not trigger.
        var longHold = ModifierDoubleTapStateMachine(maxHoldInterval: 0.25, maxGapInterval: 0.30)
        _ = longHold.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue,
            modifierFlags: .command, timestamp: 1.00, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(longHold.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: 0,
            modifierFlags: [], timestamp: 1.35, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .none)

        // 4. Expired gap starts a fresh first tap so a third quick tap succeeds.
        var expired = ModifierDoubleTapStateMachine(maxHoldInterval: 0.25, maxGapInterval: 0.30)
        _ = expired.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue,
            modifierFlags: .command, timestamp: 1.00, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(expired.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: 0,
            modifierFlags: [], timestamp: 1.05, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .awaitingSecond(.command))
        // Second tap arrives after 0.50s gap -> starts fresh first tap instead of triggering.
        _ = expired.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue,
            modifierFlags: .command, timestamp: 1.55, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(expired.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: 0,
            modifierFlags: [], timestamp: 1.62, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .awaitingSecond(.command))
        _ = expired.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue,
            modifierFlags: .command, timestamp: 1.72, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(expired.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: 0,
            modifierFlags: [], timestamp: 1.78, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .triggered(.command))

        // 5. Explicit interruption (e.g. keyDown or mouse click) and dragging (mouseButtonsDown) cancel.
        var interrupted = ModifierDoubleTapStateMachine()
        _ = interrupted.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue,
            modifierFlags: .command, timestamp: 1.00, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        )
        XCTAssertEqual(interrupted.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: 0,
            modifierFlags: [], timestamp: 1.06, keyDownCounter: 1, mouseButtonsDown: false, isSecureInput: false
        ), .awaitingSecond(.command))
        interrupted.interrupt()
        XCTAssertNil(interrupted.pendingModifier)

        // Mouse button already held prevents starting a sequence.
        _ = interrupted.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: NSEvent.ModifierFlags.command.rawValue,
            modifierFlags: .command, timestamp: 2.00, keyDownCounter: 1, mouseButtonsDown: true, isSecureInput: false
        )
        XCTAssertEqual(interrupted.handleFlagsChanged(
            keyCode: UInt16(kVK_Command), rawFlags: 0,
            modifierFlags: [], timestamp: 2.05, keyDownCounter: 1, mouseButtonsDown: true, isSecureInput: false
        ), .none)
    }

    // MARK: - Monitor Lifecycle, Permissions, and HotKeyManager Integration

    @MainActor
    func testDoubleTapAccessibilityGatingRevocationRecoveryAndLocalRejection() throws {
        var trusted = false
        var installedCount = 0
        var removedCount = 0
        let monitor = ModifierDoubleTapMonitor(
            isAccessibilityTrusted: { trusted },
            keyDownCounterProvider: { 1 },
            mouseButtonsDownProvider: { false },
            isSecureInputProvider: { false },
            installMonitors: { _ in
                installedCount += 1
                return .init(global: NSObject(), local: NSObject())
            },
            removeMonitors: { _ in
                removedCount += 1
            }
        )

        let defaults = try XCTUnwrap(isolatedDefaults())
        let storageKey = "test.doubleTap.v1"
        let manager = HotKeyManager(
            defaults: defaults,
            storageKey: storageKey,
            defaultShortcut: .selectionDefault,
            identifierID: 502,
            allowsUnset: true,
            scope: .global,
            doubleTapMonitor: monitor,
            isAccessibilityTrusted: { trusted }
        )
        defer { manager.stop() }
        manager.start()
        var fired = 0
        manager.onHotKey = { fired += 1 }
        let target = ShortcutCaptureTarget.combination(manager)

        // Untrusted: recorder blocks and requests Accessibility permission; manager keeps previous shortcut.
        XCTAssertEqual(
            target.recordDoubleTap(.command),
            .needsAccessibility(L10n.text("shortcut.doubleTapAccessibilityRequired"))
        )
        XCTAssertEqual(manager.shortcut, .selectionDefault)
        XCTAssertNil(manager.problem)
        XCTAssertEqual(installedCount, 0)

        // Local scope rejects double-tap even if Accessibility is trusted.
        trusted = true
        let localManager = HotKeyManager(
            defaults: defaults,
            storageKey: "test.localDoubleTap.v1",
            defaultShortcut: nil,
            identifierID: 503,
            allowsUnset: true,
            scope: .local,
            doubleTapMonitor: monitor,
            isAccessibilityTrusted: { trusted }
        )
        XCTAssertFalse(localManager.allowsDoubleTap)
        XCTAssertFalse(localManager.update(.doubleTap(.command)))
        XCTAssertEqual(
            ShortcutCaptureTarget.combination(localManager).recordDoubleTap(.command),
            .failed(L10n.text("includeOrAndTryADifferentShortcut"))
        )

        // Trusted: global manager saves, registers, and triggers on second release.
        XCTAssertEqual(target.recordDoubleTap(.command), .saved(["⌘", "⌘"]))
        XCTAssertTrue(manager.isRegistered)
        XCTAssertEqual(manager.shortcut, .doubleTap(.command))
        XCTAssertEqual(installedCount, 1)

        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: .command, timestamp: 1.00))
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: [], timestamp: 1.06))
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: .command, timestamp: 1.15))
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: [], timestamp: 1.22))
        XCTAssertEqual(fired, 1)

        // Revoking Accessibility keeps the saved binding enabled, marks problem, and tears down monitor.
        trusted = false
        manager.refreshAccessibilityRegistration()
        XCTAssertTrue(manager.isEnabled)
        XCTAssertFalse(manager.isRegistered)
        XCTAssertEqual(manager.shortcut, .doubleTap(.command))
        XCTAssertEqual(manager.problem, L10n.text("shortcut.doubleTapAccessibilityRequired"))
        XCTAssertEqual(removedCount, 1)
        XCTAssertFalse(monitor.isMonitoring)

        // Re-granting Accessibility automatically restores registration and clears the error.
        trusted = true
        monitor.reinstallIfNeeded()
        manager.refreshAccessibilityRegistration()
        XCTAssertTrue(manager.isRegistered)
        XCTAssertNil(manager.problem)
        XCTAssertTrue(monitor.isMonitoring)

        // Stopped manager (e.g. disabled shelf) must stay unsubscribed across suspend/resume and permission refresh,
        // and starting again must register only once so a double-tap fires once.
        manager.stop()
        XCTAssertFalse(manager.isRegistered)
        XCTAssertFalse(monitor.isMonitoring)

        manager.suspend()
        manager.resume()
        manager.refreshAccessibilityRegistration()
        XCTAssertFalse(manager.isRegistered)
        XCTAssertFalse(monitor.isMonitoring)

        manager.start()
        XCTAssertTrue(manager.isRegistered)
        XCTAssertTrue(monitor.isMonitoring)
        fired = 0
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: .command, timestamp: 3.00))
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: [], timestamp: 3.06))
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: .command, timestamp: 3.26))
        monitor.processEventForTesting(try flagsEvent(keyCode: UInt16(kVK_Command), flags: [], timestamp: 3.38))
        XCTAssertEqual(fired, 1, "Restarting a stopped double-tap manager must not leak duplicate subscriptions")
    }

    func testInterceptedKeyDetectorDoesNotOverwriteErrorWhileHeldKeyRemainsDown() {
        var detector = ShortcutCaptureView.InterceptedKeyDetector(initialKeyDownSequence: 0)
        let start = ContinuousClock.now
        let grace: Duration = .milliseconds(200)

        // Key is pressed and delivered (keyDownSequence increments to 1), then held for 400ms.
        XCTAssertFalse(detector.poll(now: start, isKeyDown: true, keyDownSequence: 1, grace: grace))
        XCTAssertFalse(detector.poll(now: start.advanced(by: .milliseconds(100)), isKeyDown: true, keyDownSequence: 1, grace: grace))
        XCTAssertFalse(detector.poll(now: start.advanced(by: .milliseconds(250)), isKeyDown: true, keyDownSequence: 1, grace: grace))
        XCTAssertFalse(detector.poll(now: start.advanced(by: .milliseconds(400)), isKeyDown: true, keyDownSequence: 1, grace: grace))

        // Key is released, then a brand-new key is pressed whose keyDown never arrives.
        XCTAssertFalse(detector.poll(now: start.advanced(by: .milliseconds(450)), isKeyDown: false, keyDownSequence: 1, grace: grace))
        XCTAssertFalse(detector.poll(now: start.advanced(by: .milliseconds(500)), isKeyDown: true, keyDownSequence: 1, grace: grace))
        XCTAssertFalse(detector.poll(now: start.advanced(by: .milliseconds(600)), isKeyDown: false, keyDownSequence: 1, grace: grace))
        XCTAssertTrue(detector.poll(now: start.advanced(by: .milliseconds(720)), isKeyDown: false, keyDownSequence: 1, grace: grace))
    }

    func testAllRecorderExamplesAreValidAndNonConflictingShortcuts() {
        let localExamples = ShortcutCaptureView.examples(isCombination: true, allowsDoubleTap: false)
        XCTAssertEqual(localExamples.map(\.keys), [["⌥", "W"], ["F5"]])

        let globalExamples = ShortcutCaptureView.examples(isCombination: true, allowsDoubleTap: true)
        XCTAssertEqual(globalExamples.map(\.keys), [["⌃", "⌥", "S"], ["F5"], ["⌘", "⌘"]])

        let samples: [(KeyboardShortcut, Bool)] = [
            (KeyboardShortcut(keyCode: UInt32(kVK_ANSI_W), carbonModifiers: UInt32(optionKey), keyLabel: "W"), false),
            (KeyboardShortcut(keyCode: UInt32(kVK_ANSI_S), carbonModifiers: UInt32(controlKey | optionKey), keyLabel: "S"), true),
            (KeyboardShortcut(keyCode: UInt32(kVK_F5), carbonModifiers: 0, keyLabel: "F5"), false),
            (.doubleTap(.command), true)
        ]
        for (shortcut, globalOnly) in samples {
            XCTAssertTrue(shortcut.isRecordable, "\(shortcut.displayName) should be recordable")
            XCTAssertFalse(shortcut.conflictsWithSystemShortcut, "\(shortcut.displayName) must not conflict with reserved shortcuts")
            if !globalOnly {
                XCTAssertFalse(shortcut.isDoubleTap)
            }
        }
    }

    // MARK: - Diagnostic Log Sanitizer

    func testDiagnosticLogWhitelistPreservesBareFunctionKeysAndDoubleTapModifiers() {
        let raw = """
        2026-12-24T08:00:00Z [INFO] screenshot_requested shortcut=F5
        2026-12-24T08:00:01Z [INFO] screenshot_requested shortcut=⇧F12
        2026-12-24T08:00:02Z [INFO] screenshot_requested shortcut=⌘⌘
        2026-12-24T08:00:03Z [INFO] screenshot_requested shortcut=A
        2026-12-24T08:00:04Z [INFO] screenshot_requested shortcut=F13
        """
        XCTAssertEqual(DiagnosticLogExport.sanitize(raw).map(\.text), [
            "2026-12-24T08:00:00Z [INFO] screenshot_requested shortcut=F5",
            "2026-12-24T08:00:01Z [INFO] screenshot_requested shortcut=⇧F12",
            "2026-12-24T08:00:02Z [INFO] screenshot_requested shortcut=⌘⌘",
            "2026-12-24T08:00:03Z [INFO] screenshot_requested",
            "2026-12-24T08:00:04Z [INFO] screenshot_requested"
        ])
    }
}
