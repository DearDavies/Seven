import AppKit
@testable import Seven
import XCTest

/// Outputs that leave without showing the editor: a direct copy reports failure at once, a save once its background
/// write ends, so the caller can show the editor and keep the image.
@MainActor final class ScreenshotDirectOutputTests: XCTestCase {
    private func raster(width: Int = 64, height: Int = 48) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for y in 0..<height {
            context.setFillColor(CGColor(red: CGFloat(y) / CGFloat(height), green: 0.4, blue: CGFloat(y % 7) / 7, alpha: 1))
            context.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func bands() throws -> NSImage {
        let raster = try raster()
        return ScreenshotBandImage(width: raster.width, height: raster.height,
                                   size: CGSize(width: raster.width / 2, height: raster.height / 2),
                                   rendersOffMainActor: true) { context in
            context.draw(raster, in: CGRect(x: 0, y: 0, width: raster.width, height: raster.height))
        }.makeImage()
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Seven-Save-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func pixels(_ url: URL) throws -> Data {
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url))?.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
    }

    func testDirectCopyAsksForTheEditorOnlyWhenTheCopyFails() throws {
        _ = NSApplication.shared
        for succeeds in [false, true] {
            let editor = makeScreenshotEditorForTesting(image: try bands(), preferences: ScreenshotToolPreferences(),
                                                        clipboardWriter: { _ in succeeds }, soundPlayer: {})
            defer { editor.close() }
            var failures = 0
            editor.performScrollAction(.copy) { failures += 1 }
            XCTAssertEqual(failures, succeeds ? 0 : 1)
            XCTAssertEqual(editor.editingFinished, succeeds)
        }
    }

    func testSavingToAChosenFileWritesInTheBackgroundThenCloses() async throws {
        _ = NSApplication.shared
        let image = try bands()
        let url = try folder().appending(path: "Long.png")
        var sounds = 0
        let editor = makeScreenshotEditorForTesting(image: image, preferences: ScreenshotToolPreferences(),
                                                    clipboardWriter: { _ in true }, soundPlayer: { sounds += 1 })
        defer { editor.close() }
        editor.presentSaveFailure = { _ in XCTFail("The save must succeed") }
        editor.performScrollAction(.saveTo(url)) { XCTFail("The save must succeed") }
        XCTAssertFalse(editor.editingFinished, "The file is written off the main actor")
        await ScreenshotSaveQueue.drain()
        XCTAssertTrue(editor.editingFinished)
        XCTAssertEqual(sounds, 1)
        let expected = try folder().appending(path: "Expected.png")
        try XCTUnwrap(ScreenshotSaving.data(image, format: .png)).write(to: expected)
        XCTAssertEqual(try pixels(url), try pixels(expected))
    }

    func testADirectSaveFinishesEvenWhenNothingElseKeepsTheEditor() async throws {
        _ = NSApplication.shared
        let url = try folder().appending(path: "Long.png")
        var sounds = 0, archived = 0
        weak var released: ScreenshotEditorWindowController?
        try autoreleasepool {
            let editor = makeScreenshotEditorForTesting(image: try bands(), preferences: ScreenshotToolPreferences(),
                                                        clipboardWriter: { _ in true }, soundPlayer: { sounds += 1 })
            editor.onScreenshotShelfBackingExport = { _, _, _ in archived += 1 }
            editor.presentSaveFailure = { _ in XCTFail("The save must succeed") }
            editor.performScrollAction(.saveTo(url)) { XCTFail("The save must succeed") }
            released = editor
        }
        await ScreenshotSaveQueue.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(sounds, 1, "The completion sound plays once the hidden editor's save lands")
        XCTAssertEqual(archived, 1, "The saved screenshot still reaches the shelf")
        XCTAssertNil(released, "The editor is released once its save has finished")
    }

    func testFailedSaveKeepsTheEditorAndReportsTheFailure() async throws {
        _ = NSApplication.shared
        let url = try folder().appending(path: "Missing/Long.png")
        let editor = makeScreenshotEditorForTesting(image: try bands(), preferences: ScreenshotToolPreferences(),
                                                    clipboardWriter: { _ in true }, soundPlayer: {})
        defer { editor.close() }
        var failures = 0, alerts = 0
        editor.presentSaveFailure = { _ in alerts += 1 }
        editor.performScrollAction(.saveTo(url)) { failures += 1 }
        await ScreenshotSaveQueue.drain()
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(alerts, 1)
        XCTAssertFalse(editor.editingFinished)
    }

    func testBackgroundJPEGOfMainActorBandsMatchesTheMainActorEncode() async throws {
        let raster = try raster()
        let image = ScreenshotBandImage(width: raster.width, height: raster.height,
                                        size: CGSize(width: raster.width / 2, height: raster.height / 2),
                                        rendersOffMainActor: false) { context in
            context.draw(raster, in: CGRect(x: 0, y: 0, width: raster.width, height: raster.height))
        }.makeImage()
        var saved: URL?
        ScreenshotSaving.write(image, format: .jpeg, to: .folder(try folder())) { result in
            if case .success(let outcome) = result { saved = outcome.url }
        }
        await ScreenshotSaveQueue.drain()
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(saved)), try XCTUnwrap(ScreenshotSaving.data(image, format: .jpeg)))
    }

    func testBackgroundJPEGOfBandsMatchesTheMainActorEncodeAndFixedFolderNamesNeverCollide() async throws {
        let image = try bands()
        let folder = try folder()
        var saved: [URL] = []
        for _ in 0..<2 {
            ScreenshotSaving.write(image, format: .jpeg, to: .folder(folder)) { result in
                if case .success(let outcome) = result { saved.append(outcome.url) }
            }
        }
        await ScreenshotSaveQueue.drain()
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(Set(saved).count, 2, "同一秒的两次保存不能覆盖")
        XCTAssertTrue(saved.allSatisfy { $0.pathExtension == "jpg" && $0.deletingLastPathComponent().path == folder.path })
        XCTAssertEqual(try Data(contentsOf: saved[0]), try XCTUnwrap(ScreenshotSaving.data(image, format: .jpeg)))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".seven-") }
        XCTAssertTrue(leftovers.isEmpty)
    }
}
