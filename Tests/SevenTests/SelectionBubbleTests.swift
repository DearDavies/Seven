import AppKit
import ApplicationServices
import XCTest
@testable import Seven

final class SelectionBubbleTests: XCTestCase {
    func testGesturePolicyAcceptsSelectionGesturesAndRejectsPlainClicksOrBlockedModifiers() {
        let safari = "com.apple.Safari"
        let terminal = "com.mitchellh.ghostty"
        let jetbrains = "com.jetbrains.intellij"

        // Plain click and tiny jitter are ignored.
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 0, duration: 0.1, clickCount: 1, modifiers: [], bundleID: safari))
        XCTAssertFalse(SelectionBubblePolicy.shouldInspect(dragDistance: 5.9, duration: 0.2, clickCount: 1, modifiers: [], bundleID: safari))
        // Drag above threshold succeeds.
        XCTAssertTrue(SelectionBubblePolicy.shouldInspect(dragDistance: 6.0, duration: 0.2, clickCount: 1, modifiers: [], bundleID: safari))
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

    func testWindowGeometryChangeDetectsWindowDragAndResize() {
        let base = CGRect(x: 100, y: 120, width: 800, height: 600)
        XCTAssertFalse(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: base))
        XCTAssertFalse(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: base.offsetBy(dx: 1, dy: -1)))
        XCTAssertTrue(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: base.offsetBy(dx: 5, dy: 0)))
        XCTAssertTrue(SelectionBubblePolicy.didWindowGeometryChange(before: base, after: CGRect(x: 100, y: 120, width: 810, height: 600)))
        XCTAssertFalse(SelectionBubblePolicy.didWindowGeometryChange(before: nil, after: base))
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
        let size = NSSize(width: 24, height: 24)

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

    func testPasteboardSnapshotCapsSizeSkipsRedundantTIFFAndMarksRestoredItemTransient() {
        let pasteboard = NSPasteboard(name: .init("SevenTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setData(Data(repeating: 1, count: 64), forType: .png))
        XCTAssertTrue(item.setData(Data(repeating: 2, count: 2048), forType: .tiff))
        XCTAssertTrue(pasteboard.writeObjects([item]))

        // TIFF is skipped when PNG is present, so a 256-byte cap still succeeds.
        let capped = PasteboardSnapshot.capture(from: pasteboard, maxBytes: 256)
        XCTAssertNotNil(capped)
        XCTAssertEqual(capped?.items.first?.values.map(\.0), [.png])

        // Exceeding the byte limit returns nil so large clipboard items are never clobbered.
        XCTAssertNil(PasteboardSnapshot.capture(from: pasteboard, maxBytes: 32))

        // Restoring marks the item transient/auto-generated without duplicating markers on recapture.
        let beforeRestore = pasteboard.changeCount
        XCTAssertTrue(capped?.restore(to: pasteboard, ifUnchangedSince: beforeRestore) == true)
        XCTAssertTrue(pasteboard.types?.contains(PasteboardSnapshot.transientType) == true)
        XCTAssertTrue(pasteboard.types?.contains(PasteboardSnapshot.autoGeneratedType) == true)

        let recaptured = PasteboardSnapshot.capture(from: pasteboard, maxBytes: 256)
        XCTAssertEqual(recaptured?.items.first?.values.map(\.0), [.png])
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
            lateWatch: .milliseconds(20),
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
    func testBubbleClipboardFallbackRestoresLateWriteEvenAfterTaskCancellation() async throws {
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
                menuWait: .milliseconds(200),
                keyWait: .milliseconds(200),
                lateWatch: .milliseconds(300),
                targetIsFrontmost: { true },
                pressMenu: { _ in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(90))
                        pasteboard.clearContents()
                        _ = pasteboard.setString("Late copied text", forType: .string)
                    }
                    return true
                }
            )
        }

        try await Task.sleep(for: .milliseconds(25))
        fallbackTask.cancel()
        let result = await fallbackTask.value
        XCTAssertNil(result)

        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(pasteboard.string(forType: .string), "Original clipboard")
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
