import AppKit
import ApplicationServices
import SwiftUI
import XCTest
@testable import Seven

@MainActor final class ScreenshotDeliveryTests: XCTestCase {
    func testRecentAppsDeduplicateAndPurgeExitedInstances() {
        var isRunning = true
        var entries: [ScreenshotDeliveryTarget] = []
        let first = target(10, bundle: "com.example.editor", running: { isRunning })
        let other = target(11, bundle: "com.example.other")
        ScreenshotRecentApplications.record(first, in: &entries)
        ScreenshotRecentApplications.record(other, in: &entries)
        XCTAssertEqual(entries.map(\.identity.pid), [11, 10])
        let relaunched = target(12, bundle: "com.example.editor")
        ScreenshotRecentApplications.record(relaunched, in: &entries)
        XCTAssertEqual(entries.map(\.identity.pid), [12, 11])
        ScreenshotRecentApplications.record(first, in: &entries)
        isRunning = false
        ScreenshotRecentApplications.record(other, in: &entries)
        XCTAssertEqual(entries.map(\.identity.pid), [11])
        XCTAssertNil(ScreenshotDeliveryTarget(application: .current, ownPID: NSRunningApplication.current.processIdentifier,
                                              ownBundleID: nil))
    }

    func testRemovingDestinationMakesRunningAppEligibleAgainWithoutReaddingIt() throws {
        let suite = "QuickPasteList.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ScreenshotDeliveryPreferences(defaults: defaults)
        let chat = "com.example.chat", utility = "com.apple.Preview"
        preferences.isEnabled = true
        preferences.allow([chat, utility, chat])
        XCTAssertFalse(ScreenshotDeliverySuggestions.includes(chat, allowed: preferences.allowedBundleIDs))
        preferences.setAllowed(false, bundleID: chat)
        let restored = ScreenshotDeliveryPreferences(defaults: defaults)
        XCTAssertEqual(restored.allowedBundleIDs, [utility])
        XCTAssertTrue(ScreenshotDeliverySuggestions.includes(chat, allowed: restored.allowedBundleIDs))
        XCTAssertFalse(restored.allowsDelivery(to: chat))
        XCTAssertTrue(restored.allowsDelivery(to: utility))
    }

    func testAllowListRequiresExplicitSelectionAndPersistsChanges() throws {
        let suite = "ScreenshotDeliveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ScreenshotDeliveryPreferences(defaults: defaults)
        XCTAssertTrue(preferences.allowedBundleIDs.isEmpty)

        let apps = ["com.example.chat", "com.example.notes", "com.example.editor", "com.example.mail"]
        preferences.allow(apps + [apps[0]])
        preferences.setAllowed(false, bundleID: apps[1])
        let reloaded = ScreenshotDeliveryPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.allowedBundleIDs, Set([apps[0], apps[2], apps[3]]))
    }

    func testDestinationButtonHitAreaAndRemovalFollowSelection() throws {
        _ = NSApplication.shared
        let suite = "DestinationActions.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ScreenshotDeliveryPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.allow(["example.chat"])
        let host = NSHostingView(rootView: SettingsForm {
            SettingsGroup { ScreenshotDeliverySettingsRow(preferences: preferences) }
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func update() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        func button(_ key: String) throws -> NSButton {
            try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSButton }
                .first { $0.accessibilityLabel() == L10n.text(key) })
        }
        update()
        let add = try button("capture.deliver.addApps")
        let hitPoint = NSPoint(x: add.frame.midX + Design.Space.s, y: add.frame.midY)
        XCTAssertTrue(add.hitTest(hitPoint) === add, "The area beside the plus glyph should receive pointer events")
        let remove = try button("capture.deliver.remove")
        XCTAssertFalse(remove.isEnabled)
        let table = try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSTableView }.first)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        update()
        XCTAssertTrue(remove.isEnabled)
        table.deselectAll(nil)
        update()
        XCTAssertFalse(remove.isEnabled)
        remove.performClick(nil)
        XCTAssertEqual(preferences.allowedBundleIDs, ["example.chat"])
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        update()
        remove.performClick(nil)
        update()
        XCTAssertTrue(preferences.allowedBundleIDs.isEmpty)
        XCTAssertFalse(try button("capture.deliver.remove").isEnabled)
        preferences.allow(["example.chat"])
        update()
        preferences.isEnabled = false
        update()
        XCTAssertFalse(try button("capture.deliver.addApps").isEnabled)
        let disabledTable = try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSTableView }.first)
        XCTAssertFalse(disabledTable.isEnabled, "A disabled list must not take keyboard selection either")
    }

    func testDestinationListOnlyScrollsWhenApplicationsOverflow() throws {
        _ = NSApplication.shared
        let suite = "QuickPasteScroll.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ScreenshotDeliveryPreferences(defaults: defaults)
        preferences.isEnabled = true
        let host = NSHostingView(rootView: SettingsForm {
            SettingsGroup {
                ScreenshotDeliverySettingsRow(preferences: preferences)
            }
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let limit = SettingsApplicationList.maximumVisibleRows
        let ids = (0...limit).map { "example.destination.\($0)" }
        for count in [1, 2, 5, limit, limit + 1, limit, 3] {
            for (index, id) in ids.enumerated() { preferences.setAllowed(index < count, bundleID: id) }
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
            let table = try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSTableView }.first)
            let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
            XCTAssertEqual(table.numberOfRows, count)
            let top = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -1000))
            let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: 1000))
            let travel = bottom.minY - top.minY
            if count <= limit {
                XCTAssertEqual(travel, 0, accuracy: 0.5, "Unexpected scroll range for \(count) destinations")
            } else {
                XCTAssertGreaterThan(travel, 0)
                clip.scroll(to: bottom.origin)
            }
        }
    }

    func testAddMenuExcludesSystemUtilitiesAndAlreadyAddedDestinations() {
        let hidden = ["com.apple.ActivityMonitor", "com.apple.iCal", "com.apple.finder",
                      "com.apple.systempreferences", "com.apple.Preview"]
        for bundleID in hidden {
            XCTAssertFalse(ScreenshotDeliverySuggestions.includes(bundleID, allowed: []), bundleID)
            XCTAssertFalse(ScreenshotDeliverySuggestions.includes(bundleID, allowed: [bundleID]), bundleID)
        }

        for bundleID in ["com.apple.Notes", "com.apple.Safari", "com.apple.MobileSMS", "com.example.editor"] {
            XCTAssertTrue(ScreenshotDeliverySuggestions.includes(bundleID, allowed: []), bundleID)
            XCTAssertFalse(ScreenshotDeliverySuggestions.includes(bundleID, allowed: [bundleID]), bundleID)
        }
    }

    func testQuickPasteIsOffForNewInstallAndKeepsSelectionsWhenDisabled() throws {
        let suite = "ScreenshotDeliveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bundleID = "com.example.chat"
        let preferences = ScreenshotDeliveryPreferences(defaults: defaults)
        XCTAssertFalse(preferences.isEnabled)
        XCTAssertFalse(preferences.tracksApplications)

        preferences.allow([bundleID])
        XCTAssertFalse(preferences.allowsDelivery(to: bundleID))
        XCTAssertFalse(ScreenshotDeliveryPreferences(defaults: defaults).isEnabled)

        preferences.isEnabled = true
        XCTAssertTrue(preferences.tracksApplications)
        XCTAssertTrue(preferences.allowsDelivery(to: bundleID))
        XCTAssertFalse(preferences.allowsDelivery(to: "com.example.other"))
        preferences.isEnabled = false

        let reloaded = ScreenshotDeliveryPreferences(defaults: defaults)
        XCTAssertFalse(reloaded.isEnabled)
        XCTAssertEqual(reloaded.allowedBundleIDs, [bundleID])
        XCTAssertFalse(reloaded.allowsDelivery(to: bundleID))
        reloaded.isEnabled = true
        XCTAssertTrue(reloaded.allowsDelivery(to: bundleID))
    }

    func testRecentCandidatesFilterBeforeTakingTheThreeNewest() {
        let allowed: Set<String> = ["com.example.chat", "com.example.notes", "com.example.editor", "com.example.mail"]
        let entries = [
            target(10, bundle: "com.apple.finder"),
            target(11, bundle: "com.example.chat"),
            target(12, bundle: "com.example.browser"),
            target(13, bundle: "com.example.notes", running: { false }),
            target(14, bundle: "com.example.editor"),
            target(15, bundle: "com.example.mail"),
            target(16, bundle: "com.example.notes")
        ]
        XCTAssertEqual(ScreenshotRecentApplications.candidates(from: entries, allowed: allowed).map(\.identity.pid),
                       [11, 14, 15])
        XCTAssertEqual(ScreenshotRecentApplications.candidates(from: entries, allowed: ["com.example.notes"])
            .map(\.identity.pid), [16])
        XCTAssertTrue(ScreenshotRecentApplications.candidates(from: entries, allowed: []).isEmpty)
    }

    func testRevokingTheSelectedAppDuringFocusCheckPreventsPasting() async {
        let state = State()
        state.frontmost = 10
        var allowed = true
        let target = ScreenshotDeliveryTarget(
            identity: .init(bundleID: "com.example.chat", pid: 10, launched: nil),
            name: "Example", icon: NSImage(), isRunning: { true }, activate: {}, isAllowed: { allowed }
        )
        var attempt = state.attempt
        attempt.focusReady = { _ in allowed = false; return true }
        let outcome = await attempt.run(target: target, clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .unavailable)
        XCTAssertTrue(state.posts.isEmpty)
    }

    func testInactiveSourceRequestsDirectActivation() {
        var requests: [String] = []
        let requested = ScreenshotDeliveryTarget.requestActivation(sourceIsActive: false, cooperative: {
            requests.append("cooperative")
            return false
        }, direct: {
            requests.append("direct")
            return true
        })
        XCTAssertTrue(requested)
        XCTAssertEqual(requests, ["direct"])
    }

    func testDeniedCooperativeActivationFallsBackToDirectRequest() {
        var requests: [String] = []
        let requested = ScreenshotDeliveryTarget.requestActivation(sourceIsActive: true, cooperative: {
            requests.append("cooperative")
            return false
        }, direct: {
            requests.append("direct")
            return true
        })
        XCTAssertTrue(requested)
        XCTAssertEqual(requests, ["cooperative", "direct"])
    }

    func testAcceptedCooperativeActivationDoesNotRequestAgain() {
        var usedDirect = false
        let requested = ScreenshotDeliveryTarget.requestActivation(sourceIsActive: true, cooperative: { true }, direct: {
            usedDirect = true
            return false
        })
        XCTAssertTrue(requested)
        XCTAssertFalse(usedDirect)
    }

    func testWaitsForWindowTeardownAndOnlyPostsOnceToTargetPID() async {
        let result = State()
        result.closed = false
        let target = target(10, activate: {
            XCTAssertTrue(result.closed)
            result.activations += 1
            result.frontmost = 10
        })
        var attempt = result.attempt
        attempt.wait = { result.closed = true }
        let outcome = await attempt.run(target: target, clipboardLease: 4,
                                        windowsClosed: { result.closed }, interrupted: { false })
        XCTAssertEqual(outcome, .pastePosted)
        XCTAssertEqual(result.activations, 1)
        XCTAssertEqual(result.posts, [10])
    }

    func testFocusedMinimizedWindowIsIneligibleForAutomaticPaste() {
        let window = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        XCTAssertFalse(ScreenshotPasteAttempt.isUsableFocusedWindow(window) { _ in (.success, true) })
        XCTAssertTrue(ScreenshotPasteAttempt.isUsableFocusedWindow(window) { _ in (.success, false) })
        XCTAssertTrue(ScreenshotPasteAttempt.isUsableFocusedWindow(window) { _ in (.attributeUnsupported, nil) })
        XCTAssertFalse(ScreenshotPasteAttempt.isUsableFocusedWindow(window) { _ in (.cannotComplete, nil) })
        XCTAssertFalse(ScreenshotPasteAttempt.isUsableFocusedWindow(nil) { _ in (.success, false) })
    }

    func testMinimizedTargetIsRestoredOnceBeforePasting() async {
        let state = State()
        let target = target(10, activate: { state.frontmost = 10 })
        var restored = false
        var searches: [pid_t] = []
        var attempt = state.attempt
        attempt.focusReady = { _ in restored }
        attempt.findMinimizedWindow = { pid, _ in searches.append(pid); return self.window }
        attempt.restoreWindow = { window in XCTAssertEqual(window, self.window); restored = true; return true }
        let outcome = await attempt.run(target: target, clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .pastePosted)
        XCTAssertEqual(searches, [10])
        XCTAssertEqual(state.posts, [10])
    }

    func testFailedRestoreFallsBackToManualPasteWithoutPosting() async {
        let state = State()
        state.frontmost = 10
        var restores = 0
        var attempt = state.attempt
        attempt.focusReady = { _ in restores > 0 }
        attempt.findMinimizedWindow = { _, _ in self.window }
        attempt.restoreWindow = { _ in restores += 1; return false }
        let outcome = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .manualPaste)
        XCTAssertEqual(restores, 1)
        XCTAssertTrue(state.posts.isEmpty)
    }

    func testClipboardChangeDuringFailedRestoreIsReportedAsClipboardChange() async {
        let state = State()
        state.frontmost = 10
        var attempt = state.attempt
        attempt.focusReady = { _ in false }
        attempt.findMinimizedWindow = { _, _ in self.window }
        attempt.restoreWindow = { _ in state.changeCount += 1; return false }
        let outcome = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .clipboardChanged)
        XCTAssertTrue(state.posts.isEmpty)
    }

    func testWindowSearchStartsOnlyForALiveRequestAndGetsTheRemainingBudget() async {
        let state = State()
        state.frontmost = 10
        var clock = ContinuousClock.now
        var budgets: [Duration] = []
        var attempt = state.attempt
        attempt.now = { clock }
        attempt.focusReady = { _ in clock += .milliseconds(500); return false }
        attempt.findMinimizedWindow = { _, budget in budgets.append(budget); return nil }
        attempt.wait = { clock += .seconds(2) }
        _ = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(budgets, [.milliseconds(1500)])

        attempt.now = { ContinuousClock.now }
        attempt.focusReady = { _ in withUnsafeCurrentTask { $0?.cancel() }; return false }
        attempt.findMinimizedWindow = { _, _ in XCTFail("Must not search for a cancelled request"); return nil }
        let cancelled = await Task {
            await attempt.run(target: self.target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        }.value
        XCTAssertEqual(cancelled, .cancelled)
    }

    func testTargetWithoutRestorableWindowKeepsWaitingForFocus() async {
        let state = State()
        state.frontmost = 10
        var checks = 0
        var searches = 0
        var attempt = state.attempt
        attempt.focusReady = { _ in checks += 1; return checks > 2 }
        attempt.findMinimizedWindow = { _, _ in searches += 1; return nil }
        attempt.restoreWindow = { _ in XCTFail("Nothing to restore"); return true }
        attempt.wait = {}
        let outcome = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .pastePosted)
        XCTAssertEqual(searches, 1)
        XCTAssertEqual(state.posts, [10])
    }

    func testChangesDuringWindowSearchLeaveTheMinimizedWindowAlone() async {
        let state = State()
        state.frontmost = 10
        var attempt = state.attempt
        attempt.focusReady = { _ in false }
        attempt.restoreWindow = { _ in XCTFail("Must not restore after the request became stale"); return true }

        attempt.findMinimizedWindow = { _, _ in state.changeCount += 1; return self.window }
        let clipboard = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(clipboard, .clipboardChanged)
        state.changeCount = 4

        var interrupted = false
        attempt.findMinimizedWindow = { _, _ in interrupted = true; return self.window }
        let input = await attempt.run(target: target(10), clipboardLease: 4,
                                      windowsClosed: { true }, interrupted: { interrupted })
        XCTAssertEqual(input, .unavailable)

        var permitted = true
        attempt.hasPermission = { permitted }
        attempt.findMinimizedWindow = { _, _ in permitted = false; return self.window }
        let revoked = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(revoked, .noPermission)
        attempt.hasPermission = { true }

        var clock = ContinuousClock.now
        attempt.now = { clock }
        attempt.findMinimizedWindow = { _, _ in clock += .seconds(3); return self.window }
        let expired = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(expired, .unavailable)
        attempt.now = { ContinuousClock.now }

        attempt.findMinimizedWindow = { _, _ in withUnsafeCurrentTask { $0?.cancel() }; return self.window }
        let cancelled = await Task {
            await attempt.run(target: self.target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        }.value
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertTrue(state.posts.isEmpty)
    }

    func testRestoresOnlyWhenEveryListedWindowIsMinimized() {
        let minimized: [String: Bool?] = ["a": true, "b": true, "c": true, "unknown": nil, "open": false]
        func pick(_ preferred: [String?], _ windows: [String]?) -> String? {
            ScreenshotPasteAttempt.minimizedWindowToRestore(preferred: preferred, windows: windows) { minimized[$0] ?? nil }
        }
        XCTAssertEqual(pick(["b", "c"], ["a", "b", "c"]), "b")
        XCTAssertEqual(pick([nil, "c"], ["a", "b", "c"]), "c")
        XCTAssertEqual(pick([nil, nil], ["a", "b"]), "a")
        XCTAssertEqual(pick(["x", nil], ["a", "b"]), "a")
        XCTAssertNil(pick(["a", nil], ["a", "open"]))
        XCTAssertNil(pick(["a", nil], ["a", "unknown"]))
        XCTAssertNil(pick(["a", "b"], nil))
        XCTAssertNil(pick(["a", "b"], []))
    }

    func testNoAccessibilityPermissionStillActivatesTargetWithoutPosting() async {
        let result = State()
        let target = target(10, activate: { result.frontmost = 10 })
        var attempt = result.attempt
        attempt.hasPermission = { false }
        attempt.focusReady = { _ in XCTFail("Must not call Accessibility without permission"); return false }
        let outcome = await attempt.run(target: target, clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .noPermission)
        XCTAssertEqual(result.frontmost, 10)
        XCTAssertTrue(result.posts.isEmpty)
    }

    func testClipboardChangeDuringFocusCheckPreventsPosting() async {
        let result = State()
        result.frontmost = 10
        var attempt = result.attempt
        attempt.focusReady = { _ in result.changeCount += 1; return true }
        let outcome = await attempt.run(target: target(10), clipboardLease: 4,
                                        windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(outcome, .clipboardChanged)
        XCTAssertTrue(result.posts.isEmpty)
    }

    func testFocusSwitchUserInputAndExitDuringFocusCheckPreventPosting() async {
        let state = State()
        state.frontmost = 10
        var attempt = state.attempt
        attempt.focusReady = { _ in state.frontmost = 30; return true }
        let switched = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(switched, .unavailable)
        state.frontmost = 10

        var interrupted = false
        attempt.focusReady = { _ in interrupted = true; return true }
        let input = await attempt.run(target: target(10), clipboardLease: 4, windowsClosed: { true }, interrupted: { interrupted })
        XCTAssertEqual(input, .unavailable)

        var running = true
        attempt.focusReady = { _ in running = false; return true }
        let exited = await attempt.run(target: target(10, running: { running }), clipboardLease: 4,
                                       windowsClosed: { true }, interrupted: { false })
        XCTAssertEqual(exited, .unavailable)
        XCTAssertTrue(state.posts.isEmpty)
    }

    /// Runs one paste at the cursor; `step` changes the desktop before each wait. 10 is the app in front.
    private func pasteAtCursor(_ state: State, from source: pid_t? = nil, shown: @escaping (pid_t) -> Bool = { _ in true }, owner: @escaping () -> pid_t?, released: @escaping () -> Bool = { true },
                               movedOn: @escaping () -> Bool = { false }, raised: @escaping (pid_t) -> Void = { _ in },
                               step: @escaping (Int) -> Void = { _ in }) async {
        var attempt = state.attempt
        var passes = 0
        // Time moves only with each pass, so a slow machine cannot use up the limit early.
        var clock = ContinuousClock.now
        attempt.now = { clock }
        attempt.keyboardOwner = { owner() }
        attempt.raiseFocusedWindow = { raised($0) }
        attempt.showsFocusedWindow = { shown($0) }
        attempt.findMinimizedWindow = { _, _ in XCTFail("Nothing should be restored."); return nil }
        attempt.wait = { passes += 1; step(passes); clock += .milliseconds(2); await Task.yield() }
        attempt.timeout = .milliseconds(150)
        await attempt.pasteAtCursor(from: source, clipboardLease: 4, keyboardReleased: released, movedOn: movedOn)
    }

    func testPastingAtTheCursorFollowsTheKeyboardIntoAFloatingWindow() async {
        let own = ProcessInfo.processInfo.processIdentifier
        let state = State()
        state.frontmost = 10
        var raised: [pid_t] = []
        await pasteAtCursor(state, owner: { 10 }, raised: { raised.append($0) })
        XCTAssertEqual(state.posts, [10])
        XCTAssertEqual(raised, [], "The app in front needs no help.")

        state.posts = []
        await pasteAtCursor(state, owner: { 20 }, raised: { XCTAssertTrue(state.posts.isEmpty); raised.append($0) })
        XCTAssertEqual(state.posts, [20], "The cursor is in the panel, not in the app behind it.")
        XCTAssertEqual(raised, [20])

        state.posts = []
        var owner = own
        await pasteAtCursor(state, owner: { owner }, step: { pass in
            XCTAssertTrue(state.posts.isEmpty)
            if pass == 3 { owner = 10 }
        })
        XCTAssertEqual(state.posts, [10], "Waits until the keyboard has left Seven.")

        state.posts = []
        await pasteAtCursor(state, owner: { nil })
        XCTAssertEqual(state.posts, [10], "The app in front when the system does not say.")
    }

    func testPastingAtTheCursorStopsWhenTheUserMovesOn() async {
        let state = State()
        state.frontmost = 10
        var movedOn = false
        await pasteAtCursor(state, owner: { 10 }, movedOn: { movedOn }, step: { _ in movedOn = true })
        await pasteAtCursor(state, owner: { 10 }, step: { _ in state.frontmost = 11 })
        state.frontmost = 10
        await pasteAtCursor(state, owner: { 10 }, step: { _ in state.changeCount = 5 })
        state.changeCount = 4
        var released = true
        await pasteAtCursor(state, owner: { 10 }, released: { released }, step: { pass in released = pass > 1 })
        XCTAssertEqual(state.posts, [], "Seven's own window took the keyboard back.")
        await pasteAtCursor(state, owner: { ProcessInfo.processInfo.processIdentifier })
        XCTAssertEqual(state.posts, [])
    }

    func testPastingReachesOnlyTheWindowThatHadTheKeyboard() async {
        let state = State()
        state.frontmost = 10
        await pasteAtCursor(state, from: 20, owner: { 10 })
        await pasteAtCursor(state, from: 20, owner: { nil })
        XCTAssertEqual(state.posts, [], "The panel closed, so nothing goes to the app behind it.")
        await pasteAtCursor(state, from: 20, shown: { _ in false }, owner: { 20 })
        XCTAssertEqual(state.posts, [], "The system still names a panel that is gone.")
        var owner: pid_t? = 10
        await pasteAtCursor(state, from: 20, owner: { owner }, step: { pass in if pass == 8 { owner = 20 } })
        XCTAssertEqual(state.posts, [], "A panel opened again is for something else.")
        await pasteAtCursor(state, from: ProcessInfo.processInfo.processIdentifier, owner: { 10 })
        XCTAssertEqual(state.posts, [], "Seven's own window had it and is gone.")
        await pasteAtCursor(state, from: 20, owner: { 20 })
        await pasteAtCursor(state, from: 10, shown: { _ in XCTFail("The app in front is not looked for."); return false }, owner: { 10 })
        XCTAssertEqual(state.posts, [20, 10])
        state.posts = []
        await pasteAtCursor(state, from: 10, owner: { 20 }, raised: { _ in XCTFail("Another app's panel is left alone.") })
        XCTAssertEqual(state.posts, [], "Meant for the app in front, it does not follow the keyboard into a panel.")
    }

    func testTheKeyboardGoesBackToTheAppInFrontOnlyWhenNobodyHasIt() async {
        let state = State()
        state.frontmost = 10
        var handed: [pid_t] = []
        func finish(from source: pid_t = 20, shown: @escaping (pid_t) -> Bool = { _ in true }, ownWindow: Bool = false,
                    permitted: Bool = true, owner: @escaping () -> pid_t?, step: @escaping (Int) -> Void = { _ in }) async -> [pid_t] {
            handed = []
            var attempt = state.attempt
            var passes = 0
            // Time moves only with each pass, so a slow machine cannot use up the limit early.
            var clock = ContinuousClock.now
            attempt.now = { clock }
            attempt.hasPermission = { permitted }
            attempt.keyboardOwner = { owner() }
            attempt.showsFocusedWindow = { shown($0) }
            attempt.handKeyboard = { handed.append($0) }
            attempt.wait = { passes += 1; step(passes); clock += .milliseconds(2); await Task.yield() }
            attempt.timeout = .milliseconds(200)
            await attempt.returnKeyboard(from: source, ownWindowHasKeyboard: { ownWindow })
            return handed
        }
        var result = await finish(owner: { nil })
        XCTAssertEqual(result, [10], "The panel closed and left the keyboard with nobody.")
        result = await finish(shown: { _ in false }, owner: { 20 })
        XCTAssertEqual(result, [10], "The system still names a panel that is gone.")
        var isShown = true
        result = await finish(shown: { _ in isShown }, owner: { 20 }, step: { pass in if pass == 5 { isShown = false } })
        XCTAssertEqual(result, [10], "A panel still fading out is given time to close.")

        result = await finish(owner: { 20 })
        XCTAssertEqual(result, [], "The panel is still open and has it.")
        result = await finish(owner: { 10 })
        XCTAssertEqual(result, [], "The app in front has it already.")
        result = await finish(from: 10, owner: { nil })
        XCTAssertEqual(result, [], "An app that had it all along needs no help, even when the system does not say.")
        result = await finish(ownWindow: true, owner: { nil })
        XCTAssertEqual(result, [], "A window of Seven's own took it.")
        result = await finish(permitted: false, owner: { nil })
        XCTAssertEqual(result, [])
        result = await finish(owner: { nil }, step: { _ in state.frontmost = 11 })
        XCTAssertEqual(result, [], "The user went to another app.")
        XCTAssertEqual(state.posts, [])
    }

    func testANewPasteTakesOverGivingTheKeyboardBack() async throws {
        _ = NSApplication.shared
        let state = State()
        state.frontmost = 10
        var handed: [pid_t] = []
        var attempt = state.attempt
        attempt.keyboardOwner = { nil }
        attempt.handKeyboard = { handed.append($0) }
        attempt.wait = { try? await Task.sleep(for: .milliseconds(10)) }
        let coordinator = ScreenshotDeliveryCoordinator(attempt: attempt)
        defer { coordinator.cancel() }

        coordinator.returnKeyboard(from: 20)
        coordinator.cancel()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(handed, [], "Whatever called it off decides where the keyboard goes.")

        // With the shelf kept open, the next card can be clicked while nobody has the keyboard, so the system names no one.
        coordinator.returnKeyboard(from: 20)
        coordinator.pasteInPlace(into: nil, from: nil, near: .zero, clipboardLease: 4)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(state.posts, [], "The app in front did not have the keyboard.")
        XCTAssertEqual(handed, [10], "It still gets the keyboard back, once.")

        coordinator.returnKeyboard(from: 20)
        coordinator.pasteInPlace(into: nil, from: 10, near: .zero, clipboardLease: 4)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(state.posts, [10], "A paste that names its app is not held to the one owed the keyboard.")
    }

    func testPastingInPlaceReachesSevensOwnFocusedTextWithoutAKeyPress() async throws {
        _ = NSApplication.shared
        final class Field: NSTextView {
            var pastes = 0
            override func paste(_ sender: Any?) { pastes += 1 }
        }
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = Field(frame: CGRect(x: 0, y: 0, width: 80, height: 40))
        window.contentView = field
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        let state = State()
        let coordinator = ScreenshotDeliveryCoordinator(attempt: state.attempt)
        defer { coordinator.cancel(); window.close() }
        coordinator.pasteInPlace(into: window, near: .zero, clipboardLease: 4)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(field.pastes, 1)
        XCTAssertTrue(state.posts.isEmpty)

        coordinator.pasteInPlace(into: window, near: .zero, clipboardLease: 3)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(field.pastes, 1, "The clipboard holds something else by now.")
    }

    func testEditorDeliveryUsesCopyCompletionOnlyOnce() {
        _ = NSApplication.shared
        let state = State()
        let coordinator = ScreenshotDeliveryCoordinator(attempt: state.attempt)
        var copied = 0
        var archived = 0
        var completed = 0
        var sounds = 0
        let editor = makeScreenshotEditorForTesting(
            image: NSImage(size: CGSize(width: 100, height: 80)), preferences: ScreenshotToolPreferences(),
            clipboardWriter: { _ in copied += 1; return true }, soundPlayer: { sounds += 1 }
        )
        editor.onScreenshotShelfExport = { action, _, url in
            XCTAssertEqual(action, .copy)
            XCTAssertNil(url)
            archived += 1
        }
        editor.onExportSuccess = { completed += 1 }
        let request = coordinator.begin(target(10), from: NSView())
        editor.performScrollAction(.deliver(request))
        editor.performScrollAction(.deliver(request))
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(archived, 1)
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(sounds, 1)
        coordinator.cancel()
        editor.close()
    }

    func testEveryEditorEntryOffersQuickPasteTargets() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        for source in ScreenshotEditorSource.allCases {
            let editor = makeScreenshotEditorForTesting(image: NSImage(size: CGSize(width: 100, height: 80)),
                                                        preferences: ScreenshotToolPreferences(), soundPlayer: {})
            defer { editor.close() }
            delegate.configureScreenshotEditor(editor, source: source, deliveryTargets: [target(10)])
            XCTAssertEqual(try deliveryButtonCount(editor), 1, "\(source)")
        }
    }

    func testEditingTheTranslatedImageKeepsTheQuickPasteTargets() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let editor = makeScreenshotEditorForTesting(image: NSImage(size: CGSize(width: 100, height: 80)),
                                                    preferences: ScreenshotToolPreferences(), soundPlayer: {})
        defer { editor.close() }
        delegate.configureScreenshotEditor(editor, source: .imageTranslation, deliveryTargets: [target(10), target(11)])
        let context = ScreenshotCenteredEditorContext(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)
        _ = try XCTUnwrap(editor.onEditTranslatedImage)(NSImage(size: CGSize(width: 100, height: 80)), context, nil)
        let replacement = try XCTUnwrap(delegate.screenshotEditors.last)
        defer { replacement.close() }
        XCTAssertFalse(replacement === editor)
        XCTAssertEqual(try deliveryButtonCount(replacement), 2)
    }

    private func deliveryButtonCount(_ editor: ScreenshotEditorWindowController) throws -> Int {
        try XCTUnwrap(try screenshotEditorTestSubviews(editor).compactMap { $0 as? ScreenshotDeliveryButtons }.first)
            .arrangedSubviews.count
    }

    func testPinEditorDeliveryCopiesAndAppliesChangesToThePin() throws {
        _ = NSApplication.shared
        let state = State()
        let coordinator = ScreenshotDeliveryCoordinator(attempt: state.attempt)
        let pin = ScreenshotPinWindowController(image: NSImage(size: CGSize(width: 100, height: 80)),
                                                preferences: ScreenshotPinPreferences(),
                                                toolbarPreferences: ScreenshotToolbarPreferences())
        defer { coordinator.cancel(); pin.close() }
        ScreenshotAuxiliaryWindows.show(pin, activateApplication: false)
        var copied = 0
        let editor = try XCTUnwrap(pin.makeEditor(preferences: ScreenshotToolPreferences(),
                                                  clipboardWriter: { _ in copied += 1; return true }))
        let canvas = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(editor.window?.contentView))
            .compactMap { $0 as? ScreenshotEditorCanvas }.first)
        canvas.document.commit(ScreenshotEditorStroke(id: UUID(), tool: .rectangle, start: CGPoint(x: 10, y: 10),
                                                      end: CGPoint(x: 60, y: 50), color: .red, width: 2, opacity: 1))
        ScreenshotAuxiliaryWindows.show(editor, activateApplication: false)
        XCTAssertTrue(editor.window?.isVisible ?? false)
        let request = coordinator.begin(target(10), from: NSView())
        editor.performScrollAction(.deliver(request))
        editor.performScrollAction(.deliver(request))
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(pin.annotationDocument.visible.count, 1)
        XCTAssertFalse(editor.window?.isVisible ?? false)
    }

    func testQuickPasteSharesClipboardBackingWithScreenshotHistory() throws {
        _ = NSApplication.shared
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }
        let size = CGSize(width: 36, height: 24)
        let raster = try XCTUnwrap(CGContext(
            data: nil, width: 72, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        raster.setFillColor(NSColor.blue.cgColor)
        raster.fill(CGRect(x: 0, y: 0, width: 72, height: 48))
        let image = NSImage(cgImage: try XCTUnwrap(raster.makeImage()), size: size)
        let context = ScreenshotCenteredEditorContext(
            screenFrame: CGRect(x: 0, y: 0, width: 700, height: 480), background: nil,
            placement: CGRect(origin: .zero, size: size)
        )
        let editor = ScreenshotEditorWindowController(image: image, context: .centered(context),
                                                      preferences: ScreenshotToolPreferences(), pasteboard: pasteboard)
        let state = State()
        let coordinator = ScreenshotDeliveryCoordinator(attempt: state.attempt)
        defer { coordinator.cancel(); editor.close() }
        var backing: ScreenshotClipboardBacking?
        editor.onScreenshotShelfExport = { _, _, _ in XCTFail("Quick Paste should archive the shared backing") }
        editor.onScreenshotShelfBackingExport = { action, shared, url in
            XCTAssertEqual(action, .copy)
            XCTAssertNil(url)
            backing = shared
        }

        let request = coordinator.begin(target(10), from: NSView())
        editor.performScrollAction(.deliver(request))
        let archived = try XCTUnwrap(backing)
        XCTAssertEqual(archived.size, size)
        XCTAssertEqual(archived.pixelWidth, raster.width)
        XCTAssertEqual(archived.pixelHeight, raster.height)
        XCTAssertEqual(try XCTUnwrap(pasteboard.data(forType: .png)), try XCTUnwrap(archived.obtainPNGData()))
    }

    private let window = ScreenshotRestorableWindow(element: AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier))

    private func target(_ pid: pid_t, bundle: String = "com.example.target", running: @escaping () -> Bool = { true },
                        activate: @escaping () -> Void = {}) -> ScreenshotDeliveryTarget {
        ScreenshotDeliveryTarget(identity: .init(bundleID: bundle, pid: pid, launched: nil), name: "Example",
                                 icon: NSImage(), isRunning: running, activate: activate)
    }

    @MainActor private final class State {
        var frontmost: pid_t? = 20
        var changeCount = 4
        var closed = true
        var activations = 0
        var posts: [pid_t] = []

        var attempt: ScreenshotPasteAttempt {
            ScreenshotPasteAttempt(frontmostPID: { self.frontmost }, clipboardCount: { self.changeCount },
                                   hasPermission: { true }, focusReady: { _ in true },
                                   sendPaste: { self.posts.append($0); return true })
        }
    }
}
