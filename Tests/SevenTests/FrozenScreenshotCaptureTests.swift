import AppKit
import XCTest
@testable import Seven

@MainActor
private final class FrozenCaptureFixture: FrozenScreenshotCapturing {
    var calls = 0
    var frames: [FrozenScreenshotFrame] = []
    var fails = false
    func freezeScreens() async throws -> [FrozenScreenshotFrame] {
        calls += 1
        if fails { throw CocoaError(.featureUnsupported) }
        return frames
    }
}

@MainActor
private final class SuspendedFrozenCapture: FrozenScreenshotCapturing {
    var onRequest: ((Int) -> Void)?
    var onReturn: ((Int, Bool) -> Void)?
    private var requestCount = 0
    private var pending: [Int: CheckedContinuation<[FrozenScreenshotFrame], Never>] = [:]

    func freezeScreens() async throws -> [FrozenScreenshotFrame] {
        requestCount += 1
        let request = requestCount
        let frames = await withCheckedContinuation { continuation in
            pending[request] = continuation
            onRequest?(request)
        }
        onReturn?(request, Task.isCancelled)
        return frames
    }

    func complete(_ request: Int, with frames: [FrozenScreenshotFrame]) {
        pending.removeValue(forKey: request)?.resume(returning: frames)
    }

    func finishOutstandingRequests() {
        for request in Array(pending.keys) { complete(request, with: []) }
    }
}

@MainActor
final class FrozenScreenshotCaptureTests: XCTestCase {
    func testSelectionResizeTruncatesClampsAndKeepsOriginalOppositeAnchor() {
        let original = CGRect(x: 20, y: 30, width: 40, height: 50)
        let bounds = CGSize(width: 100, height: 100)
        XCTAssertEqual(FrozenSelectionGeometry.resized(original, handle: .topRight, to: CGPoint(x: 105.9, y: 93.9), within: bounds), CGRect(x: 20, y: 30, width: 80, height: 63))
        XCTAssertEqual(FrozenSelectionGeometry.resized(original, handle: .bottomLeft, to: CGPoint(x: -4.5, y: -2.8), within: bounds), CGRect(x: 0, y: 0, width: 60, height: 80))
        XCTAssertEqual(FrozenSelectionGeometry.resized(original, handle: .left, to: CGPoint(x: 85.8, y: 40), within: bounds), CGRect(x: 60, y: 30, width: 25, height: 50))
        // When the same drag crosses the opposite edge, keep referencing the original rect from mouseDown instead of accumulating the previous normalized rect.
        XCTAssertEqual(FrozenSelectionGeometry.resized(original, handle: .left, to: CGPoint(x: 90, y: 40), within: bounds), CGRect(x: 60, y: 30, width: 30, height: 50))
    }

    func testSelectionMovePreservesSizeAndWritesIntegerMouseAnchor() {
        let original = CGRect(x: 20, y: 30, width: 40, height: 50)
        let bounds = CGSize(width: 100, height: 100)
        let point = CGPoint(x: 45.9, y: 50.9)
        let first = FrozenSelectionGeometry.moved(original, from: CGPoint(x: 40, y: 50), to: point, within: bounds)
        XCTAssertEqual(first, CGRect(x: 25, y: 30, width: 40, height: 50))
        XCTAssertEqual(FrozenSelectionGeometry.movingAnchor(for: point), CGPoint(x: 45, y: 50))
        XCTAssertEqual(FrozenSelectionGeometry.moved(first, from: CGPoint(x: 45, y: 50), to: CGPoint(x: 200, y: 200), within: bounds), CGRect(x: 60, y: 50, width: 40, height: 50))
        XCTAssertEqual(FrozenSelectionGeometry.moved(original, from: .zero, to: CGPoint(x: -100, y: -100), within: bounds), CGRect(x: 0, y: 0, width: 40, height: 50))
    }

    private func image(width: Int, height: Int) throws -> CGImage {
        let bytes = [UInt8](repeating: 255, count: width * height * 4)
        let data = Data(bytes) as CFData
        let provider = try XCTUnwrap(CGDataProvider(data: data))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
    func testFrozenSelectionUsesOriginalPixelsAndRetainsLogicalSize() throws {
        let frame = FrozenScreenshotFrame(screenFrame: CGRect(x: -200, y: 100, width: 100, height: 80),
                                          image: try image(width: 200, height: 160))
        let cropped = try XCTUnwrap(frame.croppedImage(in: CGRect(x: 10, y: 20, width: 30, height: 40)))
        XCTAssertEqual(cropped.size, CGSize(width: 30, height: 40))
        let result = try XCTUnwrap(cropped.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(result.width, 60)
        XCTAssertEqual(result.height, 80)
    }
    /// macOS reports windows under a fully opaque overlay as hidden, and browsers then stop building their page tree.
    func testFrozenScreenDoesNotFullyOccludeTheWindowsBelow() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let capture = FrozenCaptureFixture()
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen.frame, image: try image(width: 200, height: 160))]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()), windowCandidatesProvider: { [] }, hasAccessibilityPermission: { false })
        defer { coordinator.cancel() }
        coordinator.start { _ in }
        await waitForSelectionPanel()
        let overlays = NSApp.windows.filter { $0 is ScreenshotEditorOverlayPanel && $0.isVisible }
        XCTAssertFalse(overlays.isEmpty)
        XCTAssertTrue(overlays.allSatisfy { $0.alphaValue < 1 })
    }

    func testScreenshotShelfHidesBeforeFreezeAndCannotOpenDuringCapture() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let screen = try XCTUnwrap(NSScreen.main)
        let capture = FrozenCaptureFixture()
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen.frame, image: try image(width: 200, height: 160))]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()), windowCandidatesProvider: { [] }, hasAccessibilityPermission: { false })
        let app = AppDelegate(frozenScreenshotCapture: coordinator)
        app.screenshotShelfPreferences = ScreenshotShelfPreferences(store: ScreenshotShelfStore(directory: root),
                                                                     defaults: try XCTUnwrap(isolatedDefaults()))
        defer { coordinator.cancel(); app.hideScreenshotShelf() }
        app.toggleScreenshotShelf()
        XCTAssertTrue(app.screenshotShelfPanel?.isVisible == true)
        app.captureScreenshot()
        XCTAssertTrue(coordinator.isCapturing)
        XCTAssertFalse(app.screenshotShelfPanel?.isVisible == true)
        app.toggleScreenshotShelf()
        XCTAssertFalse(app.screenshotShelfPanel?.isVisible == true)
        await waitForSelectionPanel()
        XCTAssertEqual(capture.calls, 1)
        coordinator.cancel()
        app.toggleScreenshotShelf()
        XCTAssertTrue(app.screenshotShelfPanel?.isVisible == true)
    }

    func testShortcutsDuringACaptureNeverOpenAWindowBeneathIt() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let screen = try XCTUnwrap(NSScreen.main)
        let capture = FrozenCaptureFixture()
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen.frame, image: try image(width: Int(screen.frame.width), height: Int(screen.frame.height)))]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()), windowCandidatesProvider: { [] }, hasAccessibilityPermission: { false })
        let app = AppDelegate(frozenScreenshotCapture: coordinator)
        app.screenshotShelfPreferences = ScreenshotShelfPreferences(store: ScreenshotShelfStore(directory: root),
                                                                     defaults: try XCTUnwrap(isolatedDefaults()))
        let blocked = [app.historyHotKeyManager, app.clipboardPinHotKeyManager, app.replacementHotKeyManager]
        var pins: [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.windowController is ScreenshotPinWindowController } }
        defer { coordinator.cancel(); app.screenshotEditors.forEach { $0.close() }; ScreenshotAuxiliaryWindows.closeAllPins() }
        XCTAssertEqual(blocked.map(app.canRunShortcut), [true, true, true])

        app.captureScreenshot()
        await waitForSelectionPanel()
        XCTAssertEqual(blocked.map(app.canRunShortcut), [false, false, false])

        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil })
        let view = try XCTUnwrap((panel as? ScreenshotEditorOverlayPanel)?.frozenSelectionView)
        for (type, point) in [(NSEvent.EventType.leftMouseDown, CGPoint(x: 200, y: 200)),
                              (.leftMouseDragged, CGPoint(x: 500, y: 400)), (.leftMouseUp, CGPoint(x: 500, y: 400))] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        for _ in 0..<100 where app.screenshotEditors.isEmpty { await Task.yield() }
        let editor = try XCTUnwrap(app.screenshotEditors.first)
        XCTAssertEqual(blocked.map(app.canRunShortcut), [false, false, false])

        editor.onPin?(NSImage(cgImage: capture.frames[0].image, size: CGSize(width: 300, height: 200)), nil)
        editor.close()
        XCTAssertEqual(blocked.map(app.canRunShortcut), [true, true, true])

        let pinned = try XCTUnwrap(pins.last?.windowController as? ScreenshotPinWindowController)
        pinned.onAnnotate?(pinned.currentImage)
        XCTAssertTrue(app.screenshotEditors.last?.window?.isVisible == true)
        XCTAssertEqual(blocked.map(app.canRunShortcut), [false, false, false], "编辑钉图时同样不响应")
    }

    func testEdgeWatcherLeavesThePointerAloneDuringCaptureAndReturnsAfterward() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let screen = try XCTUnwrap(NSScreen.main)
        let capture = FrozenCaptureFixture()
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen.frame, image: try image(width: 200, height: 160))]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()), windowCandidatesProvider: { [] }, hasAccessibilityPermission: { false })
        let app = AppDelegate(frozenScreenshotCapture: coordinator)
        app.screenshotShelfPreferences = ScreenshotShelfPreferences(store: ScreenshotShelfStore(directory: root),
                                                                     defaults: try XCTUnwrap(isolatedDefaults()))
        app.startScreenshotShelf()
        let watcher = app.screenshotShelfEdgeWatcher
        defer { coordinator.cancel(); watcher.stop() }
        XCTAssertTrue(watcher.isMonitoring, "The top edge is watched by default.")

        app.captureScreenshot()
        XCTAssertTrue(coordinator.isCapturing)
        XCTAssertFalse(watcher.isMonitoring, "Pointer monitors make the frozen capture's tracking stutter.")
        watcher.resumeIfIdle()
        XCTAssertFalse(watcher.isMonitoring, "Monitors stay away while the capture runs.")

        await waitForSelectionPanel()
        coordinator.cancel()
        XCTAssertFalse(coordinator.isCapturing)
        watcher.resumeIfIdle()
        XCTAssertTrue(watcher.isMonitoring, "Edge opening returns once the capture ends.")
    }

    func testCancellingVisibleSelectionDetachesFrozenPixelsFromItsWindow() async throws {
        _ = NSApplication.shared
        let capture = FrozenCaptureFixture()
        let screen = try XCTUnwrap(NSScreen.main).frame
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen, image: try image(width: 200, height: 160))]
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, windowCandidatesProvider: { [] },
            hasAccessibilityPermission: { false })
        coordinator.start { _ in }
        await waitForSelectionPanel()
        let panel = try XCTUnwrap(NSApp.windows.first { ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil && $0.isVisible })
        coordinator.cancel()
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView, "A closed capture window must relinquish the frozen image even while AppKit retains the window.")
    }

    func testSelectionKeyboardAndRightClickCompleteTheExpectedActions() async throws {
        _ = NSApplication.shared
        let capture = FrozenCaptureFixture()
        let screen = try XCTUnwrap(NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }).frame
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen, image: try image(width: 200, height: 160))]
        let previousArea = CGRect(x: 30, y: 40, width: 120, height: 80)
        let defaults = try XCTUnwrap(isolatedDefaults())
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, defaults: defaults,
            windowCandidatesProvider: { [] }, hasAccessibilityPermission: { false })
        coordinator.rememberArea(previousArea.offsetBy(dx: screen.minX, dy: screen.minY), on: screen)
        defer { coordinator.cancel() }

        for (key, expectedArea) in [(UInt16(53), nil), (3, CGRect(origin: .zero, size: screen.size)), (15, previousArea), (nil, nil)] {
            var received: Result<NSImage, ScreenshotTranslationError>?
            var localSelection: CGRect?
            coordinator.start {
                received = $0
                localSelection = coordinator.lastSelectionContext?.localSelection
            }
            await waitForSelectionPanel()
            let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? ScreenshotEditorOverlayPanel }.first {
                $0.frozenSelectionView != nil && $0.isVisible
            })
            let selection = try XCTUnwrap(panel.frozenSelectionView)
            if let key {
                XCTAssertTrue(panel.firstResponder === selection)
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 1, windowNumber: panel.windowNumber, context: nil, characters: "",
                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
                panel.sendEvent(event)
            } else {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                    timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                selection.rightMouseDown(with: event)
            }
            let result = try XCTUnwrap(received)
            if let expectedArea {
                XCTAssertEqual(try result.get().size, expectedArea.size)
                XCTAssertEqual(localSelection, expectedArea)
            } else {
                guard case .failure(.cancelled) = result else { return XCTFail("The selection should be cancelled.") }
                XCTAssertNil(localSelection)
            }
            XCTAssertFalse(panel.isVisible)
            XCTAssertNil(panel.contentView)
        }
    }

    func testDraggingIntoEditorReusesVisibleCaptureWindowAndPreservesOutputPixels() async throws {
        _ = NSApplication.shared
        let capture = FrozenCaptureFixture()
        let screen = try XCTUnwrap(NSScreen.main).frame
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen, image: try image(width: Int(screen.width * 2), height: Int(screen.height * 2)))]
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, windowCandidatesProvider: { [] },
            hasAccessibilityPermission: { false })
        var editor: ScreenshotEditorWindowController?
        coordinator.start { result in
            guard case .success(let image) = result, let context = coordinator.lastSelectionContext else { return }
            let controller = ScreenshotEditorWindowController(
                image: image, context: .selection(context), preferences: ScreenshotToolPreferences(),
                overlayPanel: coordinator.takeEditorPanel())
            editor = controller
            controller.showWindow(nil)
        }
        defer { editor?.close(); coordinator.cancel() }
        await waitForSelectionPanel()
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? ScreenshotEditorOverlayPanel }.first {
            $0.frozenSelectionView != nil && $0.isVisible
        })
        let windowNumber = panel.windowNumber
        let backdrop = try XCTUnwrap(panel.contentView)
        let selection = try XCTUnwrap(panel.frozenSelectionView)
        if panel.isKeyWindow { XCTAssertTrue(panel.firstResponder === selection) }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        selection.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 100, y: 100)))
        selection.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 260, y: 220)))
        selection.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 260, y: 220)))

        let editorWindow = try XCTUnwrap(editor?.window)
        XCTAssertTrue(editorWindow === panel)
        XCTAssertTrue(editorWindow.contentView === backdrop)
        XCTAssertEqual(editorWindow.windowNumber, windowNumber)
        XCTAssertTrue(editorWindow.isVisible)
        XCTAssertFalse(coordinator.isCapturing)
        XCTAssertNil(coordinator.takeEditorPanel())
        let overlay = try XCTUnwrap(panel.frozenBackdrop?.interaction as? ScreenshotEditorSelectionOverlay)
        let output = try XCTUnwrap(ScreenshotSaving.cgImage(overlay.canvas.renderedImage()))
        XCTAssertEqual(output.width, 320)
        XCTAssertEqual(output.height, 240)
        editor?.close()
        XCTAssertNil(panel.contentView)
    }

    func testFrozenShadeRevealsOverlapsAndPreservesRoundedCorners() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let first = CGRect(x: 20, y: 20, width: 100, height: 100)
        let second = CGRect(x: 80, y: 80, width: 100, height: 100)
        let shade = FrozenCaptureMask.shadePath(in: bounds, revealing: [first, second], cornerRadii: CGSize(width: 15, height: 15))
        XCTAssertTrue(shade.contains(CGPoint(x: 15, y: 15), using: .evenOdd))
        XCTAssertTrue(shade.contains(CGPoint(x: 21, y: 21), using: .evenOdd))
        XCTAssertFalse(shade.contains(CGPoint(x: 50, y: 50), using: .evenOdd))
        XCTAssertFalse(shade.contains(CGPoint(x: 95, y: 95), using: .evenOdd))
        XCTAssertFalse(shade.contains(CGPoint(x: 160, y: 160), using: .evenOdd))
    }

    func testFullScreenHandsFrozenContextToEditorWithoutKeepingItInCoordinator() async throws {
        let capture = FrozenCaptureFixture()
        let pixels = try image(width: 200, height: 160)
        capture.frames = [FrozenScreenshotFrame(screenFrame: CGRect(x: -200, y: 100, width: 100, height: 80), image: pixels)]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true }, defaults: try XCTUnwrap(isolatedDefaults()))
        var output: NSImage?
        var handedOffContext: FrozenSelectionContext?
        let completed = expectation(description: "全屏截图已交付")
        coordinator.captureFullScreen {
            if case .success(let image) = $0 { output = image }
            handedOffContext = coordinator.lastSelectionContext
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(output?.size, CGSize(width: 100, height: 80))
        XCTAssertNil(coordinator.lastSelectionContext, "交给编辑器后，协调器不应继续持有整屏图")
        let context = try XCTUnwrap(handedOffContext)
        XCTAssertEqual(context.screenFrame, capture.frames[0].screenFrame)
        XCTAssertEqual(context.localSelection, CGRect(x: 0, y: 0, width: 100, height: 80))
        XCTAssertEqual(context.image.width, 200)
        let recrop = try XCTUnwrap(context.croppedImage(in: CGRect(x: 10, y: 20, width: 30, height: 40)))
        XCTAssertEqual(recrop.size, CGSize(width: 30, height: 40))
        XCTAssertEqual(capture.calls, 1, "改变选区仍从原冻结图裁剪，不重新访问屏幕")
    }

    func testTextSelectionGuidesShowRestoreHintAndKeepEditableSelectionHandoff() async throws {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(isolatedDefaults())
        defaults.set(true, forKey: ScreenshotCapturePreferences.crosshairKey)
        defaults.set(true, forKey: ScreenshotCapturePreferences.magnifierKey)
        defaults.set(false, forKey: "screenshotCapture.hints.v1")
        let capture = FrozenCaptureFixture()
        let screen = CGRect(x: 0, y: 0, width: 300, height: 200)
        capture.frames = [.init(screenFrame: screen, image: try image(width: 600, height: 400))]
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, defaults: defaults, windowCandidatesProvider: { [] }
        )
        defer { coordinator.cancel() }
        var context: FrozenSelectionContext?
        coordinator.start(usesTextSelectionGuides: true) { result in
            if case .success = result { context = coordinator.lastSelectionContext }
        }
        await waitForSelectionPanel()
        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil })
        let view = try XCTUnwrap((panel as? ScreenshotEditorOverlayPanel)?.frozenSelectionView)
        let guides = try XCTUnwrap(view.subviews.compactMap { $0 as? FrozenCaptureGuidesView }.first)
        let magnifier = try XCTUnwrap(view.subviews.compactMap { $0 as? FrozenMagnifierView }.first)
        func mouse(_ kind: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let start = CGPoint(x: 45, y: 42)
        let end = CGPoint(x: 160, y: 97)
        view.mouseMoved(with: try mouse(.mouseMoved, at: start))
        guides.updatePointer(nil)
        XCTAssertTrue(guides.isHintVisible)
        XCTAssertEqual(guides.hintTitle, L10n.text("selectionShortcuts"))
        XCTAssertEqual(guides.shortcuts.map(\.0), ["R"])
        XCTAssertEqual(guides.shortcuts.first?.1, L10n.text("capture.previousArea"))
        XCTAssertFalse(guides.showsCrosshair)
        XCTAssertTrue(magnifier.isHidden)
        view.mouseDown(with: try mouse(.leftMouseDown, at: start))
        view.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
        XCTAssertTrue(magnifier.isHidden)
        view.mouseUp(with: try mouse(.leftMouseUp, at: end))
        XCTAssertEqual(context?.localSelection, CGRect(x: 45, y: 42, width: 115, height: 55))
        XCTAssertNil(coordinator.lastSelectionContext)
    }

    func testEachSelectionUsesCurrentAccessibilityPermissionDespiteLegacyPreferences() async throws {
        _ = NSApplication.shared
        let suite = "SelectionAccess.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = FrozenCaptureFixture()
        capture.frames = [.init(screenFrame: CGRect(x: 0, y: 0, width: 100, height: 80), image: try image(width: 100, height: 80))]
        var granted = false
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, defaults: defaults, windowCandidatesProvider: { [] },
            hasAccessibilityPermission: { granted }
        )
        defer { coordinator.cancel() }
        let cases: [(FrozenCapturePurpose, Bool)] = [
            (.screenshot, false), (.screenshot, true), (.scroll, false), (.record, false), (.translation, false), (.ocr, false)
        ]
        for permission in [false, true] {
            granted = permission
            for key in ["screenshotSmartSelection.v1", "record.smartSelection.v1", "imageTranslation.smartSelection.v1",
                        "translation.smartSelection.v1", "ocr.smartSelection.v1"] {
                defaults.set(!permission, forKey: key)
            }
            for (purpose, imageTranslation) in cases {
                coordinator.start(purpose: purpose, usesTextSelectionGuides: imageTranslation) { _ in }
                await waitForSelectionPanel()
                let panel = NSApp.windows.first { $0.isVisible && ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil }
                let view = try XCTUnwrap((panel as? ScreenshotEditorOverlayPanel)?.frozenSelectionView)
                XCTAssertEqual(view.smartSelectionEnabled, permission)
                coordinator.cancel()
            }
        }
    }

    func testOCRPreviousAreaDoesNotKeepFullScreenPixels() async throws {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(isolatedDefaults())
        let region = CGRect(x: 10, y: 20, width: 30, height: 15)
        defaults.set(NSStringFromRect(region), forKey: FrozenCapturePurpose.ocr.previousAreaKey)
        let capture = FrozenCaptureFixture()
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, defaults: defaults, windowCandidatesProvider: { [] },
            hasAccessibilityPermission: { false }
        )
        defer { coordinator.cancel() }
        weak var source: CGImage?
        var result: NSImage?
        var handedOffContext: FrozenSelectionContext?
        try autoreleasepool {
            let frozenImage = try image(width: 200, height: 160)
            source = frozenImage
            capture.frames = [.init(screenFrame: CGRect(x: 0, y: 0, width: 100, height: 80), image: frozenImage)]
        }
        coordinator.start(purpose: .ocr) { captureResult in
            if case .success(let image) = captureResult { result = image }
            handedOffContext = coordinator.lastSelectionContext
        }
        await waitForSelectionPanel()
        try autoreleasepool {
            let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil })
            let view = try XCTUnwrap((panel as? ScreenshotEditorOverlayPanel)?.frozenSelectionView)
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "r",
                charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)))
            capture.frames.removeAll()
        }
        XCTAssertNil(handedOffContext)
        XCTAssertNil(coordinator.lastSelectionContext)
        XCTAssertNil(source, "OCR 结果仍在内存时，原冻结画面应该已经释放")
        XCTAssertEqual(result?.size, region.size)
        let crop = try XCTUnwrap(result?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(crop.width, 60)
        XCTAssertEqual(crop.height, 30)
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: crop).colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(color.redComponent, 1, accuracy: 0.01)
        XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.01)
    }
    private func waitForSelectionPanel() async {
        for _ in 0..<100 {
            let visible = autoreleasepool {
                NSApp.windows.contains { $0.isVisible && ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil }
            }
            if visible { return }
            await Task.yield()
        }
    }

    func testCopyColorLeavesCaptureOnlyAfterSuccessfulClipboardWrite() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        for succeeds in [false, true] {
            var copied: String?, completions = 0
            let view = FrozenSelectionView(frame: CGRect(x: 0, y: 0, width: 200, height: 160), image: try image(width: 200, height: 160), screenFrame: CGRect(x: 0, y: 0, width: 200, height: 160), candidates: [], fullScreen: {}, previousArea: {}, writeColor: { copied = $0; return succeeds }) { rect, candidate in
                XCTAssertNil(rect); XCTAssertNil(candidate); completions += 1
            }
            view.refreshHover(at: CGPoint(x: 60, y: 60))
            view.keyDown(with: event)
            XCTAssertEqual(copied, "FFFFFF")
            XCTAssertEqual(completions, succeeds ? 1 : 0)
        }
    }

    func testColorReadoutPreservesHexRounding() {
        XCTAssertEqual(FrozenMagnifierLabels.hex(red: 0, green: 0, blue: 0), "000000")
        XCTAssertEqual(FrozenMagnifierLabels.hex(red: 1, green: 1, blue: 1), "FFFFFF")
        XCTAssertEqual(FrozenMagnifierLabels.hex(red: 0, green: 0, blue: 128.0 / 255), "000080")
        XCTAssertEqual(FrozenMagnifierLabels.hex(red: 0.5, green: 0.5, blue: 0.5), "808080")
    }

    private func magnifierFixture() throws -> (FrozenSelectionView, FrozenMagnifierView) {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(isolatedDefaults())
        defaults.set(true, forKey: ScreenshotCapturePreferences.magnifierKey)
        let screen = CGRect(x: -600, y: 100, width: 600, height: 500)
        let view = FrozenSelectionView(frame: CGRect(origin: .zero, size: screen.size),
            image: try image(width: 600, height: 500), screenFrame: screen, candidates: [],
            capturePreferences: ScreenshotCapturePreferences(defaults: defaults),
            fullScreen: {}, previousArea: {}) { _, _ in }
        return (view, try XCTUnwrap(view.subviews.compactMap { $0 as? FrozenMagnifierView }.first))
    }

    private func magnifierMouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testMagnifierClearsPointerAtEdgesAndCornersWithoutFlippingBackUntilExit() throws {
        let (view, lens) = try magnifierFixture()
        let gap = Design.ScreenshotMagnifier.distance
        for x: CGFloat in [1, 300, 599] {
            for y: CGFloat in [1, 250, 499] {
                let point = CGPoint(x: x, y: y)
                view.refreshHover(at: point)
                XCTAssertTrue(view.bounds.contains(lens.frame))
                XCTAssertTrue(lens.frame.maxX <= x - gap || lens.frame.minX >= x + gap, "\(point)")
                XCTAssertTrue(lens.frame.maxY <= y - gap || lens.frame.minY >= y + gap, "\(point)")
            }
        }
        for x: CGFloat in [129.5, 130, 130.5] {
            view.refreshHover(at: CGPoint(x: x, y: 250))
            XCTAssertGreaterThanOrEqual(lens.frame.minX, x + gap)
        }
        view.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        view.refreshHover(at: CGPoint(x: 300, y: 250))
        XCTAssertLessThan(lens.frame.maxX, 300)
        XCTAssertGreaterThan(lens.frame.minY, 250)
    }

    func testMagnifierClampsOnlyTheUndersizedAxis() throws {
        let lens = FrozenMagnifierView()
        let screen = CGRect(x: 0, y: 0, width: 180, height: 500)
        lens.update(image: try image(width: 180, height: 500), point: CGPoint(x: 90, y: 499), screenSize: screen.size)
        XCTAssertTrue(screen.contains(lens.frame))
        XCTAssertLessThanOrEqual(lens.frame.maxY, 499 - Design.ScreenshotMagnifier.distance)
    }

    func testMagnifierFollowsDragFromScreenCornerAndRemainsVisibleAtOppositeCorner() throws {
        let (view, lens) = try magnifierFixture()
        view.mouseDown(with: try magnifierMouse(.leftMouseDown, 1, 499))
        view.mouseDragged(with: try magnifierMouse(.leftMouseDragged, 300, 250))
        XCTAssertFalse(lens.frame.intersects(view.selection))
        XCTAssertGreaterThan(lens.frame.minX, 300)
        XCTAssertLessThan(lens.frame.maxY, 250)
        view.mouseDragged(with: try magnifierMouse(.leftMouseDragged, 599, 1))
        XCTAssertFalse(lens.isHidden)
        XCTAssertTrue(view.bounds.contains(lens.frame))
        XCTAssertLessThan(lens.frame.maxX, 599)
        XCTAssertGreaterThan(lens.frame.minY, 1)
    }

    func testMagnifierStaysOutsideDragAfterReversing() throws {
        let (view, lens) = try magnifierFixture()
        view.refreshHover(at: CGPoint(x: 1, y: 499))
        view.mouseDown(with: try magnifierMouse(.leftMouseDown, 180, 320))
        for (x, y): (CGFloat, CGFloat) in [(360, 220), (180, 220), (179, 220)] {
            view.mouseDragged(with: try magnifierMouse(.leftMouseDragged, x, y))
            XCTAssertFalse(lens.frame.intersects(view.selection))
            XCTAssertGreaterThan(lens.frame.minX, x)
            XCTAssertLessThan(lens.frame.maxY, y)
        }
        view.mouseDragged(with: try magnifierMouse(.leftMouseDragged, 140, 460))
        XCTAssertFalse(lens.frame.intersects(view.selection))
        XCTAssertLessThan(lens.frame.maxX, 140)
    }

    func testMagnifierRepositionsForStationaryShiftAndMinimizesUnavoidableOverlap() throws {
        let (view, lens) = try magnifierFixture()
        func changeFlags(_ flags: NSEvent.ModifierFlags) throws {
            view.flagsChanged(with: try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                modifierFlags: flags, timestamp: 1, windowNumber: 0, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)))
        }
        view.mouseDown(with: try magnifierMouse(.leftMouseDown, 200, 100))
        view.mouseDragged(with: try magnifierMouse(.leftMouseDragged, 550, 150))
        XCTAssertFalse(lens.frame.intersects(view.selection))
        XCTAssertGreaterThan(lens.frame.minY, 150)
        try changeFlags(.shift)
        // Only the two left positions fit. The lower one covers 40pt of the square instead of 120pt.
        XCTAssertEqual(lens.frame.intersection(view.selection).height, 40)
        XCTAssertFalse(lens.isHidden)
        XCTAssertTrue(view.bounds.contains(lens.frame))
        XCTAssertLessThan(lens.frame.maxX, 550)
        try changeFlags([])
        XCTAssertFalse(lens.frame.intersects(view.selection))
    }

    func testMagnifierReadoutUsesFrozenSourceAndTopOriginCoordinates() throws {
        let magnifier = FrozenMagnifierView()
        magnifier.update(image: try image(width: 200, height: 160), point: CGPoint(x: 20, y: 30), screenSize: CGSize(width: 100, height: 80))
        XCTAssertFalse(magnifier.isHidden)
        XCTAssertEqual(magnifier.coordinateText, "20,50")
        XCTAssertEqual(magnifier.hexColor, "FFFFFF")
        // Both original labels and pixel crop use current-screen local coordinates, not global desktop coordinates.
        XCTAssertEqual(FrozenMagnifierLabels.coordinate(CGPoint(x: 20.4, y: 30.4), screenHeight: 80), "20,50")
    }

    func testMagnifierReadsExactPhysicalPixelAtAllEdgesAndCenterAtOneAndTwoX() throws {
        for scale in [1, 2] {
            let width = 100 * scale, height = 80 * scale
            var bytes = [UInt8]()
            for y in 0..<height { for x in 0..<width { bytes += [UInt8(x), UInt8(y), 0, 255] } }
            let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
            let source = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let magnifier = FrozenMagnifierView()
            for (x, y) in [(0, height / 2), (width - 1, height / 2), (width / 2, 0), (width / 2, height - 1), (width / 2, height / 2)] {
                // y is a bottom-origin physical pixel row in AppKit; source image data is top-origin.
                magnifier.update(image: source, point: CGPoint(x: CGFloat(x) / CGFloat(scale), y: CGFloat(y) / CGFloat(scale)), screenSize: CGSize(width: 100, height: 80))
                let color = try XCTUnwrap(magnifier.sampledColor?.usingColorSpace(.deviceRGB))
                XCTAssertEqual(Int((color.redComponent * 255).rounded()), x, "\(scale)x x=\(x), y=\(y)")
                XCTAssertEqual(Int((color.greenComponent * 255).rounded()), height - 1 - y, "\(scale)x x=\(x), y=\(y)")
                let expected = FrozenMagnifierLabels.hex(red: CGFloat(x) / 255, green: CGFloat(height - 1 - y) / 255, blue: 0)
                XCTAssertEqual(magnifier.hexColor, expected)
            }
        }
    }

    func testFrozenSelectionClipsToScreenAndRejectsEmptyRectangle() throws {
        let frame = FrozenScreenshotFrame(screenFrame: CGRect(x: 0, y: 0, width: 100, height: 80),
                                          image: try image(width: 200, height: 160))
        XCTAssertNil(frame.croppedImage(in: .zero))
        XCTAssertNil(frame.croppedImage(in: CGRect(x: 200, y: 0, width: 10, height: 10)))
        let cropped = try XCTUnwrap(frame.croppedImage(in: CGRect(x: -5, y: -5, width: 20, height: 20)))
        XCTAssertEqual(cropped.size, CGSize(width: 15, height: 15))
    }
    func testFrozenCropFlipsAppKitYToTopOriginPixelRows() throws {
        let bytes: [UInt8] = [255, 0, 0, 255, 255, 0, 0, 255,
                              0, 0, 255, 255, 0, 0, 255, 255]
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let frame = FrozenScreenshotFrame(screenFrame: CGRect(x: 0, y: 0, width: 2, height: 2), image: image)
        let top = try XCTUnwrap(frame.croppedImage(in: CGRect(x: 0, y: 1, width: 2, height: 1)))
        let topImage = try XCTUnwrap(top.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let data = try XCTUnwrap(topImage.dataProvider?.data) as Data
        XCTAssertEqual(Array(data.prefix(4)), [255, 0, 0, 255])
    }
    func testWindowHoverRetainsAppWindowOrderAndExcludesFullScreenDock() {
        func item(_ id: Int, _ layer: Int, _ y: Int) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowLayer as String: layer,
             kCGWindowBounds as String: ["X": NSNumber(value: -100), "Y": NSNumber(value: y),
                                        "Width": NSNumber(value: 100), "Height": NSNumber(value: 50)]]
        }
        let candidates = FrozenWindowCandidate.candidates(from: [item(1, -1, 10), item(2, 0, 20), item(3, 3, 30), item(4, Int(CGWindowLevelForKey(.dockWindow)), 0), item(5, 1000, 40)], primaryScreenTop: 800)
        XCTAssertEqual(candidates.map(\.id), [2, 3])
        XCTAssertEqual(candidates[0].frame, CGRect(x: -100, y: 730, width: 100, height: 50))
    }
    func testPreviousAreaMovesOriginWithoutChangingSize() {
        XCTAssertEqual(FrozenScreenshotCaptureCoordinator.previousArea(CGRect(x: 80, y: 65, width: 30, height: 25), fitting: CGSize(width: 100, height: 80)), CGRect(x: 70, y: 55, width: 30, height: 25))
    }
    func testPreviousAreaLargerThanTheDisplayIsClippedToIt() {
        XCTAssertEqual(FrozenScreenshotCaptureCoordinator.previousArea(CGRect(x: 10, y: 5, width: 300, height: 50), fitting: CGSize(width: 100, height: 80)), CGRect(x: 0, y: 5, width: 100, height: 50))
        XCTAssertEqual(FrozenScreenshotCaptureCoordinator.previousArea(CGRect(x: 20, y: 30, width: 60, height: 200), fitting: CGSize(width: 100, height: 80)), CGRect(x: 20, y: 0, width: 60, height: 80))
    }
    func testKeyboardCommandsFollowThePointerToAnotherDisplay() async throws {
        _ = NSApplication.shared
        let capture = FrozenCaptureFixture()
        let start = try XCTUnwrap(NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main).frame
        let other = CGRect(x: start.maxX + 10_000, y: start.minY, width: 300, height: 200)
        capture.frames = [FrozenScreenshotFrame(screenFrame: start, image: try image(width: 200, height: 160)),
                          FrozenScreenshotFrame(screenFrame: other, image: try image(width: 300, height: 200))]
        let defaults = try XCTUnwrap(isolatedDefaults())
        let coordinator = FrozenScreenshotCaptureCoordinator(
            capture: capture, hasPermission: { true }, defaults: defaults,
            windowCandidatesProvider: { [] }, hasAccessibilityPermission: { false })
        defer { coordinator.cancel() }
        var received: Result<NSImage, ScreenshotTranslationError>?
        coordinator.start { received = $0 }
        await waitForSelectionPanel()
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? ScreenshotEditorOverlayPanel }.first {
            $0.frame == other && $0.frozenSelectionView != nil && $0.isVisible
        })
        let selection = try XCTUnwrap(panel.frozenSelectionView)
        selection.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 150, y: 100),
            modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.firstResponder === selection)
        let fullScreen = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
            windowNumber: panel.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        try XCTUnwrap(NSApp.keyWindow).sendEvent(fullScreen)
        XCTAssertEqual(try XCTUnwrap(received).get().size, other.size)
    }
    func testReleasingCommandAfterCrossingDisplaysStillFinishesWindowSelection() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 100, height: 80)
        let panel = ScreenshotEditorOverlayPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let frozen = try image(width: 100, height: 80)
        let backdrop = FrozenScreenshotBackdrop(frame: frame, image: frozen)
        panel.contentView = backdrop
        var releases = 0
        let selection = FrozenSelectionView(frame: frame, image: frozen, screenFrame: frame, candidates: [],
            fullScreen: {}, previousArea: {}, toggleWindow: { _ in }, finishWindows: { releases += 1 }) { _, _ in }
        backdrop.install(selection)
        panel.orderFrontRegardless()
        selection.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 50, y: 40),
            modifierFlags: [.command], timestamp: 1, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        XCTAssertTrue(panel.isKeyWindow)
        selection.flagsChanged(with: try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 2,
            windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)))
        XCTAssertEqual(releases, 1)
    }
    func testPreviousAreaIsPersistedOnlyByExplicitSuccessfulExport() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: FrozenCaptureFixture(), hasPermission: { true }, defaults: defaults)
        XCTAssertFalse(coordinator.hasPreviousArea)
        coordinator.rememberArea(CGRect(x: -180, y: 120, width: 30, height: 40), on: CGRect(x: -200, y: 100, width: 100, height: 80))
        XCTAssertEqual(NSRectFromString(try XCTUnwrap(defaults.string(forKey: "screenshotPreviousArea.v1"))), CGRect(x: 20, y: 20, width: 30, height: 40))
        XCTAssertTrue(coordinator.hasPreviousArea)
    }
    func testPermissionDeniedNeverCallsCaptureOrShowsPanel() {
        let capture = FrozenCaptureFixture()
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { false })
        var result: ScreenshotTranslationError?
        coordinator.start { if case .failure(let error) = $0 { result = error } }
        XCTAssertEqual(result, .permissionDenied)
        XCTAssertEqual(capture.calls, 0)
    }
    func testCaptureFailureFinishesOnceAndCancelDoesNotRepeatCompletion() async {
        let capture = FrozenCaptureFixture(); capture.fails = true
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true })
        var calls = 0
        let failed = expectation(description: "取图错误已交付")
        coordinator.start {
            calls += 1
            if case .failure(let error) = $0 { XCTAssertEqual(error, .captureFailed) }
            else { XCTFail("捕获失败不能产出图片") }
            failed.fulfill()
        }
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertFalse(coordinator.isCapturing)
        coordinator.cancel()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(capture.calls, 1)
    }
    func testCancelDuringFreezeDiscardsLateImage() async throws {
        let capture = SuspendedFrozenCapture()
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true })
        defer { coordinator.cancel(); capture.finishOutstandingRequests() }
        let started = expectation(description: "取图已开始")
        let returned = expectation(description: "取消后的后端已返回")
        capture.onRequest = { _ in started.fulfill() }
        capture.onReturn = { _, cancelled in
            XCTAssertTrue(cancelled)
            returned.fulfill()
        }
        var errors: [ScreenshotTranslationError] = []
        coordinator.captureFullScreen { result in
            if case .failure(let error) = result { errors.append(error) }
            else { XCTFail("取消后不得交付图片") }
        }
        XCTAssertTrue(coordinator.isCapturing)
        await fulfillment(of: [started], timeout: 2)
        coordinator.cancel()
        XCTAssertFalse(coordinator.isCapturing)
        XCTAssertEqual(errors, [.cancelled])
        capture.complete(1, with: [.init(screenFrame: CGRect(x: 0, y: 0, width: 30, height: 20),
                                        image: try image(width: 60, height: 40))])
        await fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(errors, [.cancelled])
        XCTAssertNil(coordinator.lastSelectionContext)
        XCTAssertNil(coordinator.lastCaptureRect)
    }

    func testSecondCaptureOwnsResultWhenFirstBackendReturnsLate() async throws {
        let capture = SuspendedFrozenCapture()
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true })
        defer { coordinator.cancel(); capture.finishOutstandingRequests() }
        let first = expectation(description: "首次取图已开始")
        let second = expectation(description: "第二次取图已开始")
        let delivered = expectation(description: "新会话已交付")
        let returned = expectation(description: "旧后端晚于新会话返回")
        capture.onRequest = { request in
            (request == 1 ? first : second).fulfill()
        }
        capture.onReturn = { request, cancelled in
            if request == 1 {
                XCTAssertTrue(cancelled)
                returned.fulfill()
            }
        }
        var errors: [ScreenshotTranslationError] = []
        coordinator.captureFullScreen { result in
            if case .failure(let error) = result { errors.append(error) }
            else { XCTFail("旧会话不得交付图片") }
        }
        await fulfillment(of: [first], timeout: 2)
        let currentRect = CGRect(x: -50, y: 10, width: 40, height: 30)
        coordinator.captureFullScreen { result in
            if case .success(let image) = result { XCTAssertEqual(image.size, currentRect.size) }
            else { XCTFail("新会话应成功交付") }
            delivered.fulfill()
        }
        await fulfillment(of: [second], timeout: 2)
        XCTAssertTrue(coordinator.isCapturing)
        XCTAssertEqual(errors, [.cancelled])
        capture.complete(2, with: [.init(screenFrame: currentRect, image: try image(width: 80, height: 60))])
        await fulfillment(of: [delivered], timeout: 2)
        capture.complete(1, with: [.init(screenFrame: CGRect(x: 0, y: 0, width: 30, height: 20),
                                        image: try image(width: 60, height: 40))])
        await fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(errors, [.cancelled])
        XCTAssertEqual(coordinator.lastCaptureRect, currentRect)
        XCTAssertFalse(coordinator.isCapturing)
    }

    func testSelectionTreatsPointerJitterAsClickAndStartsDragPastThreshold() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: 0, y: 0, width: 100, height: 80)
        let candidate = FrozenWindowCandidate(id: 1, frame: CGRect(x: 10, y: 10, width: 50, height: 50))
        let frozen = try image(width: 100, height: 80)
        let anchor = CGPoint(x: 20, y: 20)
        let jitter = CGPoint(x: 21, y: 21)
        let threshold = CGPoint(x: 24, y: 20)
        let beyond = CGPoint(x: 25, y: 26)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        for points in [[jitter], [jitter, threshold], [jitter, beyond], [jitter, beyond, jitter]] {
            var selectedRect: CGRect?
            var selectedWindow: FrozenWindowCandidate?
            let view = FrozenSelectionView(frame: screen, image: frozen, screenFrame: screen, candidates: [candidate],
                                           fullScreen: {}, previousArea: {}, toggleWindow: { _ in }, finishWindows: {}) {
                selectedRect = $0
                selectedWindow = $1
            }
            view.mouseDown(with: try event(.leftMouseDown, at: anchor))
            for point in points { view.mouseDragged(with: try event(.leftMouseDragged, at: point)) }
            let end = try XCTUnwrap(points.last)
            view.mouseUp(with: try event(.leftMouseUp, at: end))
            if points.contains(beyond) {
                XCTAssertNil(selectedWindow)
                XCTAssertEqual(selectedRect, CGRect(x: anchor.x, y: anchor.y, width: end.x - anchor.x, height: end.y - anchor.y))
            } else {
                XCTAssertNil(selectedRect)
                XCTAssertEqual(selectedWindow, candidate)
            }
        }
    }

    func testCommandClicksToggleWindowsAndOnlyReleaseFinishesSelection() throws {
        _ = NSApplication.shared
        let first = FrozenWindowCandidate(id: 1, frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let second = FrozenWindowCandidate(id: 2, frame: CGRect(x: 50, y: 10, width: 20, height: 20))
        var toggles: [CGWindowID] = [], completions = 0, releases = 0
        let view = FrozenSelectionView(frame: CGRect(x: 0, y: 0, width: 100, height: 80), image: try image(width: 200, height: 160), screenFrame: CGRect(x: 0, y: 0, width: 100, height: 80), candidates: [first, second], fullScreen: {}, previousArea: {}, toggleWindow: { toggles.append($0.id) }, finishWindows: { releases += 1 }) { _, _ in completions += 1 }
        func click(_ point: CGPoint) throws {
            view.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            view.mouseUp(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        }
        try click(CGPoint(x: 15, y: 15)); try click(CGPoint(x: 55, y: 15)); try click(CGPoint(x: 15, y: 15))
        XCTAssertEqual(toggles, [1, 2, 1]); XCTAssertEqual(completions, 0); XCTAssertEqual(releases, 0)
        view.flagsChanged(with: try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)))
        XCTAssertEqual(releases, 1)
    }

    func testMultiWindowToggleRetainsFrontOrderAndRejectsOtherScreen() {
        let front = FrozenWindowCandidate(id: 1, frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let rear = FrozenWindowCandidate(id: 2, frame: CGRect(x: 20, y: 20, width: 20, height: 20))
        let other = FrozenWindowCandidate(id: 3, frame: CGRect(x: 110, y: 10, width: 20, height: 20))
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        var selection = FrozenMultiWindowSelection()
        selection.toggle(rear, on: screen); selection.toggle(front, on: screen)
        selection.toggle(other, on: screen.offsetBy(dx: 100, dy: 0))
        XCTAssertEqual(selection.ordered(in: [front, rear, other]).map(\.id), [1, 2])
        selection.toggle(front, on: screen)
        XCTAssertEqual(selection.ids, [2])
        selection.toggle(rear, on: screen)
        XCTAssertNil(selection.screenFrame)
    }

    func testShiftSquareKeepsAnchorAllDirectionsAndScreenBoundary() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80), anchor = CGPoint(x: 40, y: 30)
        for point in [CGPoint(x: 70, y: 50), CGPoint(x: 10, y: 50), CGPoint(x: 10, y: 5), CGPoint(x: 70, y: 5), CGPoint(x: 140, y: 90)] {
            let rect = FrozenSquareSelection.rect(from: anchor, to: point, within: bounds, square: true)
            XCTAssertEqual(rect.width, rect.height)
            XCTAssertTrue(bounds.contains(rect))
            XCTAssertTrue(rect.minX == anchor.x || rect.maxX == anchor.x)
            XCTAssertTrue(rect.minY == anchor.y || rect.maxY == anchor.y)
        }
        XCTAssertEqual(FrozenSquareSelection.rect(from: anchor, to: CGPoint(x: 70, y: 50), within: bounds, square: false), CGRect(x: 40, y: 30, width: 30, height: 20))
    }

    private func solid(_ color: NSColor, size: NSSize) throws -> NSImage {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for y in 0..<bitmap.pixelsHigh { for x in 0..<bitmap.pixelsWide { bitmap.setColor(color, atX: x, y: y) } }
        let image = NSImage(size: size); image.addRepresentation(bitmap); return image
    }

    func testMultiWindowCompositionPreservesOrderTransparentGapsAndRetinaPixels() throws {
        let front = FrozenWindowCandidate(id: 1, frame: CGRect(x: -90, y: 30, width: 20, height: 20))
        let rear = FrozenWindowCandidate(id: 2, frame: CGRect(x: -80, y: 20, width: 20, height: 20))
        let output = try XCTUnwrap(FrozenMultiWindowComposition.image(candidates: [front, rear], images: [solid(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), size: front.frame.size), solid(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), size: rear.frame.size)], screenFrame: CGRect(x: -100, y: 0, width: 100, height: 80)))
        XCTAssertEqual(output.size, NSSize(width: 30, height: 30))
        let cg = try XCTUnwrap(output.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, 60); XCTAssertEqual(cg.height, 60)
        let bitmap = NSBitmapImageRep(cgImage: cg)
        let overlap = try XCTUnwrap(bitmap.colorAt(x: 30, y: 30)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(overlap.redComponent, 1, accuracy: 0.01)
        XCTAssertEqual(overlap.blueComponent, 0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 5, y: 55)).alphaComponent, 0, accuracy: 0.01, "未选窗口和桌面不应填入union空隙")
    }

    func testMultiWindowCompositionPreservesContentInEachWindow() throws {
        let front = FrozenWindowCandidate(id: 1, frame: CGRect(x: 220, y: 220, width: 440, height: 340))
        let rear = FrozenWindowCandidate(id: 2, frame: CGRect(x: 500, y: 330, width: 460, height: 320))
        let red = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
        let blue = NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)
        let images = try [solid(red, size: front.frame.size), solid(blue, size: rear.frame.size)]
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let context = try XCTUnwrap(FrozenMultiWindowComposition.selectionContext(
            candidates: [front, rear], images: images, screenFrame: screen))
        let output = try XCTUnwrap(context.croppedImage(in: context.localSelection))
        let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(output))
        let scale = CGFloat(bitmap.pixelsWide) / output.size.width
        for (window, sample) in [(front, red), (rear, blue)] {
            let x = (window.id == front.id ? window.frame.minX + 20 : window.frame.maxX - 20) - context.localSelection.minX
            let y = context.localSelection.maxY - window.frame.midY
            let pixel = try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(pixel.redComponent, sample.redComponent, accuracy: 0.03)
            XCTAssertEqual(pixel.blueComponent, sample.blueComponent, accuracy: 0.03)
            XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
        }
    }

    func testTransparentWindowCaptureUsesPixelsFromItsFrozenDesktopRegion() async throws {
        let screen = CGRect(x: -80, y: 12, width: 100, height: 80)
        let candidate = FrozenWindowCandidate(id: 1, frame: CGRect(x: -92, y: 65, width: 30, height: 20))
        let desktop = try XCTUnwrap(CGContext(data: nil, width: 200, height: 160, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        desktop.setFillColor(NSColor.blue.cgColor)
        desktop.fill(CGRect(x: 0, y: 0, width: 200, height: 160))
        desktop.setFillColor(NSColor.red.cgColor)
        desktop.fill(CGRect(x: 0, y: 100, width: 50, height: 60))
        let frame = FrozenScreenshotFrame(screenFrame: screen, image: try XCTUnwrap(desktop.makeImage()))
        let capture = FrozenCaptureFixture()
        capture.frames = [frame]
        let windows = IndependentWindowFixture()
        windows.image = try solid(NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 0), size: candidate.frame.size)
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()), windowCapture: windows)
        var result: Result<NSImage, ScreenshotTranslationError>?
        let completion = expectation(description: "Window capture completed")
        coordinator.captureWindows([candidate], on: screen) {
            result = $0
            XCTAssertEqual(coordinator.lastSelectionContext?.localSelection, CGRect(x: 0, y: 53, width: 18, height: 20))
            completion.fulfill()
        }
        await fulfillment(of: [completion], timeout: 2)
        let output = try XCTUnwrap(result).get()
        XCTAssertEqual(output.size, CGSize(width: 18, height: 20))
        let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(output))
        XCTAssertEqual(bitmap.pixelsWide, 36)
        XCTAssertEqual(bitmap.pixelsHigh, 40)
        let pixel = try XCTUnwrap(bitmap.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.01)
        XCTAssertEqual(pixel.redComponent, 1, accuracy: 0.01)
        XCTAssertEqual(pixel.blueComponent, 0, accuracy: 0.01)
    }

    func testVisiblePixelKeepsIndependentWindowPixelsAndTheirTransparency() async throws {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 80)
        let candidate = FrozenWindowCandidate(id: 1, frame: CGRect(x: 30, y: 20, width: 20, height: 20))
        let capture = FrozenCaptureFixture()
        capture.frames = [.init(screenFrame: screen, image: try image(width: 200, height: 160))]
        let window = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        window.setFillColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1 / 255).cgColor)
        window.fill(CGRect(x: 39, y: 0, width: 1, height: 1))
        let windows = IndependentWindowFixture()
        windows.image = NSImage(cgImage: try XCTUnwrap(window.makeImage()), size: candidate.frame.size)
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()), windowCapture: windows)
        var result: Result<NSImage, ScreenshotTranslationError>?
        let completion = expectation(description: "Window capture completed")
        coordinator.captureWindows([candidate], on: screen) {
            result = $0
            completion.fulfill()
        }
        await fulfillment(of: [completion], timeout: 2)
        let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(try XCTUnwrap(result).get()))
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 10, y: 10)).alphaComponent, 0)
        let visible = try XCTUnwrap(bitmap.colorAt(x: 39, y: 39))
        XCTAssertGreaterThan(visible.alphaComponent, 0)
        XCTAssertLessThan(visible.alphaComponent, 0.01)
    }

    func testScreenshotEntriesFreezeBeforeHidingEitherOCRWindowState() async throws {
        _ = NSApplication.shared
        let capture = SuspendedFrozenCapture()
        defer { capture.finishOutstandingRequests() }
        let defaults = try XCTUnwrap(isolatedDefaults())
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true }, defaults: defaults)
        let screen = CGRect(x: 0, y: 0, width: 100, height: 80)
        coordinator.rememberArea(CGRect(x: 20, y: 20, width: 40, height: 30), on: screen)
        let delegate = AppDelegate(frozenScreenshotCapture: coordinator)
        let entries: [(String, (AppDelegate) -> Void)] = [
            ("region", { $0.captureScreenshot() }), ("full screen", { $0.captureFullScreen() }),
            ("previous area", { $0.capturePreviousArea() }), ("image translation", { $0.captureImageTranslation() }),
            ("scroll", { $0.captureLongScreenshot() }), ("screenshot translation", { $0.screenshotTranslate() })
        ]
        for pinned in [false, true] {
            let ocr = ScreenshotOCRWindowController(defaults: nil, copy: { _ in true })
            defer { ocr.close() }
            if pinned { ocr.togglePin() }
            delegate.ocrWindowController = ocr
            for (label, start) in entries {
                ocr.showWindow(nil)
                let freeze = expectation(description: label)
                var request: Int?
                capture.onRequest = { index in
                    request = index
                    XCTAssertTrue(ocr.window?.isVisible == true, "\(label), pinned: \(pinned)")
                    freeze.fulfill()
                }
                start(delegate)
                await fulfillment(of: [freeze], timeout: 2)
                delegate.cancelScreenshotWork()
                if let request { capture.complete(request, with: []) }
            }
        }
    }

    func testStandaloneOCRHidesOnlyTheUnpinnedWindowBeforeFreeze() async throws {
        _ = NSApplication.shared
        let capture = SuspendedFrozenCapture()
        defer { capture.finishOutstandingRequests() }
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true },
            defaults: try XCTUnwrap(isolatedDefaults()))
        let delegate = AppDelegate(frozenScreenshotCapture: coordinator)
        for pinned in [false, true] {
            let ocr = ScreenshotOCRWindowController(defaults: nil, copy: { _ in true })
            defer { ocr.close() }
            if pinned { ocr.togglePin() }
            delegate.ocrWindowController = ocr
            ocr.showWindow(nil)
            let freeze = expectation(description: "Standalone OCR freezes the screen")
            capture.onRequest = { _ in
                XCTAssertEqual(ocr.window?.isVisible, pinned)
                freeze.fulfill()
            }
            delegate.captureOCR()
            await fulfillment(of: [freeze], timeout: 2)
            delegate.cancelScreenshotWork()
            capture.finishOutstandingRequests()
        }
    }

    func testFrozenSelectionTakingFocusHidesOnlyTheUnpinnedOCRWindow() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 100, height: 80)
        let panel = ScreenshotEditorOverlayPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let frozen = try image(width: 100, height: 80)
        let backdrop = FrozenScreenshotBackdrop(frame: frame, image: frozen)
        panel.contentView = backdrop
        let selection = FrozenSelectionView(frame: frame, image: frozen, screenFrame: frame, candidates: [],
            fullScreen: {}, previousArea: {}, toggleWindow: { _ in }, finishWindows: {}) { _, _ in }
        backdrop.install(selection)

        for pinned in [false, true] {
            let ocr = ScreenshotOCRWindowController(defaults: nil, copy: { _ in true })
            defer { ocr.close() }
            if pinned { ocr.togglePin() }
            ocr.showWindow(nil)
            XCTAssertTrue(ocr.window?.isVisible == true)
            // Deliver AppKit's focus event without depending on which application owns the desktop.
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
            XCTAssertEqual(ocr.window?.isVisible, pinned)
        }
    }

    func testMultiWindowCaptureFailureDoesNotDeliverPartialComposite() async throws {
        let fixture = IndependentWindowFixture()
        fixture.image = try solid(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), size: NSSize(width: 20, height: 20))
        fixture.failedID = 2
        let candidates = [FrozenWindowCandidate(id: 1, frame: CGRect(x: 0, y: 0, width: 20, height: 20)), FrozenWindowCandidate(id: 2, frame: CGRect(x: 30, y: 0, width: 20, height: 20))]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: FrozenCaptureFixture(), hasPermission: { true }, defaults: try XCTUnwrap(isolatedDefaults()), windowCapture: fixture)
        var completions = 0
        coordinator.captureWindows(candidates, on: CGRect(x: 0, y: 0, width: 100, height: 80)) { result in
            completions += 1
            if case .failure(let error) = result { XCTAssertEqual(error, .captureFailed) }
            else { XCTFail("单个窗口失效时不能交付不完整合成") }
        }
        for _ in 0..<100 where coordinator.isCapturing { await Task.yield() }
        XCTAssertEqual(fixture.ids, [1, 2]); XCTAssertEqual(completions, 1)
        coordinator.cancel(); XCTAssertEqual(completions, 1)
    }

    func testWindowCaptureKeepsFrozenMaskVisibleUntilEditorHandoff() async throws {
        _ = NSApplication.shared
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let candidate = FrozenWindowCandidate(id: 1, frame: CGRect(x: 100, y: 100, width: 300, height: 200))
        let capture = FrozenCaptureFixture()
        capture.frames = [FrozenScreenshotFrame(screenFrame: screen, image: try image(width: 800, height: 600))]
        let backend = IndependentWindowFixture()
        backend.held = true
        backend.image = NSImage(cgImage: try image(width: 300, height: 200), size: candidate.frame.size)
        let defaults = try XCTUnwrap(isolatedDefaults())
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: capture, hasPermission: { true }, defaults: defaults,
            windowCapture: backend, windowCandidatesProvider: { [candidate] }, hasAccessibilityPermission: { false })
        defer { coordinator.cancel() }
        var completions = 0
        var maskVisibleAtHandoff = false
        coordinator.start { result in
            completions += 1
            if case .success = result {
                maskVisibleAtHandoff = NSApp.windows.contains { ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil && $0.isVisible }
            }
        }
        await waitForSelectionPanel()
        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && ($0 as? ScreenshotEditorOverlayPanel)?.frozenSelectionView != nil })
        let view = try XCTUnwrap((panel as? ScreenshotEditorOverlayPanel)?.frozenSelectionView)
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 200, y: 200)))
        view.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 200, y: 200)))
        XCTAssertTrue(panel.isVisible, "选择窗口后不能先露出实时桌面")
        for _ in 0..<100 where backend.continuation == nil { await Task.yield() }
        XCTAssertNotNil(backend.continuation)
        XCTAssertTrue(panel.isVisible, "异步采集窗口期间须保留冻结蒙层")
        view.refreshHover(at: CGPoint(x: 700, y: 500))
        XCTAssertEqual(view.selection, candidate.frame, "等待期间不能把窗口高亮改成另一个选区")
        let fullScreen = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
            windowNumber: panel.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        view.keyDown(with: fullScreen)
        XCTAssertEqual(completions, 0, "等待期间不能被第二次取区抢先完成")
        backend.continuation?.resume(); backend.continuation = nil
        for _ in 0..<100 where coordinator.isCapturing { await Task.yield() }
        XCTAssertEqual(completions, 1)
        XCTAssertTrue(maskVisibleAtHandoff, "先交付编辑层，再关闭冻结蒙层")
        XCTAssertFalse(panel.isVisible)
    }

    func testMultiWindowAsyncCaptureUsesSelectedIDsAndCancellationDiscardsLateImages() async throws {
        let fixture = IndependentWindowFixture()
        fixture.image = try solid(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), size: NSSize(width: 20, height: 20))
        let candidates = [FrozenWindowCandidate(id: 1, frame: CGRect(x: 0, y: 0, width: 20, height: 20)), FrozenWindowCandidate(id: 2, frame: CGRect(x: 30, y: 0, width: 20, height: 20))]
        let coordinator = FrozenScreenshotCaptureCoordinator(capture: FrozenCaptureFixture(), hasPermission: { true }, defaults: try XCTUnwrap(isolatedDefaults()), windowCapture: fixture)
        var output: NSImage?
        var handedOffContext: FrozenSelectionContext?
        coordinator.captureWindows(candidates, on: CGRect(x: 0, y: 0, width: 100, height: 80)) {
            if case .success(let image) = $0 { output = image }
            handedOffContext = coordinator.lastSelectionContext
        }
        for _ in 0..<100 where coordinator.isCapturing { await Task.yield() }
        XCTAssertEqual(fixture.ids, [1, 2]); XCTAssertEqual(output?.size, NSSize(width: 50, height: 20))
        XCTAssertNil(coordinator.lastSelectionContext)
        let context = try XCTUnwrap(handedOffContext)
        XCTAssertTrue(context.isWindowComposition)
        XCTAssertEqual(context.localSelection, CGRect(x: 0, y: 0, width: 50, height: 20))
        let editor = ScreenshotEditorWindowController(image: try XCTUnwrap(output), context: .selection(context), preferences: ScreenshotToolPreferences())
        defer { editor.close() }
        XCTAssertEqual(editor.window?.frame.size, context.screenFrame.size)
        fixture.held = true
        var completions = 0
        coordinator.captureWindows(candidates, on: CGRect(x: 0, y: 0, width: 100, height: 80)) { result in
            completions += 1
            if case .success = result { XCTFail("取消后旧图不得交付") }
        }
        for _ in 0..<100 where fixture.continuation == nil { await Task.yield() }
        XCTAssertNotNil(fixture.continuation)
        coordinator.cancel()
        fixture.continuation?.resume(); fixture.continuation = nil
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(completions, 1)
        XCTAssertFalse(coordinator.isCapturing)
    }

}


@MainActor private final class IndependentWindowFixture: IndependentWindowCapturing {
    var image = NSImage()
    var ids: [CGWindowID] = []
    var held = false
    var failedID: CGWindowID?
    var continuation: CheckedContinuation<Void, Never>?
    func capture(_ candidate: FrozenWindowCandidate) async throws -> NSImage {
        ids.append(candidate.id)
        if candidate.id == failedID { throw ScreenshotTranslationError.captureFailed }
        if held { await withCheckedContinuation { continuation = $0 } }
        return image
    }
}

extension FrozenScreenshotCaptureTests {
    func testExplicitTranslationWindowCanBeSelectedWithoutAllowingDockOverlays() {
        func item(_ id: Int, layer: Int, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowLayer as String: layer,
             kCGWindowAlpha as String: alpha, kCGWindowBounds as String: ["X": 10, "Y": 10, "Width": 300, "Height": 200]]
        }
        let items = [item(1, layer: Int(NSWindow.Level.statusBar.rawValue)),
                     item(2, layer: Int(CGWindowLevelForKey(.dockWindow))), item(3, layer: 0),
                     item(4, layer: 0, alpha: 0), item(5, layer: Int(NSWindow.Level.statusBar.rawValue), alpha: 0)]
        let candidates = FrozenWindowCandidate.candidates(from: items, primaryScreenTop: 1000, includingWindowIDs: [1, 5])
        XCTAssertEqual(candidates.map(\.id), [1, 3])
    }

    func testEnlargingWindowCaptureDoesNotExportDesktopPreview() throws {
        let desktop = try image(width: 200, height: 200)
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let window = CGRect(x: 50, y: 50, width: 40, height: 40)
        let captured = try solid(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), size: window.size)
        let selection = try XCTUnwrap(FrozenMultiWindowComposition.selectionContext(
            candidates: [.init(id: 1, frame: window)], images: [captured], screenFrame: bounds, backgroundImage: desktop))
        let enlarged = try XCTUnwrap(selection.croppedImage(in: CGRect(x: 25, y: 25, width: 100, height: 100)))
        let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(enlarged))
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 1, y: 1)).alphaComponent, 0, accuracy: 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)).alphaComponent, 0.99)
    }

    func testShadePathClampsOversizedCornerRadiiPerRect() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let small = CGRect(x: 10, y: 10, width: 12, height: 12)
        let large = CGRect(x: 50, y: 50, width: 100, height: 80)
        let path = FrozenCaptureMask.shadePath(in: bounds, revealing: [small, large], cornerRadii: CGSize(width: 24, height: 24))
        XCTAssertFalse(path.contains(CGPoint(x: 16, y: 16), using: .evenOdd))
        XCTAssertFalse(path.contains(CGPoint(x: 100, y: 90), using: .evenOdd))
        XCTAssertTrue(path.contains(CGPoint(x: 2, y: 2), using: .evenOdd))
    }

    func testFrozenDisplayCaptureConfigurationPreservesNativeWindowShadows() {
        let configuration = SystemFrozenScreenshotCapture.makeConfiguration(width: 2560, height: 1440)
        XCTAssertFalse(configuration.ignoreShadowsDisplay)
        XCTAssertFalse(configuration.ignoreShadowsSingleWindow)
        XCTAssertFalse(configuration.showsCursor)
        XCTAssertFalse(configuration.capturesAudio)
        XCTAssertEqual(configuration.width, 2560)
        XCTAssertEqual(configuration.height, 1440)
    }
}
