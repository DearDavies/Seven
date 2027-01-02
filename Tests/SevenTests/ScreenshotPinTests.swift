import AppKit
import VisionKit
import XCTest
@testable import Seven

@MainActor private final class HeldPinImageAnalysis: OCRImageAnalyzing {
    private var continuations: [CheckedContinuation<ImageAnalysis?, Never>] = []
    private(set) var invocations = 0
    func analyze(_ input: OCRImageAnalysisInput, language: String) async throws -> ImageAnalysis? {
        invocations += 1
        return await withCheckedContinuation { continuations.append($0) }
    }
    func finishAll() {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume(returning: nil) }
    }
}

final class ScreenshotPinTests: XCTestCase {
    func testPinResizeKeepsMouseAnchorAndAspectRatio() {
        let base = NSSize(width: 100, height: 50)
        let old = NSRect(x: 20, y: 30, width: 100, height: 50)
        let mouse = NSPoint(x: 40, y: 60)
        let changed = ScreenshotPinGeometry.resized(base: base, old: old, mouse: mouse, requestedScale: 200, minimumScale: 60)
        XCTAssertEqual((mouse.x - changed.minX) / changed.width, (mouse.x - old.minX) / old.width, accuracy: 0.01)
        XCTAssertEqual((mouse.y - changed.minY) / changed.height, (mouse.y - old.minY) / old.height, accuracy: 0.01)
        XCTAssertEqual(changed.width / changed.height, base.width / base.height, accuracy: 0.01)
        XCTAssertGreaterThan(changed.width, old.width)
    }

    func testEightResizeDirectionsPreserveOppositeAnchorAndGrabOffset() {
        let frame = CGRect(x: -300, y: 30, width: 200, height: 100)
        let opposites: [(FrozenSelectionHandle, FrozenSelectionHandle)] = [
            (.left, .right), (.right, .left), (.top, .bottom), (.bottom, .top),
            (.topLeft, .bottomRight), (.bottomRight, .topLeft), (.topRight, .bottomLeft), (.bottomLeft, .topRight)
        ]
        for (handle, opposite) in opposites {
            let grip = handle.point(in: frame), anchor = opposite.point(in: frame)
            let start = CGPoint(x: grip.x + 2, y: grip.y - 2)
            XCTAssertEqual(ScreenshotPinGeometry.handle(at: start, in: frame), handle)
            let drag = ScreenshotPinGeometry.ResizeDrag(handle: handle, frame: frame, start: start)
            let end = CGPoint(x: start.x + (grip.x - anchor.x) / 2, y: start.y + (grip.y - anchor.y) / 2)
            let result = drag.resized(to: end, base: frame.size, minimumScale: 30)
            XCTAssertEqual(result.size, CGSize(width: 300, height: 150))
            XCTAssertEqual(opposite.point(in: result), anchor)
        }
    }

    func testDragLimitsAllowReturningToTinyAndSubPercentInitialFit() {
        for (base, initial, minimum) in [
            (CGSize(width: 200, height: 100), CGSize(width: 200, height: 100), CGSize(width: 60, height: 30)),
            (CGSize(width: 10, height: 5), CGSize(width: 10, height: 5), CGSize(width: 10, height: 5)),
            (CGSize(width: 400, height: 100000), CGSize(width: 1, height: 250), CGSize(width: 1, height: 250))
        ] {
            let frame = CGRect(origin: .zero, size: initial)
            let limit = ScreenshotPinGeometry.minimumScale(initial: initial, base: base)
            let drag = ScreenshotPinGeometry.ResizeDrag(handle: .top, frame: frame, start: .zero)
            func resized(_ dy: CGFloat) -> CGSize {
                drag.resized(to: CGPoint(x: 19, y: dy), base: base, minimumScale: limit).size
            }
            XCTAssertEqual(resized(-1000), minimum)
            XCTAssertEqual(resized(0), initial)
            XCTAssertEqual(resized(1).height, initial.height + 1, accuracy: 0.0001)
            XCTAssertEqual(resized(500000), CGSize(width: base.width * 4, height: base.height * 4))
            XCTAssertNil(ScreenshotPinGeometry.handle(at: CGPoint(x: frame.midX, y: frame.midY), in: frame))
        }
    }

    @MainActor func testPinEdgeDragContinuesIntoWheelZoomWithoutChangingOutput() throws {
        let controller = ScreenshotPinWindowController(image: image(), preferences: .init(allowsTextSelection: false))
        defer { controller.close() }
        let view = try XCTUnwrap(controller.window?.contentView as? ScreenshotPinnedImageView)
        let original = controller.contentFrame
        let png = try XCTUnwrap(controller.pngData())
        let edge = CGPoint(x: view.imageRect.maxX + 2, y: view.imageRect.midY)
        XCTAssertTrue(view.hitTest(view.convert(edge, to: view.superview)) === view)
        XCTAssertNil(view.resizeHandle(at: edge, modifiers: .command))
        let start = view.convert(edge, to: nil)
        view.mouseDown(with: try event(.leftMouseDown, at: start, clicks: 2))
        XCTAssertFalse(controller.isClosed)
        let end = CGPoint(x: start.x + 37, y: start.y + 10)
        view.mouseDragged(with: try event(.leftMouseDragged, at: end))
        view.mouseUp(with: try event(.leftMouseUp, at: end))
        XCTAssertEqual(controller.contentFrame.width, 157, accuracy: 0.001)
        XCTAssertEqual(controller.contentFrame.midY, original.midY, accuracy: 0.001)
        XCTAssertEqual(controller.contentFrame.minX, original.minX, accuracy: 0.001)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -5, wheel2: 0, wheel3: 0))
        wheel.flags = .maskCommand
        view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertEqual(controller.contentFrame.width, 155.8, accuracy: 0.001)
        XCTAssertEqual(controller.pngData(), png)
        let resized = controller.contentFrame
        view.isEditing = true
        view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertNil(view.resizeHandle(at: FrozenSelectionHandle.right.point(in: view.imageRect), modifiers: []))
        XCTAssertEqual(controller.contentFrame, resized)
    }

    @MainActor func testTransparentResizeBandReceivesWindowServerHits() async throws {
        let controller = ScreenshotPinWindowController(image: image(), preferences: .init(allowsTextSelection: false))
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        let rect = controller.contentFrame
        func hitsPin(_ point: CGPoint) -> Bool {
            NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber
        }
        // Let the window server receive the rendered surface before probing its transparent margin.
        try await Task.sleep(for: .milliseconds(100))
        guard hitsPin(CGPoint(x: rect.midX, y: rect.midY)) else {
            throw XCTSkip("The test pin is not frontmost on this display.")
        }
        XCTAssertTrue(hitsPin(CGPoint(x: rect.maxX + 2, y: rect.midY)))
        XCTAssertTrue(hitsPin(CGPoint(x: rect.minX - 2, y: rect.minY - 2)))
        XCTAssertFalse(hitsPin(CGPoint(x: rect.maxX + 6, y: rect.midY)))

        let view = try XCTUnwrap(window.contentView as? ScreenshotPinnedImageView)
        view.isEditing = true
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(hitsPin(CGPoint(x: rect.midX, y: rect.midY)))
        view.isEditing = false
        view.onFrameChange?(rect.insetBy(dx: -20, dy: -15))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(hitsPin(CGPoint(x: controller.contentFrame.maxX + 2, y: rect.midY)))
    }

    @MainActor func testZoomBackToActualSizeAlignsOriginAfterAnchorChange() throws {
        let controller = ScreenshotPinWindowController(image: image(), preferences: .init(allowsTextSelection: false))
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let view = try XCTUnwrap(window.contentView as? ScreenshotPinnedImageView)
        let original = controller.contentFrame
        let zoom = try XCTUnwrap(view.onFrameChange)
        func apply(_ percent: CGFloat, offset: CGFloat) {
            zoom(ScreenshotPinGeometry.resized(base: original.size, old: controller.contentFrame,
                mouse: CGPoint(x: original.minX + offset, y: original.minY + offset),
                requestedScale: percent, minimumScale: 50))
        }
        apply(101, offset: 20)
        XCTAssertEqual(controller.contentFrame.width, 121.2, accuracy: 0.0001)
        apply(100, offset: 40)
        XCTAssertEqual(controller.contentFrame.size, original.size)
        for origin in [controller.contentFrame.minX, controller.contentFrame.minY] {
            let pixel = origin * window.backingScaleFactor
            XCTAssertEqual(pixel, pixel.rounded(), accuracy: 0.0001)
        }
    }

    @MainActor func testSmallPinKeepsVisibleCloseButtonHittableBeyondImage() throws {
        let small = image()
        small.size = CGSize(width: 20, height: 15)
        let controller = ScreenshotPinWindowController(image: small, preferences: .init(allowsTextSelection: false))
        defer { controller.close() }
        let view = try XCTUnwrap(controller.window?.contentView as? ScreenshotPinnedImageView)
        let rect = view.imageRect
        let inside = CGPoint(x: rect.midX, y: rect.midY)
        let overhang = CGPoint(x: rect.maxX + 1, y: rect.maxY - 14)
        func hover(_ point: CGPoint) throws {
            view.mouseMoved(with: try event(.mouseMoved, at: view.convert(point, to: nil)))
        }
        try hover(overhang)
        XCTAssertNotNil(view.resizeHandle(at: overhang, modifiers: []))
        try hover(inside)
        view.layoutSubtreeIfNeeded()
        try hover(overhang)
        let target = try XCTUnwrap(view.hitTest(view.convert(overhang, to: view.superview)) as? NSButton)
        target.performClick(nil)
        XCTAssertTrue(controller.isClosed)
    }

    @MainActor private func image() -> NSImage {
        let source = NSImage(size:NSSize(width:120,height:90));source.lockFocus()
        ThemePalette.system.accent.setFill();CGRect(x:0,y:0,width:120,height:90).fill();source.unlockFocus()
        return source
    }
    @MainActor private func pasteboard() -> NSPasteboard { NSPasteboard.withUniqueName() }
    @MainActor private func event(_ type: NSEvent.EventType = .rightMouseDown,
                                  at point: CGPoint = CGPoint(x: 40, y: 40), clicks: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }
    func testVeryTallPinCanZoomFromSubPercentFitWithoutZeroDivision() {
        let result = ScreenshotPinGeometry.resized(base:CGSize(width:400,height:100000),old:CGRect(x:10,y:10,width:1,height:250),mouse:CGPoint(x:10.5,y:100),requestedScale:1,minimumScale:0.25)
        XCTAssertTrue(result.minX.isFinite);XCTAssertTrue(result.minY.isFinite)
        XCTAssertGreaterThan(result.width,0)
    }
    @MainActor func testLiveWheelPreferencesCanUsePlainWheelAndDefaultsRoundTrip() throws {
        let suite="SevenPinPrefs.\(UUID().uuidString)",defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer {defaults.removePersistentDomain(forName:suite)}
        let preferences=ScreenshotPinPreferences(defaults:defaults)
        defaults.set(ScreenshotPinWheel.plain.rawValue,forKey:ScreenshotPinPreferences.zoomKey)
        defaults.set(ScreenshotPinWheel.control.rawValue,forKey:ScreenshotPinPreferences.opacityWheelKey)
        XCTAssertEqual(preferences.zoomWheel,.plain);XCTAssertEqual(preferences.opacityWheel,.control)
        let controller=ScreenshotPinWindowController(image:image(),preferences:preferences);defer {controller.close()}
        let view=try XCTUnwrap(controller.window?.contentView as? ScreenshotPinnedImageView)
        let originalOpacity = view.displayOpacity
        func wheel(_ modifiers:CGEventFlags) throws -> NSEvent {
            let event=try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:-5,wheel2:0,wheel3:0));event.flags=modifiers
            return try XCTUnwrap(NSEvent(cgEvent:event))
        }
        // A fractional zoom step can shrink the image without changing the integral outer window.
        let old = controller.contentFrame
        view.scrollWheel(with: try wheel([]))
        XCTAssertLessThan(controller.contentFrame.width, old.width)
        XCTAssertLessThan(controller.contentFrame.height, old.height)
        let scaled=try XCTUnwrap(controller.window).frame
        view.scrollWheel(with:try wheel(.maskControl));XCTAssertLessThan(view.displayOpacity, originalOpacity)
        XCTAssertEqual(controller.window?.frame,scaled)
        view.scrollWheel(with:try wheel(.maskCommand));XCTAssertEqual(controller.window?.frame,scaled)
    }

    @MainActor func testOriginalImageSurvivesDisplayAndIgnoresRemovedDefaults() throws {
        let suite="SevenPinTests.\(UUID().uuidString)",defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        defaults.set(12.0,forKey:"screenshotPin.radius.v1");defaults.set(0.5,forKey:"screenshotPin.opacity.v1")
        let original=image(),controller=ScreenshotPinWindowController(image:original,preferences:.init(defaults:defaults))
        defer {controller.close()}
        let window = try XCTUnwrap(controller.window)
        let panel = ScreenshotSaving.makePanel(parent: window, format: .png)
        XCTAssertGreaterThan(panel.level.rawValue, window.level.rawValue)
        let output=try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(controller.pngData())))
        XCTAssertEqual(try XCTUnwrap(output.colorAt(x:0,y:0)).alphaComponent,1,accuracy:0.01)
        let board=pasteboard();defer {board.releaseGlobally()}
        controller.copyImage(to:board)
        let copied=try ScreenshotClipboardPin.image(from:board)
        XCTAssertEqual(copied.size,original.size)
    }
    @MainActor func testShrinkingRetinaPinDoesNotReduceSavedPixelDimensions() throws {
        let rep=try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:400,pixelsHigh:200,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0))
        rep.bitmapData?.initialize(repeating:0,count:rep.bytesPerRow*rep.pixelsHigh)
        rep.size=CGSize(width:200,height:100)
        let image=NSImage(size:rep.size);image.addRepresentation(rep)
        let controller=ScreenshotPinWindowController(image:image,preferences:.init());defer{controller.close()}
        controller.window?.setContentSize(CGSize(width:50,height:25))
        let output=try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(controller.pngData())))
        XCTAssertEqual(output.pixelsWide,400);XCTAssertEqual(output.pixelsHigh,200)
    }

    @MainActor func testMenuClosesAllPinsAndHoverButtonClosesCurrentPin() throws {
        let controller=ScreenshotPinWindowController(image:image(),preferences:.init());defer {controller.close()}
        let view=try XCTUnwrap(controller.window?.contentView as? ScreenshotPinnedImageView)
        let menu=try XCTUnwrap(view.menu(for:try event()))
        var closedAll=false;controller.onCloseAll={closedAll=true}
        let all = try XCTUnwrap(menu.items.first { $0.action == NSSelectorFromString("closeAllPins") })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(all.action), to: all.target, from: all))
        XCTAssertTrue(closedAll)
        let close = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }
            .first { $0.action == NSSelectorFromString("closePin") })
        XCTAssertTrue(close.isHidden);view.mouseEntered(with:try event());XCTAssertFalse(close.isHidden)
        view.layoutSubtreeIfNeeded();XCTAssertGreaterThan(close.frame.width,0);XCTAssertTrue(view.bounds.contains(close.frame))
        let hit = view.convert(CGPoint(x:close.frame.midX,y:close.frame.midY),to:view.superview)
        XCTAssertTrue(view.hitTest(hit) === close, "鼠标点击叉号必须命中关闭按钮，不能被图片截获")
        let overlap = CGPoint(x: close.frame.minX, y: close.frame.midY)
        XCTAssertNil(view.resizeHandle(at: overlap, modifiers: []))
        XCTAssertTrue(view.hitTest(view.convert(overlap, to: view.superview)) === close)
        close.performClick(nil);XCTAssertTrue(controller.isClosed)
    }
    func testWheelChoicesIncludePlainAndRequireExactModifierCombination() {
        XCTAssertTrue(ScreenshotPinWheel.plain.matches([]));XCTAssertTrue(ScreenshotPinWheel.plain.matches(.capsLock))
        for choice in ScreenshotPinWheel.allCases {
            XCTAssertEqual(ScreenshotPinWheel.available(excluding: choice).count, ScreenshotPinWheel.allCases.count-1)
            XCTAssertFalse(ScreenshotPinWheel.available(excluding: choice).contains(choice))
            XCTAssertTrue(choice.matches(choice.flags))
            for other in ScreenshotPinWheel.allCases where choice != other {XCTAssertFalse(choice.matches(other.flags))}
        }
        XCTAssertFalse(ScreenshotPinWheel.command.matches([.command,.option]))
    }
    @MainActor func testClipboardTextKeepsLayoutSizeAtRetinaDensity() throws {
        let text = "第一行\nSecond line"
        let standard = try ScreenshotClipboardPin.textImage(text, scale: 1)
        let retina = try ScreenshotClipboardPin.textImage(text, scale: 2)
        let standardBitmap = try XCTUnwrap(standard.representations.first as? NSBitmapImageRep)
        let retinaBitmap = try XCTUnwrap(retina.representations.first as? NSBitmapImageRep)

        XCTAssertEqual(standard.size, retina.size)
        XCTAssertEqual(retinaBitmap.size, standard.size)
        XCTAssertEqual(retinaBitmap.pixelsWide, standardBitmap.pixelsWide * 2)
        XCTAssertEqual(retinaBitmap.pixelsHigh, standardBitmap.pixelsHigh * 2)
    }

    @MainActor func testClipboardTextAndImagePriorityUseOnlyIsolatedPasteboard() throws {
        let board=pasteboard();defer{board.releaseGlobally()}
        XCTAssertThrowsError(try ScreenshotClipboardPin.image(from:board))
        board.setString("第一行\nSecond line\n第三行",forType:.string)
        let textImage=try ScreenshotClipboardPin.image(from:board)
        XCTAssertGreaterThan(textImage.size.height,Design.Text.content.nsFont.pointSize*3)
        let original=image();board.clearContents();board.writeObjects([original]);board.setString("应优先使用图片",forType:.string)
        XCTAssertEqual(try ScreenshotClipboardPin.image(from:board).size,original.size)
    }
    @MainActor func testPinningFromAnEmptyClipboardDoesNothing() {
        _ = NSApplication.shared
        let board = pasteboard(); defer { board.releaseGlobally() }
        for text in [nil, " \n "] {
            board.clearContents()
            if let text { board.setString(text, forType: .string) }
            var alerts = 0
            AppDelegate().pinFromClipboard(board) { _ in alerts += 1; return .OK }
            XCTAssertEqual(alerts, 0)
        }
    }

    @MainActor func testClipboardPinFailureOpensAboveTheCaptureOverlay() throws {
        _ = NSApplication.shared
        let board = pasteboard(); defer { board.releaseGlobally() }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        board.writeObjects([missing as NSURL])
        let screen = try XCTUnwrap(NSScreen.main).frame
        let delegate = AppDelegate()
        for level in [ScreenshotPresentation.overlayLevel, .screenSaver] {
            let overlay = ScreenshotEditorOverlayPanel(contentRect: screen, styleMask: [.borderless, .nonactivatingPanel],
                                                       backing: .buffered, defer: false)
            overlay.isReleasedWhenClosed = false
            overlay.level = level
            overlay.orderFrontRegardless()
            defer { overlay.close() }
            overlay.makeKey()
            // Opens the real alert: runModal changes the level of the window it is given.
            var alertLevel: NSWindow.Level?
            let inspect = Timer(timeInterval: 0.1, repeats: false) { _ in
                MainActor.assumeIsolated { alertLevel = NSApp.modalWindow?.level; NSApp.abortModal() }
            }
            RunLoop.main.add(inspect, forMode: .modalPanel)
            delegate.pinFromClipboard(board)
            inspect.invalidate()
            XCTAssertGreaterThan(try XCTUnwrap(alertLevel), level)
            XCTAssertTrue(overlay.isKeyWindow)
        }
    }

    @MainActor func testFileChooserOpensAboveALargePin() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main).frame
        let pin = ScreenshotPinWindowController(image: NSImage(size: screen.size), preferences: .init())
        defer { pin.close() }
        ScreenshotAuxiliaryWindows.show(pin, activateApplication: false)
        let pinLevel = try XCTUnwrap(pin.window?.level)
        // Opens the real panels: runModal changes the level of the window it is given.
        for panel in [NSOpenPanel(), NSSavePanel()] {
            var level: NSWindow.Level?
            let inspect = Timer(timeInterval: 0.3, repeats: false) { _ in
                MainActor.assumeIsolated { level = NSApp.modalWindow?.level; NSApp.abortModal() }
            }
            RunLoop.main.add(inspect, forMode: .modalPanel)
            _ = AppAlert.runModal(panel)
            inspect.invalidate()
            XCTAssertGreaterThan(try XCTUnwrap(level), pinLevel)
        }
    }

    @MainActor func testSavePanelThatDoesNotBlockTheAppStillHoldsBackShortcuts() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main).frame
        let pin = ScreenshotPinWindowController(image: NSImage(size: screen.size), preferences: .init())
        defer { pin.close() }
        ScreenshotAuxiliaryWindows.show(pin, activateApplication: false)
        let app = AppDelegate()
        let shortcuts = [app.hotKeyManager, app.replacementHotKeyManager, app.closeAllPinsHotKeyManager]
        XCTAssertEqual(shortcuts.map(app.canRunShortcut), [true, true, true])
        let panel = ScreenshotSaving.makePanel(parent: nil, format: .png)
        panel.begin { _ in }
        XCTAssertNil(NSApp.modalWindow)
        XCTAssertGreaterThan(panel.level, try XCTUnwrap(pin.window?.level))
        XCTAssertEqual(shortcuts.map(app.canRunShortcut), [false, false, false])
        panel.cancel(nil)
        for _ in 0..<100 where panel.isVisible { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(shortcuts.map(app.canRunShortcut), [true, true, true])
    }

    @MainActor func testToggleAndCloseAllPinsLeaveOtherAuxiliaryWindowsAlone() throws {
        _ = NSApplication.shared
        let a=ScreenshotPinWindowController(image:image(),preferences:.init()),b=ScreenshotPinWindowController(image:image(),preferences:.init())
        let other=NSWindowController(window:NSWindow(contentRect:CGRect(x:0,y:0,width:100,height:100),styleMask:[.titled],backing:.buffered,defer:false))
        other.window?.isReleasedWhenClosed=false
        defer {a.close();b.close();other.close()}
        for controller in [a,b,other] {ScreenshotAuxiliaryWindows.show(controller,activateApplication:false)}
        ScreenshotAuxiliaryWindows.togglePins();XCTAssertFalse(a.window?.isVisible ?? true);XCTAssertTrue(other.window?.isVisible ?? false)
        ScreenshotAuxiliaryWindows.togglePins();XCTAssertTrue(a.window?.isVisible ?? false);XCTAssertTrue(b.window?.isVisible ?? false)
        ScreenshotAuxiliaryWindows.closeAllPins();XCTAssertTrue(a.isClosed);XCTAssertTrue(b.isClosed);XCTAssertTrue(other.window?.isVisible ?? false)
        ScreenshotAuxiliaryWindows.togglePins();XCTAssertFalse(a.window?.isVisible ?? true)
    }
    @MainActor func testOptionalPinHotKeyStartsUnsetClearsAndRoundTripsWithoutRegisteringPlaceholder() throws {
        let suite="SevenPinKeys.\(UUID().uuidString)",defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        defer {defaults.removePersistentDomain(forName:suite)}
        let manager=HotKeyManager(defaults:defaults,storageKey:"pin",identifierID:905,allowsUnset:true)
        defer {manager.stop()}
        XCTAssertFalse(manager.isEnabled);XCTAssertNil(defaults.data(forKey:"pin"))
        var fired=false;manager.onHotKey={fired=true};manager.fire();XCTAssertFalse(fired)
        manager.start();XCTAssertFalse(manager.isRegistered);manager.suspend();manager.resume();XCTAssertFalse(manager.isRegistered)
        let candidate=KeyboardShortcut.inputDefault
        defaults.set(try JSONEncoder().encode(candidate),forKey:"pin")
        let restored=HotKeyManager(defaults:defaults,storageKey:"pin",identifierID:906,allowsUnset:true)
        defer {restored.stop()}
        XCTAssertTrue(restored.isEnabled);XCTAssertEqual(restored.shortcut,candidate)
        restored.clear();XCTAssertFalse(restored.isEnabled);XCTAssertNil(defaults.data(forKey:"pin"))
    }
    @MainActor func testLongClipboardTextIncludesTheWholeFinalLine() async throws {
        let text = "完成，已提交 dec8a15 并重新打包。\n" + [
            "- 钉图去边框，保留可隐藏的阴影，左上角悬停显示叉号。",
            "- 右键菜单按讨论调整，包含关闭和关闭所有。",
            "- 新增截图里的钉图设置，支持默认圆角、不透明度、滚轮组合及两个默认留空的全局快捷键。",
            "- 支持从剪贴板生成图片、文字钉图。",
            "- 钉图编辑复用长图的居中覆盖层。",
            "- 长截图提示改用正文色，单位为 px，删除编辑说明。",
            "FINAL LINE COMPLETE"
        ].joined(separator:"\n")
        let image = try ScreenshotClipboardPin.textImage(text)
        let cg = try XCTUnwrap(image.cgImage(forProposedRect:nil,context:nil,hints:nil))
        let recognized = try await ScreenshotImageTextRecognizer(worker: OCRWorkerClient.testing).recognizeText(in:cg)
        XCTAssertTrue(recognized.text.contains("FINAL LINE COMPLETE"), "重新换行后仍须完整绘出最后一行")
    }
    @MainActor func testClosingPinDestroysControllerAndViewAndCannotBeRestored() async throws {
        var controller:ScreenshotPinWindowController? = ScreenshotPinWindowController(image:image(),preferences:.init())
        weak let weakController = controller
        weak let weakView = controller?.window?.contentView
        ScreenshotAuxiliaryWindows.show(try XCTUnwrap(controller),activateApplication:false)
        controller?.close();controller = nil
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertNil(weakController,"关闭后移除持有者，不能只orderOut隐藏")
        XCTAssertNil(weakView,"钉图视图及图片应随关闭释放")
        ScreenshotAuxiliaryWindows.togglePins()
        XCTAssertNil(weakController)
    }

    @MainActor func testPinningFromEditorPreservesCanvasScreenPosition() throws {
        defer { ScreenshotAuxiliaryWindows.closeAllPins() }
        let screenFrame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let placement = CGRect(x: screenFrame.minX + 60, y: screenFrame.maxY - 120, width: 120, height: 90)
        let editor = ScreenshotEditorWindowController(
            image: image(),
            context: .centered(.init(screenFrame: screenFrame, background: nil, placement: placement)),
            toolbarPreferences: ScreenshotToolbarPreferences(),
            soundPlayer: {}
        )
        defer { editor.close() }
        let delegate = AppDelegate()
        delegate.configureScreenshotEditor(editor, source: .pin)
        editor.performScrollAction(.pin)
        let pin = try XCTUnwrap(NSApp.windows.compactMap { $0.windowController as? ScreenshotPinWindowController }.last { !$0.isClosed })
        XCTAssertEqual(pin.contentFrame.minX, placement.minX, accuracy: 1)
        XCTAssertEqual(pin.contentFrame.minY, placement.minY, accuracy: 1)
        XCTAssertEqual(pin.contentFrame.width, placement.width, accuracy: 1)
        XCTAssertEqual(pin.contentFrame.height, placement.height, accuracy: 1)
    }

    @MainActor func testPinningTallScrollImageFitsVisibleScreenInsteadOfOverflowing() throws {
        defer { ScreenshotAuxiliaryWindows.closeAllPins() }
        let screen = try XCTUnwrap(NSScreen.main)
        let tallSize = CGSize(width: 400, height: 3240)
        let tallImage = ScreenshotBandImage(width: Int(tallSize.width), height: Int(tallSize.height), size: tallSize) { context in
            context.setFillColor(NSColor.systemBlue.cgColor)
            context.fill(CGRect(origin: .zero, size: tallSize))
        }
        let editor = ScreenshotEditorWindowController(
            image: tallImage.makeImage(),
            context: .centered(.init(screenFrame: screen.frame, background: nil)),
            toolbarPreferences: ScreenshotToolbarPreferences(),
            soundPlayer: {}
        )
        defer { editor.close() }
        let delegate = AppDelegate()
        delegate.configureScreenshotEditor(editor, source: .pin)
        editor.performScrollAction(.pin)
        let pin = try XCTUnwrap(NSApp.windows.compactMap { $0.windowController as? ScreenshotPinWindowController }.last { !$0.isClosed })
        XCTAssertLessThanOrEqual(pin.contentFrame.height, screen.visibleFrame.height)
        XCTAssertGreaterThanOrEqual(pin.contentFrame.minY, screen.visibleFrame.minY - 1)
        XCTAssertLessThanOrEqual(pin.contentFrame.maxY, screen.visibleFrame.maxY + 1)
    }

    @MainActor func testPinTextSelectionAnalyzesLazilyOnHoverAndHonorsLivePreference() async throws {
        let suite = "SevenPinTextSelection.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ScreenshotPinPreferences(defaults: defaults)
        XCTAssertTrue(preferences.allowsTextSelection)

        let analyzer = HeldPinImageAnalysis()
        var controller: ScreenshotPinWindowController? = ScreenshotPinWindowController(
            image: image(),
            preferences: preferences,
            imageAnalyzer: analyzer
        )
        weak let weakController = controller
        weak let weakView = controller?.window?.contentView
        defer { controller?.close(); analyzer.finishAll() }

        do {
            let view = try XCTUnwrap(controller?.window?.contentView as? ScreenshotPinnedImageView)
            XCTAssertEqual(analyzer.invocations, 0, "Text analysis must stay idle until the pointer enters the pin.")
            XCTAssertFalse(view.isAnalyzingText)

            view.mouseEntered(with: try event())
            for _ in 0..<100 where analyzer.invocations == 0 { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(analyzer.invocations, 1)
            XCTAssertTrue(view.isAnalyzingText)

            defaults.set(false, forKey: ScreenshotPinPreferences.textSelectionKey)
            for _ in 0..<100 where view.isAnalyzingText { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(view.isAnalyzingText)
            XCTAssertNil(view.textOverlay.analysis)

            defaults.set(true, forKey: ScreenshotPinPreferences.textSelectionKey)
            for _ in 0..<100 where analyzer.invocations < 2 { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(analyzer.invocations, 2)
            XCTAssertTrue(view.isAnalyzingText)
        }

        controller?.close()
        controller = nil
        analyzer.finishAll()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertNil(weakController, "Closing a pin observing defaults must release the controller.")
        XCTAssertNil(weakView, "Closing a pin observing defaults must release the view.")
    }

    @MainActor func testPinTextSelectionDisabledPreferenceSkipsAnalysisAndKeepsCopyImageMenu() throws {
        let suite = "SevenPinTextSelectionOff.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: ScreenshotPinPreferences.textSelectionKey)
        let preferences = ScreenshotPinPreferences(defaults: defaults)
        XCTAssertFalse(preferences.allowsTextSelection)

        let analyzer = HeldPinImageAnalysis()
        let controller = ScreenshotPinWindowController(image: image(), preferences: preferences, imageAnalyzer: analyzer)
        defer { controller.close(); analyzer.finishAll() }
        let view = try XCTUnwrap(controller.window?.contentView as? ScreenshotPinnedImageView)
        view.mouseEntered(with: try event())
        XCTAssertEqual(analyzer.invocations, 0)
        XCTAssertFalse(view.isAnalyzingText)

        let menu = try XCTUnwrap(view.menu(for: try event()))
        XCTAssertFalse(menu.items.contains { $0.action == NSSelectorFromString("copySelectedTextAction") })
        XCTAssertTrue(menu.items.contains { $0.action == NSSelectorFromString("copyImage") })
    }

    @MainActor private func liveTextPin(textClipboardWriter: ((String) -> Bool)? = nil) async throws -> (ScreenshotPinWindowController, NSWindow, ScreenshotPinnedImageView, CGPoint) {
        guard ImageAnalyzer.isSupported else { throw XCTSkip("Live Text unavailable") }
        _ = NSApplication.shared
        let source = NSImage(size: NSSize(width: 400, height: 200), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("Alpha Beta Gamma" as NSString).draw(at: CGPoint(x: 40, y: 150), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
            return true
        }
        let analyzed = try await SystemOCRImageAnalyzer().analyze(.original(source), language: LanguageCatalog.automatic)
        let analysis = try XCTUnwrap(analyzed)
        struct ReadyAnalyzer: OCRImageAnalyzing {
            let analysis: ImageAnalysis
            func analyze(_ input: OCRImageAnalysisInput, language: String) async throws -> ImageAnalysis? { analysis }
        }
        let controller = ScreenshotPinWindowController(
            image: source,
            placement: CGRect(x: 100, y: 100, width: 400, height: 200),
            preferences: ScreenshotPinPreferences(),
            imageAnalyzer: ReadyAnalyzer(analysis: analysis),
            textClipboardWriter: textClipboardWriter
        )
        controller.showWindow(nil)
        let window = try XCTUnwrap(controller.window)
        let view = try XCTUnwrap(window.contentView as? ScreenshotPinnedImageView)
        view.mouseEntered(with: try event())
        for _ in 0..<100 where view.textOverlay.analysis == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(view.textOverlay.analysis)

        let localText = CGPoint(x: view.imageRect.minX + 80, y: view.imageRect.minY + 165)
        XCTAssertTrue(view.textOverlay.hasText(at: view.analysisPoint(from: localText)))
        return (controller, window, view, view.convert(localText, to: nil))
    }
    @MainActor private func click(_ window: NSWindow, at windowPoint: CGPoint, count click: Int) throws {
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint, modifierFlags: [], timestamp: Double(click) * 0.05, windowNumber: window.windowNumber, context: nil, eventNumber: click * 2, clickCount: click, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: windowPoint, modifierFlags: [], timestamp: Double(click) * 0.05 + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: click * 2 + 1, clickCount: click, pressure: 0))
        window.sendEvent(down)
        window.sendEvent(up)
    }

    @MainActor func testDraggingLeftEdgeKeepsTextAlignedAcrossWindowMoves() async throws {
        let (controller, window, view, _) = try await liveTextPin()
        defer { controller.close() }
        let initial = controller.contentFrame
        func send(_ type: NSEvent.EventType, offset: CGFloat) throws {
            let screenPoint = CGPoint(x: initial.minX + 1 + offset, y: initial.midY)
            let location = window.convertPoint(fromScreen: screenPoint)
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
        }
        try send(.leftMouseDown, offset: 0)
        try send(.leftMouseDragged, offset: -80)
        try send(.leftMouseDragged, offset: -200)
        try send(.leftMouseUp, offset: -200)
        XCTAssertEqual(controller.contentFrame, CGRect(x: initial.minX - 200, y: initial.midY - 150, width: 600, height: 300))
        let word = CGPoint(x: view.imageRect.minX + 120, y: view.imageRect.minY + 247.5)
        XCTAssertTrue(view.textOverlay.hasText(at: view.analysisPoint(from: word)))
        for count in 1...2 { try click(window, at: view.convert(word, to: nil), count: count) }
        XCTAssertEqual(view.textOverlay.selectedText, "Alpha")
    }

    @MainActor func testPinDoubleClickSelectsWordAndTripleClickSelectsLine() async throws {
        let (controller, window, view, windowPoint) = try await liveTextPin()
        defer { controller.close() }

        for click in 1...3 {
            try self.click(window, at: windowPoint, count: click)
            if click == 2 {
                XCTAssertEqual(view.textOverlay.selectedText, "Alpha", "Double-click on a word must select that word.")
            } else if click == 3 {
                XCTAssertEqual(view.textOverlay.selectedText, "Alpha Beta Gamma", "Triple-click must select the line.")
            }
        }
    }

    @MainActor func testCommandCWithSelectedTextNeverFallsBackToImageWhenTextWriteFails() async throws {
        var attempts: [String] = []
        let (controller, window, view, windowPoint) = try await liveTextPin { text in attempts.append(text); return false }
        defer { controller.close() }
        let board = pasteboard()
        defer { board.releaseGlobally() }
        controller.imagePasteboard = board
        for click in 1...2 { try self.click(window, at: windowPoint, count: click) }
        XCTAssertTrue(view.hasActiveTextSelection)
        let initialChange = board.changeCount

        let copy = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        XCTAssertTrue(view.performKeyEquivalent(with: copy), "⌘C with a text selection must be consumed even when the text write fails.")
        window.keyDown(with: copy)

        XCTAssertEqual(attempts, ["Alpha", "Alpha"])
        XCTAssertEqual(board.changeCount, initialChange, "A failed text copy must not put the whole image on the pasteboard.")
        XCTAssertNil(board.data(forType: .png))
    }

    @MainActor func testPinDisplaysCheckerboardBehindTransparentPixelsWithoutChangingExport() throws {
        let size = NSSize(width: 64, height: 64)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cgContext = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        cgContext.clear(CGRect(origin: .zero, size: size))
        cgContext.setFillColor(CGColor(srgbRed: 0, green: 0.4, blue: 0.8, alpha: 1))
        cgContext.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        let source = NSImage(cgImage: try XCTUnwrap(cgContext.makeImage()), size: size)

        let controller = ScreenshotPinWindowController(image: source, preferences: .init(allowsTextSelection: false))
        defer { controller.close() }
        let view = try XCTUnwrap(controller.window?.contentView as? ScreenshotPinnedImageView)

        func snapshot() throws -> NSBitmapImageRep {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }

        func color(in bitmap: NSBitmapImageRep, at point: CGPoint) throws -> NSColor {
            let scaleX = CGFloat(bitmap.pixelsWide) / view.bounds.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / view.bounds.height
            let px = Int((point.x * scaleX).rounded())
            let py = Int(((view.bounds.height - point.y) * scaleY).rounded())
            return try XCTUnwrap(bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB))
        }

        let rendered = try snapshot()
        let lightTile = try color(in: rendered, at: CGPoint(x: view.imageRect.minX + 2, y: view.imageRect.maxY - 2))
        let darkTile = try color(in: rendered, at: CGPoint(x: view.imageRect.minX + 10, y: view.imageRect.maxY - 2))
        let opaquePixel = try color(in: rendered, at: CGPoint(x: view.imageRect.minX + 24, y: view.imageRect.maxY - 24))
        let outerMargin = try color(in: rendered, at: CGPoint(x: 1, y: view.bounds.height - 1))

        XCTAssertEqual(lightTile.alphaComponent, 1, accuracy: 0.02)
        XCTAssertEqual(darkTile.alphaComponent, 1, accuracy: 0.02)
        XCTAssertGreaterThan(lightTile.redComponent - darkTile.redComponent, 0.15, "Transparent area shows alternating checkerboard tiles.")
        XCTAssertEqual(opaquePixel.blueComponent, 0.8, accuracy: 0.03)
        XCTAssertEqual(outerMargin.alphaComponent, 0, accuracy: 0.01, "Outer resize margin remains clear.")

        // Exported PNG keeps original transparent pixels rather than baking the checkerboard.
        let exported = try XCTUnwrap(controller.pngData().flatMap { NSBitmapImageRep(data: $0) })
        let exportedMargin = try XCTUnwrap(exported.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        XCTAssertEqual(exportedMargin.alphaComponent, 0, accuracy: 0.01)

        // Lowering display opacity fades opaque pixels uniformly without checkerboard bleeding through.
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0))
        wheel.flags = .maskAlternate
        view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertLessThan(view.displayOpacity, 1)
        let faded = try snapshot()
        let opaqueOnLight = try color(in: faded, at: CGPoint(x: view.imageRect.minX + 18, y: view.imageRect.maxY - 18))
        let opaqueOnDark = try color(in: faded, at: CGPoint(x: view.imageRect.minX + 26, y: view.imageRect.maxY - 18))
        XCTAssertEqual(opaqueOnLight.alphaComponent, view.displayOpacity, accuracy: 0.03)
        XCTAssertEqual(opaqueOnLight.redComponent, opaqueOnDark.redComponent, accuracy: 0.02)
        XCTAssertEqual(opaqueOnLight.greenComponent, opaqueOnDark.greenComponent, accuracy: 0.02)
        XCTAssertEqual(opaqueOnLight.blueComponent, opaqueOnDark.blueComponent, accuracy: 0.02)
    }
}
