import AppKit
import ApplicationServices
import XCTest
@testable import Seven

final class SelectionBubbleTests: XCTestCase {
    func testGesturePolicyAcceptsSelectionGesturesAndRejectsPlainClicksOrBlockedModifiers() {
        let safari = "com.apple.Safari"
        let terminal = "com.mitchellh.ghostty"
        let jetbrains = "com.jetbrains.intellij"
        let wechat = "com.tencent.xinWeChat"

        // Plain click and tiny jitter are ignored.
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 0, duration: 0.1, clickCount: 1, modifiers: [], bundleID: safari))
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 5.9, duration: 0.2, clickCount: 1, modifiers: [], bundleID: safari))
        // Drag above the unified 6pt threshold succeeds across both AX and clipboard-fallback apps.
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 6.0, duration: 0.2, clickCount: 1, modifiers: [], bundleID: safari))
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 6.0, duration: 0.2, clickCount: 1, modifiers: [], bundleID: wechat))
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 40, duration: 0.01, clickCount: 1, modifiers: [], bundleID: safari))
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 40, duration: 9.0, clickCount: 1, modifiers: [], bundleID: safari))

        // Double-click, triple-click, and Shift+click succeed.
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 0, duration: 0.15, clickCount: 2, modifiers: [], bundleID: safari))
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 1, duration: 0.2, clickCount: 3, modifiers: [], bundleID: safari))
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 0, duration: 0.1, clickCount: 1, modifiers: .shift, bundleID: safari))

        // Command/Control always disqualify; Option is allowed only in terminals and editors.
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 30, duration: 0.2, clickCount: 1, modifiers: .command, bundleID: safari))
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 30, duration: 0.2, clickCount: 1, modifiers: .control, bundleID: terminal))
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 30, duration: 0.2, clickCount: 1, modifiers: .option, bundleID: safari))
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 30, duration: 0.2, clickCount: 1, modifiers: .option, bundleID: terminal))
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 30, duration: 0.2, clickCount: 1, modifiers: .option, bundleID: jetbrains))
    }

    func testWindowGeometryChangeAndSelectionDiffFilterStaleSelections() {
        let base = CGRect(x: 100, y: 120, width: 800, height: 600)
        XCTAssertFalse(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: base))
        XCTAssertFalse(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: base.offsetBy(dx: 1, dy: -1)))
        XCTAssertTrue(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: base.offsetBy(dx: 5, dy: 0)))
        XCTAssertTrue(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: CGRect(x: 100, y: 120, width: 810, height: 600)))
        XCTAssertFalse(SelectionBubblePolicy.didWindowGeometryChange(before: nil, after: base))

        let firstBounds = CGRect(x: 10, y: 20, width: 60, height: 18)
        let secondBounds = CGRect(x: 10, y: 80, width: 60, height: 18)
        let prior = SelectedText(text: "hello", appKitBounds: firstBounds)
        XCTAssertFalse(SelectionBubblePolicy.selectionChanged(current: SelectedText(text: "hello", appKitBounds: firstBounds), prior: prior))
        XCTAssertTrue(SelectionBubblePolicy.selectionChanged(current: SelectedText(text: "hello", appKitBounds: secondBounds), prior: prior))
        XCTAssertTrue(SelectionBubblePolicy.selectionChanged(current: SelectedText(text: "world", appKitBounds: firstBounds), prior: prior))
    }

    func testCopyOnSelectRespectsFallbackToggleHostAllowlistAndTransientOrConcealedMarkers() {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("Terminal text", forType: .string))

        // Disabled fallback must never accept pasteboard text.
        XCTAssertNil(SelectionBubblePolicy.copyOnSelectText(allowsClipboardFallback: false, bundleID: "com.googlecode.iterm2", pasteboard: pasteboard))
        // Non-terminal/editor apps must not accept ambient pasteboard changes.
        XCTAssertNil(SelectionBubblePolicy.copyOnSelectText(allowsClipboardFallback: true, bundleID: "com.apple.Safari", pasteboard: pasteboard))
        // Enabled fallback in a terminal accepts plain text.
        XCTAssertEqual(SelectionBubblePolicy.copyOnSelectText(allowsClipboardFallback: true, bundleID: "com.googlecode.iterm2", pasteboard: pasteboard), "Terminal text")

        // Concealed or transient items must be rejected.
        for marker in [PasteboardSnapshot.transientType, PasteboardSnapshot.autoGeneratedType, PasteboardSnapshot.concealedType] {
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setString("Secret text", forType: .string))
            XCTAssertTrue(item.setData(Data(), forType: marker))
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([item]))
            XCTAssertNil(SelectionBubblePolicy.copyOnSelectText(allowsClipboardFallback: true, bundleID: "com.googlecode.iterm2", pasteboard: pasteboard))
        }
    }

    func testSelectionTextValidationRequiresLettersAndRespectsLengthCap() {
        XCTAssertFalse(SelectionBubblePolicy.isValidSelectionText(nil))
        XCTAssertFalse(SelectionBubblePolicy.isValidSelectionText("   \n\t "))
        XCTAssertFalse(SelectionBubblePolicy.isValidSelectionText("123456.78"))
        XCTAssertFalse(SelectionBubblePolicy.isValidSelectionText("--- === !@#"))
        XCTAssertTrue(SelectionBubblePolicy.isValidSelectionText("Hello"))
        XCTAssertTrue(SelectionBubblePolicy.isValidSelectionText("你好 2026"))
        XCTAssertFalse(SelectionBubblePolicy.isValidSelectionText(String(repeating: "a", count: SelectionBubblePolicy.maximumSelectionCharacters + 1)))
    }

    func testFallbackHostAndCommandPlanningProtectRemoteDesktopAndExcludedApps() {
        XCTAssertTrue(SelectionBubblePolicy.isBlockedHostBundleID("com.1password.1password"))
        XCTAssertTrue(SelectionBubblePolicy.isBlockedHostBundleID("com.apple.ScreenContinuity"))
        XCTAssertTrue(SelectionBubblePolicy.isBlockedHostBundleID("com.electron.lark.helper"))
        XCTAssertFalse(SelectionBubblePolicy.allowsClipboardFallback(forBundleID: "com.apple.finder"))
        XCTAssertFalse(SelectionBubblePolicy.allowsClipboardFallback(forBundleID: "com.figma.desktop"))
        XCTAssertTrue(SelectionBubblePolicy.allowsClipboardFallback(forBundleID: "com.tencent.xinWeChat"))
        XCTAssertTrue(SelectionBubblePolicy.allowsClipboardFallback(forBundleID: "com.microsoft.Word"))

        // Non-text pixel surface (such as remote desktop or VM) must never receive synthetic Command-C.
        let remoteApp = "com.example.RemoteDesktop"
        XCTAssertFalse(SelectionBubblePolicy.allowsSyntheticCopyKey(bundleID: remoteApp, targetRole: kAXGroupRole))
        XCTAssertEqual(SelectionBubblePolicy.clipboardCommandPlan(menu: .disabled, allowsKeystroke: true), .skip)
        XCTAssertEqual(SelectionBubblePolicy.clipboardCommandPlan(menu: .enabled, allowsKeystroke: false), .menuPress)
        XCTAssertEqual(SelectionBubblePolicy.clipboardCommandPlan(menu: .enabled, allowsKeystroke: true), .menuPressThenKey)
        XCTAssertEqual(SelectionBubblePolicy.clipboardCommandPlan(menu: .unknown, allowsKeystroke: false), .skip)
        XCTAssertEqual(SelectionBubblePolicy.clipboardCommandPlan(menu: .unknown, allowsKeystroke: true), .keyOnly)

        XCTAssertTrue(SelectionBubblePolicy.allowsSyntheticCopyKey(bundleID: remoteApp, targetRole: kAXTextAreaRole))
        XCTAssertTrue(SelectionBubblePolicy.allowsSyntheticCopyKey(bundleID: "dev.warp.Warp-Stable", targetRole: kAXGroupRole))
    }

    func testPlacementFrameFlipsNearEdgesAndStaysInsideVisibleFrame() {
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let size = NSSize(width: Design.SelectionBubble.size, height: Design.SelectionBubble.size)

        let normal = SelectionBubblePolicy.placementFrame(near: NSPoint(x: 400, y: 400), within: visible, bubbleSize: size)
        XCTAssertEqual(normal.minX, 408)
        XCTAssertEqual(normal.minY, 406)

        let topRight = SelectionBubblePolicy.placementFrame(near: NSPoint(x: 990, y: 790), within: visible, bubbleSize: size)
        XCTAssertLessThanOrEqual(topRight.maxX, visible.maxX - Design.SelectionBubble.screenMargin)
        XCTAssertLessThanOrEqual(topRight.maxY, visible.maxY - Design.SelectionBubble.screenMargin)
        XCTAssertLessThan(topRight.minX, 990)
        XCTAssertLessThan(topRight.maxY, 790)
    }

    @MainActor
    func testPreferencesDefaultStateAndPersistence() throws {
        let suite = "SevenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = SelectionBubblePreferences(defaults: defaults)
        XCTAssertFalse(prefs.isEnabled)
        XCTAssertEqual(prefs.triggerMode, .click)
        XCTAssertTrue(prefs.allowsClipboardFallback)
        XCTAssertTrue(prefs.excludedBundleIDs.isEmpty)

        prefs.isEnabled = true
        prefs.triggerMode = .hover
        prefs.allowsClipboardFallback = false
        prefs.setExcluded(true, bundleID: "com.microsoft.VSCode")
        prefs.exclude(["com.apple.Terminal", "  "])

        let reloaded = SelectionBubblePreferences(defaults: defaults)
        XCTAssertTrue(reloaded.isEnabled)
        XCTAssertEqual(reloaded.triggerMode, .hover)
        XCTAssertFalse(reloaded.allowsClipboardFallback)
        XCTAssertTrue(reloaded.isExcluded("com.microsoft.VSCode"))
        XCTAssertTrue(reloaded.isExcluded("com.apple.Terminal"))

        reloaded.setExcluded(false, bundleID: "com.apple.Terminal")
        XCTAssertFalse(reloaded.isExcluded("com.apple.Terminal"))
    }

    func testLosslessPasteboardSnapshotPreservesAllRepresentationsAndRespectsSizeCapAndTransientFlag() {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setData(Data(repeating: 1, count: 64), forType: .png))
        XCTAssertTrue(item.setData(Data(repeating: 2, count: 128), forType: .tiff))
        XCTAssertTrue(pasteboard.writeObjects([item]))

        // Both PNG and TIFF are preserved when within maxBytes.
        let capped = PasteboardSnapshot.capture(from: pasteboard, maxBytes: 256)
        XCTAssertNotNil(capped)
        XCTAssertEqual(Set(capped?.items.first?.values.map(\.0) ?? []), Set([.png, .tiff]))

        // Combined size (192 bytes) exceeds a 128-byte cap, so capture aborts instead of dropping TIFF.
        XCTAssertNil(PasteboardSnapshot.capture(from: pasteboard, maxBytes: 128))

        // Default restore (hotkey path) does not add transient markers.
        let beforeDefaultRestore = pasteboard.changeCount
        XCTAssertTrue(capped?.restore(to: pasteboard, ifUnchangedSince: beforeDefaultRestore) == true)
        XCTAssertFalse(pasteboard.types?.contains(PasteboardSnapshot.transientType) == true)
        XCTAssertNotNil(pasteboard.data(forType: .png))
        XCTAssertNotNil(pasteboard.data(forType: .tiff))

        // Bubble restore marks the restored item transient/auto-generated without duplicating markers on recapture.
        let beforeTransientRestore = pasteboard.changeCount
        XCTAssertTrue(capped?.restore(to: pasteboard, ifUnchangedSince: beforeTransientRestore, markTransient: true) == true)
        XCTAssertTrue(pasteboard.types?.contains(PasteboardSnapshot.transientType) == true)
        XCTAssertTrue(pasteboard.types?.contains(PasteboardSnapshot.autoGeneratedType) == true)

        let recaptured = PasteboardSnapshot.capture(from: pasteboard, maxBytes: 256)
        XCTAssertEqual(Set(recaptured?.items.first?.values.map(\.0) ?? []), Set([.png, .tiff]))
    }

    @MainActor
    func testBubbleClipboardFallbackPrefersMenuPressAndRestoresClipboard() async {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("Original clipboard", forType: .string))

        let reader = SelectionReader()
        let menuItem = AXUIElementCreateSystemWide()
        var pressed = 0
        var sentKey = 0

        let text = await reader.readBubbleUsingClipboardFallback(
            applicationPID: 1,
            command: .init(plan: .menuPressThenKey, menuItem: menuItem),
            waitModifiers: false,
            pasteboard: pasteboard,
            targetIsFrontmost: { true },
            pressMenu: { _ in
                pressed += 1
                pasteboard.clearContents()
                return pasteboard.setString("Copied via menu", forType: .string)
            },
            sendCopyShortcut: {
                sentKey += 1
                return true
            }
        )

        XCTAssertEqual(text, "Copied via menu")
        XCTAssertEqual(pressed, 1)
        XCTAssertEqual(sentKey, 0)
        XCTAssertEqual(pasteboard.string(forType: .string), "Original clipboard")
        XCTAssertTrue(pasteboard.types?.contains(PasteboardSnapshot.transientType) == true)
    }

    @MainActor
    func testBubbleClipboardFallbackMenuFailureDoesNotWaitOrOverwriteSubsequentUserCopy() async throws {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("Original clipboard", forType: .string))

        let reader = SelectionReader()
        let menuItem = AXUIElementCreateSystemWide()
        let started = ContinuousClock.now

        let result = await reader.readBubbleUsingClipboardFallback(
            applicationPID: 1,
            command: .init(plan: .menuPress, menuItem: menuItem),
            waitModifiers: false,
            pasteboard: pasteboard,
            menuWait: .milliseconds(500),
            keyWait: .milliseconds(500),
            targetIsFrontmost: { true },
            pressMenu: { _ in false }
        )

        XCTAssertNil(result)
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(150))

        // A user copy right after timeout/failure must never be overwritten by an old snapshot.
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("User copied B", forType: .string))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(pasteboard.string(forType: .string), "User copied B")
    }

    @MainActor
    func testBubbleClipboardFallbackMenuOnlyNeverPostsKeystrokeAndRejectsFilePayload() async {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("Original clipboard", forType: .string))

        let reader = SelectionReader()
        let menuItem = AXUIElementCreateSystemWide()
        var sentKey = 0

        let rejected = await reader.readBubbleUsingClipboardFallback(
            applicationPID: 1,
            command: .init(plan: .menuPress, menuItem: menuItem),
            waitModifiers: false,
            pasteboard: pasteboard,
            menuWait: .milliseconds(40),
            keyWait: .milliseconds(40),
            targetIsFrontmost: { true },
            pressMenu: { _ in
                let file = NSPasteboardItem()
                _ = file.setString("file:///Demo.txt", forType: .fileURL)
                _ = file.setString("Demo.txt", forType: .string)
                pasteboard.clearContents()
                return pasteboard.writeObjects([file])
            },
            sendCopyShortcut: {
                sentKey += 1
                return true
            }
        )

        XCTAssertNil(rejected)
        XCTAssertEqual(sentKey, 0)
        XCTAssertEqual(pasteboard.string(forType: .string), "Original clipboard")
    }

    @MainActor
    func testBubbleClipboardFallbackCancellationDoesNotOverwriteSubsequentUserCopy() async throws {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("Original clipboard", forType: .string))

        let reader = SelectionReader()
        let menuItem = AXUIElementCreateSystemWide()
        let fallbackTask = Task { @MainActor in
            await reader.readBubbleUsingClipboardFallback(
                applicationPID: 1,
                command: .init(plan: .menuPress, menuItem: menuItem),
                waitModifiers: false,
                pasteboard: pasteboard,
                menuWait: .milliseconds(300),
                keyWait: .milliseconds(300),
                targetIsFrontmost: { true },
                pressMenu: { _ in true }
            )
        }

        try await Task.sleep(for: .milliseconds(25))
        fallbackTask.cancel()
        let result = await fallbackTask.value
        XCTAssertNil(result)

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("User copied B after cancel", forType: .string))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(pasteboard.string(forType: .string), "User copied B after cancel")
    }

    func testBubbleAccessibilityProbePreservesFocusedIdentityWhenHitEqualsFocusedAndBlocksProtectedNodes() throws {
        var caret = CFRange(location: 3, length: 0)
        let caretValue = try XCTUnwrap(AXValueCreate(.cfRange, &caret))
        let node = AXUIElementCreateSystemWide()

        // Hit == Focused with empty caret in a text area must return .none (not .unavailable).
        let caretReader = SelectionReader(attribute: { _, name in
            switch name {
            case kAXRoleAttribute: return kAXTextAreaRole as CFString
            case kAXSelectedTextRangeAttribute: return caretValue
            default: return nil
            }
        })
        XCTAssertEqual(caretReader.probeBubbleAccessibility(hit: node, focused: node), .none)

        // Hit == Focused on an object selection role (AXRow) must return .none.
        let rowReader = SelectionReader(attribute: { _, name in
            name == kAXRoleAttribute ? kAXRowRole as CFString : nil
        })
        XCTAssertEqual(rowReader.probeBubbleAccessibility(hit: node, focused: node), .none)

        // Secure field and AXContainsProtectedContent must return .blocked.
        let secureReader = SelectionReader(attribute: { _, name in
            switch name {
            case kAXRoleAttribute: return kAXTextFieldRole as CFString
            case kAXSubroleAttribute: return kAXSecureTextFieldSubrole as CFString
            case kAXSelectedTextAttribute: return "secret" as CFString
            default: return nil
            }
        })
        XCTAssertEqual(secureReader.probeBubbleAccessibility(hit: node, focused: node), .blocked)

        let protectedReader = SelectionReader(attribute: { _, name in
            switch name {
            case kAXRoleAttribute: return kAXStaticTextRole as CFString
            case "AXContainsProtectedContent": return NSNumber(value: true)
            case kAXSelectedTextAttribute: return "protected" as CFString
            default: return nil
            }
        })
        XCTAssertEqual(protectedReader.probeBubbleAccessibility(hit: node, focused: node), .blocked)
    }

    func testProbeCopyMenuItemRequiresExplicitModifiersEnabledStateAndRespectsBudget() {
        let app = AXUIElementCreateApplication(10)
        let menuBar = AXUIElementCreateApplication(11)
        let appleMenu = AXUIElementCreateApplication(12)
        let appMenu = AXUIElementCreateApplication(13)
        let fileMenu = AXUIElementCreateApplication(14)
        let editBarItem = AXUIElementCreateApplication(15)
        let editMenu = AXUIElementCreateApplication(16)
        let copyItem = AXUIElementCreateApplication(17)

        func makeReader(modifiers: Any?, enabled: Any?) -> SelectionReader {
            SelectionReader(attribute: { element, name in
                if CFEqual(element, app) { return name == kAXMenuBarAttribute ? menuBar : nil }
                if CFEqual(element, menuBar) { return name == kAXChildrenAttribute ? [appleMenu, appMenu, fileMenu, editBarItem] as CFArray : nil }
                if CFEqual(element, editBarItem) { return name == kAXChildrenAttribute ? [editMenu] as CFArray : nil }
                if CFEqual(element, editMenu) { return name == kAXChildrenAttribute ? [copyItem] as CFArray : nil }
                if CFEqual(element, copyItem) {
                    switch name {
                    case kAXMenuItemCmdCharAttribute: return "C" as CFString
                    case kAXMenuItemCmdModifiersAttribute: return modifiers as? CFTypeRef
                    case kAXEnabledAttribute: return enabled as? CFTypeRef
                    default: return nil
                    }
                }
                return nil
            })
        }

        // Missing modifiers must not be treated as unmodified Command-C.
        XCTAssertEqual(makeReader(modifiers: nil, enabled: kCFBooleanTrue).probeCopyMenuItem(application: app, timeout: 1).availability, .unknown)
        // Non-zero modifiers (e.g. Shift+Cmd+C) must be skipped.
        XCTAssertEqual(makeReader(modifiers: NSNumber(value: 1), enabled: kCFBooleanTrue).probeCopyMenuItem(application: app, timeout: 1).availability, .unknown)
        // Missing enabled attribute must be treated as unavailable, not enabled.
        XCTAssertEqual(makeReader(modifiers: NSNumber(value: 0), enabled: nil).probeCopyMenuItem(application: app, timeout: 1).availability, .unknown)
        // Explicit disabled and enabled states are preserved.
        XCTAssertEqual(makeReader(modifiers: NSNumber(value: 0), enabled: kCFBooleanFalse).probeCopyMenuItem(application: app, timeout: 1).availability, .disabled)
        XCTAssertEqual(makeReader(modifiers: NSNumber(value: 0), enabled: kCFBooleanTrue).probeCopyMenuItem(application: app, timeout: 1).availability, .enabled)

        // Exhausted total budget makes zero AX calls.
        let budgeted = SelectionReader(attribute: { _, _ in
            XCTFail("An exhausted menu probe budget must not make any AX calls")
            return nil
        })
        XCTAssertEqual(budgeted.probeCopyMenuItem(application: app, timeout: 0).availability, .unknown)
    }

    func testSecureFieldBlocksAccessibilitySelectionAndNeverFallsBackToCopy() async {
        let reader = SelectionReader(attribute: { _, name in
            switch name {
            case kAXRoleAttribute: return kAXTextFieldRole as CFString
            case kAXSubroleAttribute: return kAXSecureTextFieldSubrole as CFString
            case kAXSelectedTextAttribute: return "secret" as CFString
            default: return nil
            }
        })
        do {
            _ = try await reader.readSelection(focused: AXUIElementCreateSystemWide(), applicationPID: nil) { _ in
                XCTFail("Secure text fields must never invoke copy fallback")
                return ""
            }
            XCTFail("Secure text fields must report noSelection")
        } catch {
            XCTAssertEqual(error as? SelectionReadError, .noSelection)
        }
    }

    func testSubstringRejectsSplitUTF16SurrogatePair() {
        let text = "😀abc"
        // Emoji uses two UTF-16 code units (indices 0 and 1); slicing only index 0 or starting at index 1 splits the pair.
        XCTAssertNil(SelectionTextDecoder.substring(text, utf16Range: CFRange(location: 0, length: 1)))
        XCTAssertNil(SelectionTextDecoder.substring(text, utf16Range: CFRange(location: 1, length: 2)))
        XCTAssertEqual(SelectionTextDecoder.substring(text, utf16Range: CFRange(location: 0, length: 3)), "😀a")
    }

    @MainActor
    func testControllerLeavesGlobalMonitorOffWhileFeatureDisabled() throws {
        let suite = "SevenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = SelectionBubblePreferences(defaults: defaults)
        let controller = SelectionBubbleController(preferences: prefs, selectionReader: SelectionReader())
        controller.start()
        defer { controller.stop() }
        XCTAssertFalse(controller.isMonitoring)
    }
}
