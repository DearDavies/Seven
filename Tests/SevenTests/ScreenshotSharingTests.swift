import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Seven

@MainActor final class ScreenshotSharingTests:XCTestCase {
    private func image()->NSImage {
        let image=NSImage(size:CGSize(width:100,height:80))
        image.lockFocus();NSColor.white.setFill()
        CGRect(origin: .zero, size: image.size).fill()
        image.unlockFocus();return image
    }
    func testSharePNGUsesOriginalPixelsAndIsRemovedOnCancel() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        let source=image(),session=try ScreenshotSharingSession(image:source,temporaryDirectory:folder)
        let output=try XCTUnwrap(NSBitmapImageRep(data:Data(contentsOf:session.fileURL))),original=try XCTUnwrap(ScreenshotSaving.bitmap(source))
        XCTAssertEqual(output.pixelsWide,original.pixelsWide);XCTAssertEqual(output.pixelsHigh,original.pixelsHigh)
        XCTAssertTrue(session.fileURL.lastPathComponent.hasPrefix("Seven_"));XCTAssertEqual(session.fileURL.pathExtension,"png")
        let mode=try FileManager.default.attributesOfItem(atPath:session.fileURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue,0o600)
        session.hostDidExit()
        XCTAssertTrue(session.isFinished);XCTAssertFalse(FileManager.default.fileExists(atPath:session.fileURL.deletingLastPathComponent().path))
    }
    func testShareCopyOffersOneImageWithoutSeparateURLItems() throws {
        let session = try ScreenshotSharingSession(image: image())
        defer { session.hostDidExit() }
        let item = ScreenshotShareHost.shareItem(for: session.fileURL)
        XCTAssertEqual(item.registeredTypeIdentifiers, [UTType.png.identifier])
    }

    func testShareItemProvidesOriginalPNGAsImageDataAndFile() async throws {
        let session = try ScreenshotSharingSession(image: image())
        let png = try Data(contentsOf: session.fileURL)
        let item = ScreenshotShareHost.shareItem(for: session.fileURL)
        XCTAssertEqual(item.suggestedName, session.fileURL.lastPathComponent)
        XCTAssertTrue(item.hasItemConformingToTypeIdentifier(UTType.image.identifier))

        let imageLoaded = expectation(description: "PNG image data delivered")
        item.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
            XCTAssertNil(error)
            XCTAssertEqual(data, png)
            imageLoaded.fulfill()
        }
        let fileLoaded = expectation(description: "PNG file delivered")
        item.loadFileRepresentation(forTypeIdentifier: UTType.png.identifier) { url, error in
            XCTAssertNil(error)
            XCTAssertEqual(url?.pathExtension, "png")
            XCTAssertEqual(url.flatMap { try? Data(contentsOf: $0) }, png)
            fileLoaded.fulfill()
        }
        await fulfillment(of: [imageLoaded, fileLoaded], timeout: 3)
        session.hostDidExit()
    }

    /// Notes and Messages keep the URL from `loadItem` and read it only when the user confirms.
    func testShareItemFileStaysReadableAfterReceiverCallbackReturns() async throws {
        let session = try ScreenshotSharingSession(image: image())
        defer { session.hostDidExit() }
        let item = ScreenshotShareHost.shareItem(for: session.fileURL)
        let value = try await item.loadItem(forTypeIdentifier: UTType.png.identifier)
        let url = try XCTUnwrap(value as? URL)
        // A temporary copy is deleted shortly after the callback returns.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: session.fileURL))
    }

    func testShareFileRemainsAvailableUntilHostExits() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let finished = expectation(description: "Sharing host exited")
        var events: [Bool] = []
        var sharedPath = ""
        let session = try ScreenshotSharingSession(image: image(), activityChanged: { active in
            events.append(active)
            if active { XCTAssertTrue(FileManager.default.fileExists(atPath: sharedPath)) }
            else { finished.fulfill() }
        })
        sharedPath = session.fileURL.path
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", #"printf '\001\002\002'"#]
        try session.start(process, from: window)
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(events, [true, false])
        XCTAssertTrue(session.isFinished)
        // Selected shares retain the PNG past host exit so asynchronous receivers (Notes, Freeform) can finish reading it.
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.fileURL.path))
        try? FileManager.default.removeItem(at: session.fileURL.deletingLastPathComponent())
    }

    func testCompletedShareRetainsFileAfterHostExitAndRemovesExpiredDirectories() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sharedURL: URL
        do {
            let session = try ScreenshotSharingSession(image: image(), temporaryDirectory: folder, retentionSeconds: 300)
            sharedURL = session.fileURL
            let dirMode = try FileManager.default.attributesOfItem(atPath: sharedURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber
            let fileMode = try FileManager.default.attributesOfItem(atPath: sharedURL.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(dirMode?.intValue, 0o700)
            XCTAssertEqual(fileMode?.intValue, 0o600)
            session.receive(.selected)
            session.hostDidExit()
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path))
        ScreenshotTemporaryDirectory.removeExpired(from: folder, now: Date().addingTimeInterval(60))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path))
        ScreenshotTemporaryDirectory.removeExpired(from: folder, now: Date().addingTimeInterval(301))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedURL.deletingLastPathComponent().path))
    }

    func testClosingSourceWindowEndsPendingShareHost() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let session = try ScreenshotSharingSession(image: image())
        let exited = expectation(description: "Host observes its input closing")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", #"printf '\001'; read -r line"#]
        process.terminationHandler = { _ in exited.fulfill() }
        try session.start(process, from: window)
        defer { if process.isRunning { process.terminate() } }
        window.close()
        await fulfillment(of: [exited], timeout: 3)
    }

    private func key(_ code: UInt16, flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: isRepeat, keyCode: code))
    }

    /// Runs a shell stand-in for the share host and waits for the session's own cleanup, not just the process exit.
    private func startSession(_ script: String, from window: NSWindow, chosen: @escaping () -> Void = {}) throws -> (ScreenshotSharingSession, XCTestExpectation) {
        let finished = expectation(description: "Session cleaned up")
        let session = try ScreenshotSharingSession(image: image(), activityChanged: { if !$0 { finished.fulfill() } }, serviceChosen: chosen)
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script]
        try session.start(process, from: window)
        return (session, finished)
    }

    private func sourceWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func testEscapeInMainAppCancelsOnlyAnUndecidedPicker() async throws {
        let window = sourceWindow()
        defer { window.close() }
        let (session, finished) = try startSession(#"printf '\001'; read -r line"#, from: window)
        XCTAssertFalse(session.cancelPicker(with: try key(49)))
        XCTAssertFalse(session.cancelPicker(with: try key(53, flags: .command)))
        XCTAssertTrue(session.cancelPicker(with: try key(53)))
        XCTAssertTrue(session.cancelPicker(with: try key(53, isRepeat: true)), "按住 Esc 只关闭菜单")
        XCTAssertFalse(session.cancelPicker(with: try key(53)), "再按一次 Esc 交给编辑器")
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(session.isFinished)
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.fileURL.deletingLastPathComponent().path))

        let started = try ScreenshotSharingSession(image: image())
        started.receive(.selected)
        XCTAssertFalse(started.cancelPicker(with: try key(53)), "选定目的地后 Esc 不再取消")
        started.hostDidExit()
        try? FileManager.default.removeItem(at: started.fileURL.deletingLastPathComponent())
    }

    func testDestinationChosenJustBeforeEscapeStillCompletes() async throws {
        let window = sourceWindow()
        defer { window.close() }
        var chosen = 0
        // The host reports its choice only after the cancel request; end of input would mean the main app is gone.
        let (session, finished) = try startSession(#"printf '\001'; read -r line && printf '\002'"#, from: window) { chosen += 1 }
        XCTAssertTrue(session.cancelPicker(with: try key(53)))
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(chosen, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.fileURL.path))
        try? FileManager.default.removeItem(at: session.fileURL.deletingLastPathComponent())
    }

    func testDestinationChosenJustBeforeSourceClosesKeepsFileWithoutCompletingEditor() async throws {
        let window = sourceWindow()
        var chosen = 0
        let (session, finished) = try startSession(#"printf '\001'; read -r line && printf '\002'"#, from: window) { chosen += 1 }
        window.close()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(chosen, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.fileURL.path))
        try? FileManager.default.removeItem(at: session.fileURL.deletingLastPathComponent())
    }

    func testCancellingAfterHostExitedDoesNotTerminateMainApp() async throws {
        let window = sourceWindow()
        defer { window.close() }
        let finished = expectation(description: "Session cleaned up")
        let session = try ScreenshotSharingSession(image: image(), activityChanged: { if !$0 { finished.fulfill() } })
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", #"printf '\001'"#]
        try session.start(process, from: window)
        process.waitUntilExit()
        _ = session.cancelPicker(with: try key(53))
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(session.isFinished)
    }

    func testEscapeShortcutClosesPendingPickerBeforeEditor() async throws {
        let editor = ScreenshotEditorWindowController(image: image(),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)), preferences: .init())
        defer { editor.close() }
        let window = sourceWindow()
        defer { window.close() }
        let (session, finished) = try startSession(#"printf '\001'; read -r line"#, from: window)
        editor.sharing = session
        var closed = false
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: editor.window, queue: nil) { _ in
            MainActor.assumeIsolated { closed = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        XCTAssertTrue(editor.performShortcut(try key(53)))
        XCTAssertFalse(closed)
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(editor.performShortcut(try key(53)))
        XCTAssertTrue(closed)
    }

    func testEscapeShortcutClosesPendingPickerBeforeLongCapture() async throws {
        let source = try XCTUnwrap(image().cgImage(forProposedRect: nil, context: nil, hints: nil))
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 100, y: 100, width: 100, height: 80),
            capture: { _, _ in source }, completed: { _ in })
        defer { controller.close() }
        controller.showWindow(nil)
        let window = sourceWindow()
        defer { window.close() }
        let (session, finished) = try startSession(#"printf '\001'; read -r line"#, from: window)
        controller.sharing = session
        XCTAssertTrue(controller.performShortcut(try key(53)))
        XCTAssertTrue(controller.isCapturing)
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(controller.performShortcut(try key(53)))
        XCTAssertFalse(controller.isCapturing)
    }

    func testShareButtonClosesItsPickerOnlyOnceShown() throws {
        let window = sourceWindow()
        defer { window.close() }
        let button = NSButton(frame: NSRect(x: 10, y: 10, width: 30, height: 30))
        window.contentView?.addSubview(button)
        func click(_ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: 20), modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let session = try ScreenshotSharingSession(image: image())
        defer { session.hostDidExit() }
        session.receive(.presented)
        XCTAssertFalse(session.cancelPicker(clicking: button, with: try click(20)), "菜单出现前再次点击不取消")
        session.receive(.shown)
        XCTAssertFalse(session.cancelPicker(clicking: button, with: try click(80)))
        XCTAssertTrue(session.cancelPicker(clicking: button, with: try click(20)))
    }

    func testOnlyClicksOutsidePickerWindowsCancel() {
        let picker = NSRect(x: 100, y: 100, width: 200, height: 300)
        let submenu = NSRect(x: -400, y: -200, width: 200, height: 300)
        XCTAssertFalse(ScreenshotShareHost.isOutside(NSPoint(x: 150, y: 200), windows: [picker, submenu]))
        XCTAssertFalse(ScreenshotShareHost.isOutside(NSPoint(x: -300, y: -100), windows: [picker, submenu]))
        XCTAssertTrue(ScreenshotShareHost.isOutside(NSPoint(x: 50, y: 200), windows: [picker, submenu]))
        XCTAssertFalse(ScreenshotShareHost.isOutside(NSPoint(x: 50, y: 200), windows: []), "菜单已收起时不能判为取消")
    }

    func testUnstartedShareRemovesTemporaryFileOnRelease() throws {
        var session: ScreenshotSharingSession? = try ScreenshotSharingSession(image: image())
        let path = try XCTUnwrap(session).fileURL.path
        session = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
}

extension ScreenshotSharingTests {
    func testExportShadowExpandsCanvasAndPreservesBodyWhilePinPNGStaysUnchanged() throws {
        let original=image(),plain=try XCTUnwrap(ScreenshotSaving.bitmap(original))
        let style=ScreenshotShadowStyle(enabled:true,opacity:0.4,rgb:0)
        let output=ScreenshotShadowRendering.image(original,style:style),bitmap=try XCTUnwrap(ScreenshotSaving.bitmap(output))
        XCTAssertGreaterThan(bitmap.pixelsWide,plain.pixelsWide);XCTAssertGreaterThan(bitmap.pixelsHigh,plain.pixelsHigh)
        let center=try XCTUnwrap(bitmap.colorAt(x:bitmap.pixelsWide/2,y:bitmap.pixelsHigh/2)).usingColorSpace(.deviceRGB)
        XCTAssertEqual(center?.redComponent ?? 0,1,accuracy:0.02)
        let pin=ScreenshotPinWindowController(image:original,preferences:ScreenshotPinPreferences());defer{pin.close()}
        let saved=try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(pin.pngData())))
        XCTAssertEqual(saved.pixelsWide,plain.pixelsWide);XCTAssertEqual(saved.pixelsHigh,plain.pixelsHigh)
    }

    func testExportShadowFollowsRoundedCornersForBitmapAndBandedImages() throws {
        let size = NSSize(width: 120, height: 120)
        let rounded = ScreenshotEditorRenderer.image(
            base: try solidImage(size: size, scale: 2),
            strokes: [],
            cornerRadiusPixels: 24
        )
        let style = ScreenshotShadowStyle(enabled: true, opacity: 0.5, rgb: 0)
        let insetPx = Int(ceil(style.inset * 2))

        // Bitmap path
        let bitmapOutput = ScreenshotShadowRendering.image(rounded, style: style)
        let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(bitmapOutput))
        // Inside the outer bounding rect of the rounded image, just outside the top-left and bottom-left rounded corner arcs.
        for (x, y, label) in [
            (insetPx + 3, insetPx + 3, "bitmap top-left corner"),
            (insetPx + 3, insetPx + 240 - 4, "bitmap bottom-left corner"),
            (insetPx + 240 - 4, insetPx + 3, "bitmap top-right corner"),
            (insetPx + 240 - 4, insetPx + 240 - 4, "bitmap bottom-right corner")
        ] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
            XCTAssertGreaterThan(color.alphaComponent, 0.01, "\(label) should keep shadow instead of cutting to a rectangle")
        }
        let body = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(body.redComponent, 1, accuracy: 0.02)
        XCTAssertEqual(body.alphaComponent, 1, accuracy: 0.01)

        // Banded path (long screenshots / streaming export)
        let bandedBase = try solidImage(size: size, scale: 2)
        let bandedInput = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(
            base: bandedBase,
            strokes: [],
            effects: ScreenshotEditorEffects(base: bandedBase),
            effectOrigin: .zero,
            cornerRadiusPixels: 24,
            forceBands: true
        ))
        let bandedOutput = ScreenshotShadowRendering.image(bandedInput, style: style)
        let bands = try XCTUnwrap(bandedOutput.screenshotBands)
        let flattened = try XCTUnwrap(bands.bitmap(rows: 0..<bands.height)?.makeImage())
        let bandedBitmap = NSBitmapImageRep(cgImage: flattened)
        for (x, y, label) in [
            (insetPx + 3, insetPx + 3, "banded top-left corner"),
            (insetPx + 3, insetPx + 240 - 4, "banded bottom-left corner"),
            (insetPx + 240 - 4, insetPx + 3, "banded top-right corner"),
            (insetPx + 240 - 4, insetPx + 240 - 4, "banded bottom-right corner")
        ] {
            let color = try XCTUnwrap(bandedBitmap.colorAt(x: x, y: y))
            XCTAssertGreaterThan(color.alphaComponent, 0.01, "\(label) should keep shadow instead of cutting to a rectangle")
        }
    }

    private func solidImage(size: NSSize, scale: Int) throws -> NSImage {
        let w = Int(size.width) * scale, h = Int(size.height) * scale
        let context = try XCTUnwrap(CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: ScreenshotColorSpace.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let cg = try XCTUnwrap(context.makeImage())
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}
