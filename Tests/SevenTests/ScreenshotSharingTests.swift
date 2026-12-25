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

    func testEscapeInMainAppEndsPendingShareHostButNotStartedService() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func key(_ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        let session = try ScreenshotSharingSession(image: image())
        let exited = expectation(description: "Host observes its input closing")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", #"printf '\001'; read -r line"#]
        process.terminationHandler = { _ in exited.fulfill() }
        try session.start(process, from: window)
        defer { if process.isRunning { process.terminate() } }
        XCTAssertFalse(session.cancelPicker(with: try key(49)))
        XCTAssertTrue(session.cancelPicker(with: try key(53)))
        await fulfillment(of: [exited], timeout: 3)

        let started = try ScreenshotSharingSession(image: image())
        started.receive(.selected)
        XCTAssertFalse(started.cancelPicker(with: try key(53)), "选定目的地后 Esc 不再取消")
        started.hostDidExit()
        try? FileManager.default.removeItem(at: started.fileURL.deletingLastPathComponent())
    }

    func testOnlyClicksOutsidePickerWindowsCancel() {
        let picker = NSRect(x: 100, y: 100, width: 200, height: 300)
        XCTAssertFalse(ScreenshotShareHost.isOutside(NSPoint(x: 150, y: 200), windows: [picker]))
        XCTAssertTrue(ScreenshotShareHost.isOutside(NSPoint(x: 50, y: 200), windows: [picker]))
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
}
