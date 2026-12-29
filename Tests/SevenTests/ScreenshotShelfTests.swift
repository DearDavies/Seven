import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers
import XCTest
@testable import Seven

private actor ScreenshotShelfWriteGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var ready: CheckedContinuation<Void, Never>?

    func holdPreparedWrite() async {
        await withCheckedContinuation { continuation in
            waiting = continuation
            ready?.resume()
            ready = nil
        }
    }

    func waitUntilPrepared() async {
        if waiting == nil { await withCheckedContinuation { ready = $0 } }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

@MainActor
final class ScreenshotShelfTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    /// Visible names in a catalog folder, with each entry file reduced to its identifier; hidden staging and caches are left out.
    private func stored(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.fileSystemPath).filter { !$0.hasPrefix(".") }.map { name in
            name.hasSuffix(".png") ? String(name.dropLast(4).suffix(36)) : name
        }
    }

    private func image(width: Int = 24, height: Int = 16, noise: Bool = false) throws -> ScreenshotShelfStore.Image {
        var seed: UInt32 = 42
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        if noise {
            for index in bytes.indices where index % 4 != 3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[index] = UInt8(truncatingIfNeeded: seed >> 24)
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let raster = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return .init(raster: raster, size: CGSize(width: width / 2, height: height / 2))
    }

    private func application(in root: URL) throws -> AppDelegate {
        let app = AppDelegate()
        app.screenshotShelfPreferences = ScreenshotShelfPreferences(
            store: ScreenshotShelfStore(directory: root), defaults: try XCTUnwrap(isolatedDefaults())
        )
        return app
    }

    private func editor(with image: ScreenshotShelfStore.Image, clipboard: ((NSImage) -> Bool)? = nil) throws -> ScreenshotEditorWindowController {
        makeScreenshotEditorForTesting(image: NSImage(cgImage: image.raster, size: image.size),
                                       preferences: ScreenshotToolPreferences(defaults: try XCTUnwrap(isolatedDefaults())),
                                       clipboardWriter: clipboard ?? { _ in true }, soundPlayer: {})
    }

    func testOnlySuccessfulCopySaveAndPinFromEligibleEditorsEnterTheShelf() async throws {
        _ = NSApplication.shared
        let app = try application(in: directory())
        let store = app.screenshotShelfPreferences.store
        let fixture = try image()
        for source in ScreenshotEditorSource.allCases {
            for action in [ScreenshotScrollAction.copy, .save, .pin, .ocr] {
                let editor = try editor(with: fixture)
                app.configureScreenshotEditor(editor, source: source)
                var didOutput = false
                editor.saveOutput = { _, _, _, _, willWrite, completed in
                    didOutput = true
                    willWrite()
                    completed(.success(ScreenshotSaveOutcome(url: URL(filePath: "/tmp/Seven.png"), backing: nil)))
                }
                editor.onPin = { _, _ in didOutput = true }
                editor.onOCR = { _ in didOutput = true }
                let before = store.entries.count
                editor.performScrollAction(action)
                await store.waitForWrites()
                let shouldCollect = [.screenshot, .scrollingScreenshot, .shelf].contains(source) && action != .ocr
                XCTAssertEqual(store.entries.count, before + (shouldCollect ? 1 : 0), "\(source) / \(action)")
                if action != .copy { XCTAssertTrue(didOutput) }
                editor.close()
            }
        }
        let entry = try XCTUnwrap(store.entries.first)
        let result = try XCTUnwrap(store.image(for: entry.id))
        let pixels = try XCTUnwrap(ScreenshotSaving.cgImage(result))
        XCTAssertEqual(result.size, fixture.size)
        XCTAssertEqual(pixels.width, fixture.raster.width)
        XCTAssertEqual(pixels.height, fixture.raster.height)
    }

    func testSaveCancellationFailureAndClipboardRejectionDoNotArchive() async throws {
        _ = NSApplication.shared
        let app = try application(in: directory())
        let store = app.screenshotShelfPreferences.store
        let fixture = try image()
        let editor = try editor(with: fixture, clipboard: { _ in false })
        defer { editor.close() }
        app.configureScreenshotEditor(editor, source: .screenshot)
        editor.performScrollAction(.copy)
        editor.presentSaveFailure = { _ in }
        for response in [NSApplication.ModalResponse.cancel, .OK] {
            editor.saveOutput = { _, _, _, _, willWrite, completed in
                // A cancelled panel never writes. The accepted destination fails to write in the other case.
                if response == .OK {
                    willWrite()
                    completed(.failure(CocoaError(.fileWriteUnknown)))
                }
            }
            editor.performScrollAction(.save)
        }
        await store.waitForWrites()
        XCTAssertTrue(store.entries.isEmpty)
        var successfulSave: ((Result<ScreenshotSaveOutcome, Error>) -> Void)?
        editor.saveOutput = { _, _, _, _, willWrite, completed in willWrite(); successfulSave = completed }
        editor.performScrollAction(.save)
        XCTAssertTrue(store.entries.isEmpty)
        try XCTUnwrap(successfulSave)(.success(ScreenshotSaveOutcome(url: URL(filePath: "/tmp/Seven.png"), backing: nil)))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.savedFile?.path, "/tmp/Seven.png", "The shelf remembers where the save went.")
    }

    func testFailedMosaicRenderingNeverReachesDiskEvenWhenCopySucceeds() async throws {
        _ = NSApplication.shared
        let root = try directory()
        let app = try application(in: root)
        var copied = false
        let editor = try editor(with: image(), clipboard: { _ in copied = true; return true })
        defer { editor.close() }
        app.configureScreenshotEditor(editor, source: .screenshot)
        let content = try XCTUnwrap(editor.window?.contentView)
        let canvas = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? ScreenshotEditorCanvas }.first)
        canvas.document.commit(ScreenshotEditorStroke(id: UUID(), tool: .mosaic, start: CGPoint(x: 1, y: 1),
                                                      end: CGPoint(x: 8, y: 5), color: .black, width: 4, opacity: 1))
        // An empty frozen source has no raster for the mosaic filter, but the editor still has its normal base image.
        canvas.useFrozenEffects(NSImage(size: .zero), origin: .zero)
        editor.performScrollAction(.copy)
        await app.screenshotShelfPreferences.store.waitForWrites()
        XCTAssertTrue(copied)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.fileSystemPath), [])
    }

    func testOversizeImageAndEncodedFileDoNotEvictCommittedEntry() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root, limits: .init(count: 1, entryBytes: 2_000, pixels: 20_000))
        store.enqueue(try image())
        await store.waitForWrites()
        let original = try XCTUnwrap(store.entries.first)
        store.enqueue(try image(width: 142, height: 142))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.id), [original.id])
        store.enqueue(try image(width: 128, height: 128, noise: true))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.id), [original.id])
        XCTAssertEqual(try stored(root), [original.id.uuidString])
    }

    private func longScreenshot(width: Int, height: Int, noise: Bool = false, draws: @escaping (Range<Int>) -> Void = { _ in })
        -> NSImage {
        ScreenshotBandImage(width: width, height: height, size: CGSize(width: width / 2, height: height / 2)) { context in
            let clip = context.boundingBoxOfClipPath.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            draws(Int(CGFloat(height) - clip.maxY)..<Int(CGFloat(height) - clip.minY))
            // Each pixel row from the top gets its own red value, so a misplaced band shows up in the decoded file.
            for row in Int(CGFloat(height) - clip.maxY)..<Int(CGFloat(height) - clip.minY) {
                context.setFillColor(red: CGFloat(row % 256) / 255, green: 0.5, blue: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: height - row - 1, width: width, height: 1))
                for column in 0..<(noise ? width : 0) {
                    context.setFillColor(gray: .random(in: 0...1), alpha: 1)
                    context.fill(CGRect(x: column, y: height - row - 1, width: 1, height: 1))
                }
            }
        }.makeImage()
    }

    func testLongScreenshotIsStreamedBandByBandWithAThumbnail() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root)
        var bands: [Range<Int>] = []
        store.enqueue(longScreenshot(width: 30, height: 2_000) { bands.append($0) })
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(entry.size, CGSize(width: 15, height: 1_000))
        XCTAssertGreaterThan(bands.count, 1, "The long screenshot is never drawn into one full-size bitmap.")
        XCTAssertTrue(bands.allSatisfy { $0.count < 2_000 })
        let decoded = try XCTUnwrap(ScreenshotSaving.cgImage(try XCTUnwrap(store.image(for: entry.id))))
        XCTAssertEqual([decoded.width, decoded.height], [30, 2_000])
        let context = try XCTUnwrap(CGContext(data: nil, width: 30, height: 2_000, bitsPerComponent: 8, bytesPerRow: 30 * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: 30, height: 2_000))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for row in [0, 127, 128, 999, 1_999] {
            XCTAssertEqual(Int(pixels[row * 30 * 4 + 7 * 4]), row % 256, accuracy: 1, "row \(row)")
        }
        let thumbnail = try XCTUnwrap(NSImage(contentsOf: store.thumbnailURL(for: entry)).flatMap(ScreenshotSaving.cgImage))
        XCTAssertEqual(thumbnail.height, 512)
    }

    func testLongScreenshotOverAnyLimitIsSkippedAndClearStopsStreaming() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root, limits: .init(count: 2, entryBytes: 60_000, pixels: 200_000))
        store.enqueue(longScreenshot(width: 10, height: 100))
        await store.waitForWrites()
        let original = try XCTUnwrap(store.entries.first)
        store.enqueue(longScreenshot(width: 10, height: 20_001))
        store.enqueue(longScreenshot(width: 100, height: 1_000, noise: true))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.id), [original.id], "Too many pixels, or too many bytes once encoded.")
        XCTAssertEqual(try stored(root), [original.id.uuidString])

        let large = ScreenshotShelfStore(directory: try directory())
        var drawn = 0
        large.enqueue(longScreenshot(width: 400, height: 80_000) { _ in drawn += 1 })
        while drawn == 0 { await Task.yield() }
        XCTAssertTrue(large.clear())
        await large.waitForWrites()
        XCTAssertTrue(large.entries.isEmpty)
        XCTAssertLessThan(drawn, 80_000 / 128, "Clearing stops the write between bands.")
    }

    func testCountLimitEvictsOldestAndDeletionRemovesFiles() async throws {
        let root = try directory()
        let fixture = try image()
        let countLimited = ScreenshotShelfStore(directory: root, limits: .init(count: 1))
        countLimited.enqueue(fixture)
        await countLimited.waitForWrites()
        let first = try XCTUnwrap(countLimited.entries.first)
        countLimited.enqueue(fixture)
        await countLimited.waitForWrites()
        let second = try XCTUnwrap(countLimited.entries.first)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: countLimited.thumbnailURL(for: first).fileSystemPath))

        XCTAssertTrue(countLimited.delete(second.id))
        XCTAssertTrue(countLimited.entries.isEmpty)
        XCTAssertEqual(try stored(root), [])
    }

    func testLowFreeSpacePausesCollectionWithoutRemovingScreenshots() async throws {
        let root = try directory()
        var free: Int64? = 6 * 1_024 * 1_024 * 1_024
        var asked: [URL] = []
        let store = ScreenshotShelfStore(directory: root.appending(path: "Screenshots"), limits: .init(count: 2),
                                         freeBytes: { url in
                                             asked.append(url)
                                             return free
                                         })
        let fixture = try image()
        store.enqueue(fixture)
        await store.waitForWrites()
        let kept = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(asked.last?.lastPathComponent, "Screenshots")

        free = 4 * 1_024 * 1_024 * 1_024
        store.enqueue(fixture)
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.id), [kept.id], "Nothing new is written and nothing old is evicted.")

        free = nil
        store.enqueue(fixture)
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 2, "An unknown free space does not stop collection.")
        // Many large entries no longer push out older ones: only the chosen count does.
        store.enqueue(try image(width: 300, height: 300, noise: true))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertNotEqual(store.entries.last?.id, kept.id)
        XCTAssertNotNil(ScreenshotShelfStore.freeBytes(near: root.appending(path: "Missing/Screenshots")))
    }

    func testRetentionLimitPersistsAndLoweringItRemovesTheOldest() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root)
        for width in [20, 30, 40, 50] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let ids = store.entries.map(\.id)
        let defaults = try XCTUnwrap(isolatedDefaults())
        let preferences = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertEqual(preferences.retainedCount, 100)
        XCTAssertEqual(store.entriesBeyond(countLimit: 2), 2)
        XCTAssertEqual(store.entriesBeyond(countLimit: 10), 0)

        store.setCountLimit(2)
        XCTAssertEqual(store.entries.map(\.id), Array(ids[0...1]), "The newest screenshots stay.")
        XCTAssertEqual(Set(try stored(root)), Set(ids[0...1].map(\.uuidString)))

        preferences.retainedCount = 200
        XCTAssertEqual(store.limits.count, 200)
        let reloaded = ScreenshotShelfStore(directory: root, limits: .init(count: 1))
        let restored = ScreenshotShelfPreferences(store: reloaded, defaults: defaults)
        XCTAssertEqual(restored.retainedCount, 200)
        XCTAssertEqual(reloaded.limits.count, 200, "A saved choice replaces the store's starting limit.")

        XCTAssertEqual(ScreenshotShelfStore.Limits.countOptions, [50, 100, 200, 500])
        defaults.set(300, forKey: "screenshotShelf.keptCount.v2")
        let fallback = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 3))
        XCTAssertEqual(ScreenshotShelfPreferences(store: fallback, defaults: defaults).retainedCount, 100,
                       "A count no longer offered falls back to the default.")
        XCTAssertEqual(fallback.limits.count, 3, "An unknown saved value leaves the store's limits alone.")
    }

    func testVerticalWheelScrollsTheCardRowSideways() throws {
        let scroll = ScreenshotShelfScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        scroll.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 100))
        XCTAssertFalse(scroll.canScroll(by: -1))
        XCTAssertTrue(scroll.canScroll(by: 1))
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -80, wheel2: 0, wheel3: 0))
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertGreaterThan(scroll.contentView.bounds.minX, 0, "Scrolling down moves toward older cards.")
        XCTAssertTrue(scroll.canScroll(by: -1))
        for _ in 0..<40 { scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel))) }
        XCTAssertEqual(scroll.contentView.bounds.minX, 600, accuracy: 0.5)
        XCTAssertFalse(scroll.canScroll(by: 1))
    }

    func testShelfRowNeverShowsAScrollerOnceCardsAreLoaded() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30, 40, 50, 60, 70, 80, 90] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let scroll = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(panel.contentView))
            .compactMap { $0 as? ScreenshotShelfScrollView }.first)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertTrue(scroll.canScroll(by: 1))
        XCTAssertFalse(scroll.hasHorizontalScroller)
        XCTAssertFalse(scroll.hasVerticalScroller)
    }

    func testScrollingHoldsHoverUntilThePointerIsCheckedAgain() throws {
        let tile = ScreenshotShelfTile(frame: CGRect(origin: .zero, size: Design.ScreenshotShelf.cardSize))
        let enter = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        tile.mouseEntered(with: enter)
        XCTAssertTrue(tile.hovered)
        tile.hoverSuppressed = true
        XCTAssertFalse(tile.hovered, "A card that scrolls away from the pointer drops its hover at once.")
        tile.mouseEntered(with: enter)
        XCTAssertFalse(tile.hovered, "Cards sliding under a still pointer stay quiet while the row moves.")
        tile.updateHover(pointerInWindow: CGPoint(x: 10, y: 10))
        XCTAssertFalse(tile.hovered)

        tile.hoverSuppressed = false
        tile.updateHover(pointerInWindow: CGPoint(x: -10, y: 10))
        XCTAssertFalse(tile.hovered)
        tile.updateHover(pointerInWindow: CGPoint(x: 10, y: 10))
        XCTAssertTrue(tile.hovered, "Once the row settles only the card under the pointer lights up.")
    }

    func testBarCountShowsHowManyCardsTheCurrentGroupHolds() async throws {
        _ = NSApplication.shared
        let store = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 20))
        for _ in 0..<3 { store.enqueue(try image()); await store.waitForWrites() }
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        panel.animationsEnabled = false
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let surface = try XCTUnwrap(panel.contentView.flatMap { screenshotDescendants(of: $0) }?
            .compactMap { $0 as? ScreenshotShelfSurface }.first)
        XCTAssertEqual(surface.countLabel.stringValue, L10n.format("screenshotShelf.entryCount", Int64(3)))
        store.setCountLimit(2)
        XCTAssertEqual(surface.countLabel.stringValue, L10n.format("screenshotShelf.entryCount", Int64(2)))
        panel.show(.group(try XCTUnwrap(store.addGroup(named: "Texts", rule: ScreenshotShelfRule(match: .all, conditions: [.kind(.text)]))).id))
        XCTAssertTrue(surface.countLabel.isHidden)
    }

    func testRecordingCardCopiesItsFileAndOffersOnlyFileActions() async throws {
        _ = NSApplication.shared
        let store = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 20), freeBytes: plentyOfSpace)
        store.enqueue(try image())
        await store.waitForWrites()
        store.enqueue(recording(try recordingFile(.gif, in: try directory()), .gif, seconds: 12))
        await store.waitForWrites()
        let clip = try XCTUnwrap(store.entries.first)
        XCTAssertTrue(clip.isRecording)
        var copiedFiles: [UUID] = [], copiedImages = 0, pinned = 0
        let panel = ScreenshotShelfPanel(store: store, copyImage: { _ in copiedImages += 1; return true },
                                         copyFiles: { copiedFiles += $0.map(\.id); return true },
                                         pinImage: { _ in pinned += 1 }, didDismiss: {})
        panel.animationsEnabled = false
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let surface = try XCTUnwrap(panel.contentView.flatMap { screenshotDescendants(of: $0) }?
            .compactMap { $0 as? ScreenshotShelfSurface }.first)
        XCTAssertEqual(surface.countLabel.stringValue, L10n.format("screenshotShelf.entryCount", Int64(2)))
        XCTAssertEqual(actionGroups(in: panel.contextMenu(for: clip.id)), [[.copy, .open], [.move], [.preview, .share, .reveal], [.delete]],
                       "A recording has nothing for Seven to do with it.")
        XCTAssertEqual(ScreenshotShelfCard.mediaTag(for: clip.kind), "GIF")
        XCTAssertEqual(ScreenshotShelfCard.duration(for: clip.kind), "00:12")

        panel.handleClick(on: clip.id, modifiers: [])
        XCTAssertEqual(copiedFiles, [clip.id])
        XCTAssertEqual(copiedImages, 0)
    }

    func testCopyingARecordingPutsAStagedCopyOfItsFileOnThePasteboard() async throws {
        let store = ScreenshotShelfStore(directory: try directory(), freeBytes: plentyOfSpace)
        store.enqueue(recording(try recordingFile(.mp4, in: try directory()), .mp4))
        await store.waitForWrites()
        let clip = try XCTUnwrap(store.entries.first)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(ScreenshotShelfPanel.copyToPasteboard([clip], from: store, pasteboard: pasteboard))
        let urls = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        let pasted = try XCTUnwrap(urls.first)
        defer { try? FileManager.default.removeItem(at: pasted.deletingLastPathComponent()) }
        XCTAssertNotEqual(pasted.standardizedFileURL, clip.media.standardizedFileURL, "The pasted file is a copy the shelf can delete freely.")
        XCTAssertEqual(pasted.pathExtension, "mp4")
        XCTAssertTrue(pasted.lastPathComponent.hasPrefix("Seven-Recording-"))
        XCTAssertEqual(try Data(contentsOf: pasted), try Data(contentsOf: clip.media))
        XCTAssertTrue(store.delete(clip.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pasted.fileSystemPath))
    }

    func testReopeningWhileClosingTurnsTheBarAroundAndTheWindowSettlesOnItsFrame() async throws {
        guard !Design.Motion.reduced else { throw XCTSkip("Reduce Motion shows and hides without movement.") }
        _ = NSApplication.shared
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        let drawer = try XCTUnwrap(panel.contentView?.layer)
        func offset() -> CGFloat {
            let transform = drawer.presentation()?.sublayerTransform ?? drawer.sublayerTransform
            return hypot(transform.m41, transform.m42)
        }
        panel.show(on: screen, position: .top)
        try await Task.sleep(for: .milliseconds(1_200))
        let surface = try XCTUnwrap(panel.contentView?.subviews.first)
        XCTAssertEqual(panel.frame.size, surface.frame.size, "At rest the window keeps no extra room for travel.")

        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(130))
        panel.show(on: screen, position: .top)
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertTrue(panel.isVisible)
        let shown = CGFloat(drawer.presentation()?.opacity ?? drawer.opacity) * panel.alphaValue
        XCTAssertLessThan(shown, 0.95, "A half-faded bar fades back in rather than snapping to full strength.")
        XCTAssertLessThanOrEqual(offset(), Design.ScreenshotShelf.hideTravel + 1,
                                 "The bar turns around from where the close left it instead of restarting.")
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertTrue(panel.isVisible, "The interrupted close never hides the reopened shelf.")
        XCTAssertEqual(panel.frame.size, surface.frame.size)
        XCTAssertEqual(surface.frame.origin, .zero)
        XCTAssertEqual(drawer.opacity, 1)

        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(drawer.opacity, 1, "A closed shelf is reset for its next opening.")
    }

    func testTopEdgeOpeningKeepsTheBarWhereItSettles() async throws {
        guard !Design.Motion.reduced else { throw XCTSkip("Reduce Motion shows the bar without movement.") }
        _ = NSApplication.shared
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        defer { panel.dismiss() }
        let surface = try XCTUnwrap(panel.contentView?.subviews.first)
        func barOnScreen() -> CGRect { panel.convertToScreen(surface.convert(surface.bounds, to: nil)) }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        try await Task.sleep(for: .milliseconds(10))
        let moving = barOnScreen()
        try await Task.sleep(for: .milliseconds(1_200))
        // The extra travel room reaches under the menu bar; the system must not push the window down to avoid it.
        XCTAssertEqual(barOnScreen(), moving, "The bar's resting place does not shift when the travel room is released.")
    }

    func testShortcutWhileTheShelfIsClosingTurnsItAround() async throws {
        guard !Design.Motion.reduced else { throw XCTSkip("Reduce Motion closes the shelf at once.") }
        _ = NSApplication.shared
        let app = try application(in: directory())
        let store = app.screenshotShelfPreferences.store
        store.enqueue(try image())
        await store.waitForWrites()
        app.startScreenshotShelf()
        defer { app.screenshotShelfEdgeWatcher.stop(); app.hideScreenshotShelf() }
        app.toggleScreenshotShelf()
        let panel = try XCTUnwrap(app.screenshotShelfPanel)
        try await Task.sleep(for: .milliseconds(600))

        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(panel.isVisible, "The bar is still fading out.")
        app.toggleScreenshotShelf()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(panel.isVisible, "The shortcut during a close opens the shelf again instead of cutting the close short.")
        app.toggleScreenshotShelf()
        XCTAssertFalse(panel.isVisible)
    }

    func testReopeningWhileClosingStillReturnsFocusToTheEarlierWindow() async throws {
        guard !Design.Motion.reduced else { throw XCTSkip("Reduce Motion closes the shelf at once.") }
        _ = NSApplication.shared
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        defer { panel.dismiss() }
        let earlier = NSPanel(contentRect: CGRect(x: 200, y: 200, width: 200, height: 120),
                              styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        earlier.isReleasedWhenClosed = false
        defer { earlier.orderOut(nil) }
        earlier.makeKeyAndOrderFront(nil)
        guard NSApp.keyWindow === earlier else { throw XCTSkip("This test host cannot hand key focus between windows.") }
        let screen = try XCTUnwrap(NSScreen.main)

        panel.show(on: screen, position: .top)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(panel.isKeyWindow)
        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(60))
        panel.show(on: screen, position: .top)
        try await Task.sleep(for: .milliseconds(600))
        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(NSApp.keyWindow === earlier, "Focus goes back to the window that had it before the shelf opened.")
    }

    func testReopeningOnAnotherDisplayWhileClosingStartsAFreshOpening() async throws {
        guard !Design.Motion.reduced else { throw XCTSkip("Reduce Motion closes the shelf at once.") }
        _ = NSApplication.shared
        let screens = NSScreen.screens
        guard screens.count > 1 else { throw XCTSkip("Needs a second display.") }
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        defer { panel.dismiss() }
        let drawer = try XCTUnwrap(panel.contentView?.layer)
        panel.show(on: screens[0], position: .top)
        try await Task.sleep(for: .milliseconds(600))
        panel.dismiss(animated: true)
        try await Task.sleep(for: .milliseconds(120))
        panel.show(on: screens[1], position: .top)
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertLessThan(drawer.presentation()?.opacity ?? drawer.opacity, 0.3,
                          "A shelf moving to another display fades in from nothing there.")
    }

    func testConfirmationOpenedDuringCopyFeedbackKeepsTheShelfOpen() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let ids = store.entries.map(\.id)
        let panel = try makePanel(store: store, copy: { _ in true })
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let trash = try XCTUnwrap(panel.contentView.flatMap { screenshotDescendants(of: $0) }?
            .compactMap { $0 as? ScreenshotShelfSurface }.first?.clearButton)

        panel.handleClick(on: ids[0], modifiers: [])
        trash.performClick(nil)
        let sheet = try XCTUnwrap(panel.attachedSheet)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(panel.attachedSheet === sheet, "The copy finishing meanwhile leaves the confirmation to the user.")
        XCTAssertTrue(panel.isVisible)
        panel.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        XCTAssertEqual(store.entries.map(\.id), ids)
    }

    func testTravelRoomStaysOnThePanelsOwnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        func travel(_ panel: CGRect, _ edge: ScreenshotShelfPosition) -> (frame: CGRect, bar: CGRect) {
            ScreenshotShelfGeometry.travelFrame(panel: panel, edge: edge, room: 24, screen: screen)
        }
        XCTAssertEqual(travel(CGRect(x: 400, y: 600, width: 200, height: 150), .top).frame,
                       CGRect(x: 400, y: 600, width: 200, height: 174), "Under a menu bar the whole travel fits.")
        // A display without a menu bar may have another display right above it.
        XCTAssertEqual(travel(CGRect(x: 400, y: 640, width: 200, height: 150), .top).frame.maxY, screen.maxY)
        let left = travel(CGRect(x: 4, y: 300, width: 200, height: 150), .left)
        XCTAssertEqual(left.frame, CGRect(x: 0, y: 300, width: 204, height: 150))
        XCTAssertEqual(left.bar, CGRect(x: 4, y: 0, width: 200, height: 150), "The bar keeps its place on screen.")
        let right = travel(CGRect(x: 796, y: 300, width: 200, height: 150), .right)
        XCTAssertEqual(right.frame, CGRect(x: 796, y: 300, width: 204, height: 150))
        XCTAssertEqual(right.bar.origin, .zero)
    }

    func testLeavingAHoverButtonKeepsTheCardHovered() throws {
        let tile = ScreenshotShelfTile(frame: CGRect(origin: .zero, size: Design.ScreenshotShelf.cardSize))
        let button = try XCTUnwrap(screenshotDescendants(of: tile).compactMap { $0 as? ScreenshotToolbarButton }.first)
        var areas: [NSTrackingArea] = [] // An event refers to its area without retaining it.
        func event(_ type: NSEvent.EventType, owner: NSView) throws -> NSEvent {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: owner)
            areas.append(area)
            return try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0,
                trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
        }
        tile.mouseEntered(with: try event(.mouseEntered, owner: tile))
        button.mouseEntered(with: try event(.mouseEntered, owner: button))
        // The button passes its own exit up the responder chain; the pointer is still on the card.
        button.mouseExited(with: try event(.mouseExited, owner: button))
        XCTAssertTrue(tile.hovered)
        XCTAssertTrue(tile.isMiniBarVisible)
        tile.mouseExited(with: try event(.mouseExited, owner: tile))
        XCTAssertFalse(tile.hovered)
    }

    func testCatalogPublishesOnlyCompleteEntriesAndCleansAbandonedStagingOnLaunch() async throws {
        let root = try directory()
        let gate = ScreenshotShelfWriteGate()
        let store = ScreenshotShelfStore(directory: root) { image, stage, limit in
            let bytes = try await ScreenshotShelfStore.prepare(image, stage: stage, limit: limit)
            await gate.holdPreparedWrite()
            return bytes
        }
        store.enqueue(try image())
        await gate.waitUntilPrepared()
        XCTAssertTrue(store.entries.isEmpty)
        let stage = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: root.fileSystemPath).first)
        XCTAssertTrue(stage.hasPrefix(".pending-"))
        await gate.release()
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        let abandoned = root.appending(path: ".pending-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false)
        let reopened = ScreenshotShelfStore(directory: root)
        XCTAssertEqual(reopened.entries, [entry])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.fileSystemPath).filter { $0.hasPrefix(".pending-") }, [])
        XCTAssertEqual(try stored(root), [entry.id.uuidString])
    }

    func testCatalogRemovesDeletedAndCorruptEntryFilesOnLaunch() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root)
        store.enqueue(try image())
        await store.waitForWrites()
        let valid = try XCTUnwrap(store.entries.first)
        let deleted = root.appending(path: ".deleted-\(UUID().uuidString)")
        let empty = root.appending(path: ScreenshotShelfStore.fileName(date: Date(), id: UUID(), extension: "png"))
        let unlabeled = root.appending(path: ScreenshotShelfStore.fileName(date: Date(), id: UUID(), extension: "png"))
        try Data().write(to: deleted)
        try Data().write(to: empty)
        try Data(contentsOf: valid.file).write(to: unlabeled)
        let unrelated = root.appending(path: "Notes.txt")
        try Data("kept".utf8).write(to: unrelated)

        let reopened = ScreenshotShelfStore(directory: root)
        XCTAssertEqual(reopened.entries, [valid])
        XCTAssertEqual(Set(try stored(root)), [valid.id.uuidString, "Notes.txt"],
                       "Empty or unlabeled entry files are removed; files the shelf did not name are left alone.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: deleted.fileSystemPath))
    }

    func testOldFolderPerScreenshotLayoutIsRemovedOnLaunchWithoutTouchingCurrentEntries() async throws {
        let root = try directory()
        let legacy = root.appending(path: "Screenshots", directoryHint: .isDirectory)
        let catalog = root.appending(path: "Shelf", directoryHint: .isDirectory)
        let store = ScreenshotShelfStore(directory: catalog)
        store.enqueue(try image())
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        let folder = legacy.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: entry.file, to: folder.appending(path: "Image.png"))
        try JSONSerialization.data(withJSONObject: ["date": 0, "size": [12, 8]]).write(to: folder.appending(path: "Record.json"))

        let relaunched = ScreenshotShelfStore(directory: catalog, legacyDirectory: legacy)
        XCTAssertEqual(relaunched.entries, [entry], "Old screenshots are not carried over.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.fileSystemPath))
    }

    /// A small animated GIF, or arbitrary bytes standing in for an MP4.
    func testACopiedRecordingOffersTheAppThatOpensItsVideo() async throws {
        _ = NSApplication.shared
        let video = try recordingFile(.mp4, in: try directory())
        let app = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: video), "This Mac opens MP4 files with some app.")
        let store = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 20), freeBytes: plentyOfSpace)
        store.enqueue(recording(video, .mp4))
        await store.waitForWrites()
        let clip = try XCTUnwrap(store.entries.first)
        XCTAssertTrue(clip.isCopiedRecording, "Kept by where its file is.")
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        panel.animationsEnabled = false
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let open = try XCTUnwrap(panel.contextMenu(for: clip.id).items.first { $0.tag == ScreenshotShelfPanel.Action.open.rawValue })
        let name = (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension
        XCTAssertEqual(open.title, L10n.format("screenshotShelf.openWith", name), "Named for the video's app, not the shelf's note of it.")
    }

    private func recordingFile(_ format: ScreenRecordingExportFormat, bytes: Int = 4_096, in folder: URL) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
        if format == .gif {
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
            for width in [40, 40] { CGImageDestinationAddImage(destination, try image(width: width, height: 20).raster, nil) }
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        } else {
            try Data(repeating: 7, count: bytes).write(to: url)
        }
        return url
    }

    private func recording(_ url: URL, _ format: ScreenRecordingExportFormat, seconds: Double = 3) -> ScreenshotShelfStore.Recording {
        .init(file: url, format: format, seconds: seconds, pixelSize: CGSize(width: 640, height: 360))
    }

    private var plentyOfSpace: (URL) -> Int64? { { _ in 100 * 1_024 * 1_024 * 1_024 } }

    func testDeliveredRecordingsAreKeptByWhereTheyAreWithoutASecondCopy() async throws {
        let root = try directory(), sources = try directory()
        let store = ScreenshotShelfStore(directory: root, freeBytes: plentyOfSpace)
        let gif = try recordingFile(.gif, in: sources)
        let mp4 = try recordingFile(.mp4, bytes: 400_000, in: sources)
        store.enqueue(recording(gif, .gif, seconds: 1.5))
        await store.waitForWrites()
        store.enqueue(recording(mp4, .mp4), savedFile: mp4)
        await store.waitForWrites()
        store.enqueue(try image())
        await store.waitForWrites()

        XCTAssertEqual(store.entries.map(\.kind), [.screenshot, .recording(.mp4, seconds: 3), .recording(.gif, seconds: 1.5)])
        let (movie, animation) = (store.entries[1], store.entries[2])
        XCTAssertEqual(movie.media.standardizedFileURL, mp4.standardizedFileURL)
        XCTAssertEqual(animation.media.standardizedFileURL, gif.standardizedFileURL)
        XCTAssertLessThan(movie.bytes, 4_096, "The shelf writes only the path, not the video.")
        XCTAssertEqual(movie.savedFile?.standardizedFileURL, mp4.standardizedFileURL)
        XCTAssertFalse(movie.isCopiedRecording)
        XCTAssertTrue(animation.isCopiedRecording)
        XCTAssertEqual(store.pixelDimensions(for: movie.id), CGSize(width: 640, height: 360))
        XCTAssertNil(store.image(for: movie.id), "A recording is never opened as a picture.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.thumbnailURL(for: animation).fileSystemPath),
                      "A GIF gets a cover from its first frame.")
        XCTAssertTrue(ScreenshotShelfStore.deliveredFilename(for: movie).hasSuffix(".mp4"))
        XCTAssertFalse(store.filesAreGone(movie))
        let export = try store.makeDragExport(for: movie.id, temporaryDirectory: directory())
        defer { export.cancel() }
        XCTAssertEqual(try Data(contentsOf: export.stagedFile), try Data(contentsOf: mp4))

        let reopened = ScreenshotShelfStore(directory: root)
        XCTAssertEqual(reopened.entries, store.entries)

        // A saved recording whose file the user removed stays, shown as gone; deleting the entry leaves their files alone.
        try FileManager.default.removeItem(at: mp4)
        reopened.removeExpired()
        XCTAssertTrue(reopened.filesAreGone(try XCTUnwrap(reopened.entries.first { $0.id == movie.id })))
        XCTAssertTrue(reopened.delete(animation.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: gif.fileSystemPath))
    }

    func testCopiedRecordingLeavesWithItsDeliveryFile() async throws {
        let sources = try directory()
        let store = ScreenshotShelfStore(directory: try directory(), freeBytes: plentyOfSpace)
        let early = try recordingFile(.mp4, in: sources), late = try recordingFile(.mp4, in: sources)
        let saved = try recordingFile(.mp4, in: sources)
        for file in [early, late] { store.enqueue(recording(file, .mp4)); await store.waitForWrites() }
        store.enqueue(recording(saved, .mp4), savedFile: saved)
        await store.waitForWrites()
        let group = try XCTUnwrap(store.addGroup(named: "Kept"))
        XCTAssertTrue(store.move(store.entries.map(\.id), to: group.id))
        let (keptSave, lateCopy) = (store.entries[0], store.entries[1])

        try FileManager.default.removeItem(at: early)
        store.removeExpired()
        XCTAssertEqual(store.entries.map(\.id), [keptSave.id, lateCopy.id],
                       "Its delivery file gone, a copy goes too, from a group as well: nothing could bring it back.")
        XCTAssertEqual(store.undoRemoval(), [], "There is nothing to undo.")

        store.removeExpired(at: lateCopy.date.addingTimeInterval(ScreenRecordingTemporaryStore.deliveryRetentionSeconds))
        XCTAssertEqual(store.entries.map(\.id), [keptSave.id], "A day on, a copy goes with the delivery file it points to.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: late.fileSystemPath), "The shelf never removes the file itself.")
        store.removeExpired(at: keptSave.date.addingTimeInterval(30 * 24 * 60 * 60))
        XCTAssertEqual(store.entries.map(\.id), [keptSave.id], "A saved recording stays.")
    }

    func testRecordingsCountWithEverythingElse() async throws {
        let sources = try directory()
        let store = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 2), freeBytes: plentyOfSpace)
        store.enqueue(recording(try recordingFile(.mp4, in: sources), .mp4))
        await store.waitForWrites()
        let recording = try XCTUnwrap(store.entries.first)
        for width in [20, 30] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertFalse(store.entries.contains { $0.id == recording.id }, "The oldest goes, whatever it is.")
    }

    func testRecordingIsSkippedOnlyWhenFreeSpaceIsKnownToBeLow() async throws {
        let sources = try directory()
        var free: Int64? = 1_024
        let store = ScreenshotShelfStore(directory: try directory(), freeBytes: { _ in free })
        let file = try recordingFile(.mp4, bytes: 4_000, in: sources)
        store.enqueue(recording(file, .mp4))
        await store.waitForWrites()
        XCTAssertTrue(store.entries.isEmpty, "A nearly full disk pauses collecting.")
        free = nil
        store.enqueue(recording(file, .mp4))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 1, "Writing a path needs no room for the video.")

        store.setAcceptingWrites(false)
        store.enqueue(recording(file, .mp4))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 1, "A turned-off shelf collects no recordings.")
    }

    func testRecordingCollectedAsItsOwnCopyStillLoads() throws {
        let root = try directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000), id = UUID()
        let file = root.appending(path: ScreenshotShelfStore.fileName(date: date, id: id, extension: "mp4"))
        try Data(repeating: 7, count: 4_096).write(to: file)
        let record = #"{"date":800000000,"size":[640,360],"format":"mp4","seconds":3}"#
        XCTAssertEqual(record.withCString { setxattr(file.fileSystemPath, "com.crissun.seven.shelf", $0, strlen($0), 0, 0) }, 0)

        let entry = try XCTUnwrap(ScreenshotShelfStore(directory: root).entries.first)
        XCTAssertEqual(entry.kind, .recording(.mp4, seconds: 3))
        XCTAssertEqual(entry.media, entry.file, "Collected before recordings were kept by reference, it plays from its own copy.")
        XCTAssertFalse(entry.isCopiedRecording)
    }

    func testRecordingFileWhoseRecordDisagreesWithItsExtensionIsDropped() async throws {
        let root = try directory(), sources = try directory()
        let store = ScreenshotShelfStore(directory: root, freeBytes: plentyOfSpace)
        store.enqueue(recording(try recordingFile(.mp4, in: sources), .mp4))
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        let renamed = entry.file.deletingPathExtension().appendingPathExtension("gif")
        try FileManager.default.moveItem(at: entry.file, to: renamed)
        XCTAssertTrue(ScreenshotShelfStore(directory: root).entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.fileSystemPath))
    }

    func testCopiesHandedToOtherAppsCarryNoShelfRecord() async throws {
        let sources = try directory()
        let saved = sources.appending(path: "Saved Clip.mp4")
        try Data(repeating: 7, count: 2_000).write(to: saved)
        let store = ScreenshotShelfStore(directory: try directory(), freeBytes: plentyOfSpace)
        store.enqueue(recording(saved, .mp4), savedFile: saved)
        await store.waitForWrites()
        store.enqueue(try image(), savedFile: saved)
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 2)
        for entry in store.entries {
            XCTAssertGreaterThan(getxattr(entry.file.fileSystemPath, "com.crissun.seven.shelf", nil, 0, 0, 0), 0)
            let export = try store.makeDragExport(for: entry.id, temporaryDirectory: directory())
            defer { export.cancel() }
            XCTAssertEqual(getxattr(export.stagedFile.fileSystemPath, "com.crissun.seven.shelf", nil, 0, 0, 0), -1,
                           "The record names the saved copy's path, so it stays on the shelf's own file.")
            XCTAssertEqual(try Data(contentsOf: export.stagedFile), try Data(contentsOf: entry.media))
        }
    }

    func testUnreadableEntriesAreKeptForALaterLaunchInsteadOfDiscarded() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root)
        store.enqueue(try image())
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: entry.file.fileSystemPath)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entry.file.fileSystemPath) }
        XCTAssertTrue(ScreenshotShelfStore(directory: root).entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.file.fileSystemPath))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entry.file.fileSystemPath)
        XCTAssertEqual(ScreenshotShelfStore(directory: root).entries, [entry])
    }

    func testClearRemovesEntriesSkippedAsUnreadableAndLeavesFilesTheShelfDidNotName() async throws {
        let root = try directory()
        let catalog = root.appending(path: "Shelf", directoryHint: .isDirectory)
        let thumbnails = root.appending(path: "Thumbnails", directoryHint: .isDirectory)
        let writer = ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails)
        for width in [20, 30] { writer.enqueue(try image(width: width)); await writer.waitForWrites() }
        let hidden = try XCTUnwrap(writer.entries.last)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: hidden.file.fileSystemPath)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: hidden.file.fileSystemPath) }
        let mine = [catalog.appending(path: "Notes.txt"), thumbnails.appending(path: "Notes.txt")]
        let ownFolder = catalog.appending(path: "Kept", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
        for url in mine { try Data("kept".utf8).write(to: url) }

        let store = ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails)
        XCTAssertEqual(store.entries.count, 1, "The unreadable entry is skipped for now.")
        XCTAssertTrue(store.clear())
        XCTAssertFalse(FileManager.default.fileExists(atPath: hidden.file.fileSystemPath), "Clearing also removes the skipped entry.")
        for url in mine + [ownFolder] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.fileSystemPath), url.lastPathComponent) }
        XCTAssertTrue(ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails).entries.isEmpty)
    }

    func testClearAndLaunchLeaveLookalikeNamesAlone() async throws {
        let catalog = try directory(), thumbnails = try directory()
        let store = ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails)
        store.enqueue(try image())
        await store.waitForWrites()
        let id = UUID()
        let lookalike = catalog.appending(path: "Notes-\(id.uuidString).png")
        let folder = catalog.appending(path: ScreenshotShelfStore.fileName(date: Date(), id: id, extension: "png"))
        let note = thumbnails.appending(path: ".pending-notes.txt")
        try Data("kept".utf8).write(to: lookalike)
        try FileManager.default.createDirectory(at: folder.appending(path: "Inner"), withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: note)

        XCTAssertEqual(ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails).entries.count, 1)
        XCTAssertTrue(store.clear())
        XCTAssertTrue(store.entries.isEmpty)
        for url in [lookalike, folder.appending(path: "Inner"), note] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.fileSystemPath), url.lastPathComponent)
        }
    }

    func testThumbnailsAreRemovedWhenTheShelfFolderIsGone() async throws {
        let root = try directory(), thumbnails = try directory()
        let catalog = root.appending(path: "Shelf", directoryHint: .isDirectory)
        let store = ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails)
        store.enqueue(try image())
        await store.waitForWrites()
        try FileManager.default.removeItem(at: catalog)
        _ = ScreenshotShelfStore(directory: catalog, thumbnails: thumbnails)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: thumbnails.fileSystemPath), [])
    }

    func testLaunchRemovesThumbnailsWhoseEntriesAreGone() async throws {
        let root = try directory(), thumbnails = try directory()
        let store = ScreenshotShelfStore(directory: root, thumbnails: thumbnails)
        store.enqueue(try image())
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        let orphan = thumbnails.appending(path: "\(UUID().uuidString).png")
        let partial = thumbnails.appending(path: ".pending-\(UUID().uuidString).png")
        for url in [orphan, partial] { try Data([1]).write(to: url) }
        _ = ScreenshotShelfStore(directory: root, thumbnails: thumbnails)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: thumbnails.fileSystemPath),
                       [store.thumbnailURL(for: entry).lastPathComponent])
    }

    func testPurgedThumbnailIsDrawnAgainFromTheEntryFile() async throws {
        let store = ScreenshotShelfStore(directory: try directory(), thumbnails: try directory())
        store.enqueue(try image(width: 800, height: 400, noise: true))
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        try FileManager.default.removeItem(at: store.thumbnailURL(for: entry))
        let restored = await store.restoreThumbnail(for: entry)
        XCTAssertEqual(restored, store.thumbnailURL(for: entry))
        let thumbnail = try XCTUnwrap(NSImage(contentsOf: try XCTUnwrap(restored)).flatMap(ScreenshotSaving.cgImage))
        XCTAssertEqual(max(thumbnail.width, thumbnail.height), 512)
        XCTAssertTrue(store.delete(entry.id))
        let afterDelete = await store.restoreThumbnail(for: entry)
        XCTAssertNil(afterDelete, "A deleted entry has nothing to draw from.")
    }

    func testSavedFileSurvivesRelaunchAndRecordsWithoutOneStillLoad() async throws {
        let root = try directory()
        let saved = try directory().appending(path: "Saved Shot.png")
        try Data([1]).write(to: saved)
        let store = ScreenshotShelfStore(directory: root)
        store.enqueue(try image(), savedFile: saved)
        await store.waitForWrites()
        store.enqueue(try image())
        await store.waitForWrites()
        let (copied, savedEntry) = (store.entries[0], store.entries[1])
        XCTAssertEqual(savedEntry.savedFile?.standardizedFileURL, saved.standardizedFileURL)
        XCTAssertNil(copied.savedFile)

        let reopened = ScreenshotShelfStore(directory: root)
        XCTAssertEqual(reopened.entries, store.entries)
        XCTAssertNotNil(reopened.existingSavedFile(for: savedEntry.id))
        try FileManager.default.removeItem(at: saved)
        XCTAssertNil(reopened.existingSavedFile(for: savedEntry.id), "A moved or deleted save is not offered.")
    }

    func testTheMenuOpensACopyAndHandsTextToSeven() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        XCTAssertTrue(store.add(ScreenshotShelfClip(text: "bonjour")))
        let (text, picture) = (store.entries[0], store.entries[1])
        var pinned = 0, translated: [String] = [], opened: [URL] = []
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in pinned += 1 },
                                         translateText: { translated.append($0) }, openFiles: { opened += $0 }, didDismiss: {})
        panel.animationsEnabled = false
        panel.quickLook.presentsPanel = false
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)
        XCTAssertEqual(actionGroups(in: panel.contextMenu(for: text.id)), [[.copy], [.translate, .pin], [.move], [.preview, .share], [.delete]])

        activate(.open, from: panel.contextMenu(for: picture.id))
        let copy = try XCTUnwrap(opened.first)
        XCTAssertNotEqual(copy, picture.file, "Editing what opens must leave the shelf's own file alone.")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: picture.file))

        panel.show(on: screen, position: .top)
        activate(.translate, from: panel.contextMenu(for: text.id))
        XCTAssertEqual(translated, ["bonjour"])
        panel.show(on: screen, position: .top)
        activate(.pin, from: panel.contextMenu(for: text.id))
        XCTAssertEqual(pinned, 1, "A text pins as a picture of itself.")
        panel.show(on: screen, position: .top)
        activate(.preview, from: panel.contextMenu(for: text.id))
        XCTAssertEqual(panel.previewedID, text.id)
    }

    func testCardMenuShowsTheSavedCopyInFinderOrElseTheArchivedImage() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        let saved = try directory().appending(path: "Saved Screenshot.png")
        try Data([1]).write(to: saved)
        store.enqueue(try image(), savedFile: saved)
        store.enqueue(try image())
        await store.waitForWrites()
        let (id, savedID) = (store.entries[0].id, store.entries[1].id)
        var revealed: [URL] = []
        var translated = 0
        _ = NSApplication.shared
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, translateImage: { _ in translated += 1 },
                                         revealFile: { revealed.append(contentsOf: $0) }, didDismiss: {})
        panel.animationsEnabled = false
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)
        XCTAssertEqual(actionGroups(in: panel.contextMenu(for: id)),
                       [[.copy, .open], [.edit, .pin, .recognize, .translate], [.move], [.preview, .share, .reveal], [.delete]])
        XCTAssertEqual(panel.contextMenu(for: id).items.first { $0.tag == ScreenshotShelfPanel.Action.recognize.rawValue }?.title, "OCR")

        activate(.reveal, from: panel.contextMenu(for: savedID))
        XCTAssertEqual(revealed.last?.lastPathComponent, "Saved Screenshot.png")
        XCTAssertFalse(panel.isVisible, "Finder comes forward, so the shelf closes.")

        // Never saved, or the saved copy is gone: the archived PNG is shown instead.
        try FileManager.default.removeItem(at: saved)
        for entry in [id, savedID] {
            panel.show(on: screen, position: .top)
            activate(.reveal, from: panel.contextMenu(for: entry))
            XCTAssertEqual(revealed.last, store.entries.first { $0.id == entry }?.file)
            XCTAssertTrue(revealed.last?.lastPathComponent.hasSuffix("-\(entry.uuidString).png") == true)
        }

        panel.show(on: screen, position: .top)
        activate(.translate, from: panel.contextMenu(for: id))
        XCTAssertEqual(translated, 1)
        XCTAssertFalse(panel.isVisible)
    }

    func testClearInvalidatesAlreadyPreparedWriteAndDropsWaitingWrite() async throws {
        let root = try directory()
        let gate = ScreenshotShelfWriteGate()
        let store = ScreenshotShelfStore(directory: root) { image, stage, limit in
            let bytes = try await ScreenshotShelfStore.prepare(image, stage: stage, limit: limit)
            await gate.holdPreparedWrite()
            return bytes
        }
        let fixture = try image()
        store.enqueue(fixture)
        await gate.waitUntilPrepared()
        store.enqueue(fixture)
        XCTAssertTrue(store.clear())
        await gate.release()
        await store.waitForWrites()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.fileSystemPath), [])
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testTurningRecentScreenshotsOffKeepsRecordsButStopsCollectingAndOpening() async throws {
        _ = NSApplication.shared
        let app = try application(in: directory())
        let prefs = app.screenshotShelfPreferences
        let store = prefs.store
        store.enqueue(try image())
        await store.waitForWrites()
        let original = store.entries
        defer { app.hideScreenshotShelf() }
        app.startScreenshotShelf()
        defer { app.screenshotShelfEdgeWatcher.stop() }
        app.toggleScreenshotShelf()
        XCTAssertTrue(app.screenshotShelfPanel?.isVisible == true)

        XCTAssertTrue(app.screenshotShelfEdgeWatcher.isMonitoring)
        let shortcut = prefs.shortcut
        defer { shortcut.stop() }
        XCTAssertTrue(shortcut.update(KeyboardShortcut(keyCode: UInt32(kVK_F19), carbonModifiers: UInt32(controlKey | optionKey | cmdKey),
                                                       keyLabel: "F19")))
        XCTAssertTrue(shortcut.isRegistered)

        prefs.isEnabled = false
        XCTAssertNil(app.screenshotShelfPanel, "Turning it off closes and releases the shelf panel.")
        XCTAssertFalse(shortcut.isRegistered, "The shortcut goes back to other apps while the shelf is off.")
        XCTAssertFalse(app.screenshotShelfEdgeWatcher.isMonitoring, "No pointer monitor runs for a feature that is off.")
        app.toggleScreenshotShelf()
        XCTAssertFalse(app.screenshotShelfPanel?.isVisible == true)
        XCTAssertFalse(app.screenshotShelfEdgeWatcher.canOpen())
        store.enqueue(try image())
        await store.waitForWrites()
        XCTAssertEqual(store.entries, original, "Existing screenshots stay; new ones are not collected.")
        XCTAssertFalse(original.isEmpty)

        prefs.isEnabled = true
        XCTAssertTrue(app.screenshotShelfEdgeWatcher.isMonitoring)
        XCTAssertTrue(shortcut.isRegistered)
        app.toggleScreenshotShelf()
        XCTAssertTrue(app.screenshotShelfPanel?.isVisible == true)
    }

    func testAShelfShortcutSavedByAnEarlierReleaseComesBack() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let saved = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_S), carbonModifiers: UInt32(controlKey | optionKey), keyLabel: "S")
        defaults.set(try JSONEncoder().encode(saved), forKey: "screenshotShelf.hotKey.v1")
        let prefs = ScreenshotShelfPreferences(store: ScreenshotShelfStore(directory: try directory()), defaults: defaults)
        XCTAssertTrue(prefs.shortcut.isEnabled)
        XCTAssertEqual(prefs.shortcut.shortcut, saved)
        let fresh = ScreenshotShelfPreferences(store: ScreenshotShelfStore(directory: try directory()),
                                               defaults: try XCTUnwrap(isolatedDefaults()))
        XCTAssertFalse(fresh.shortcut.isEnabled, "There is no shortcut until one is recorded.")
    }

    func testArchiveIsIsolatedByApplicationVariant() async throws {
        let root = try directory()
        let variant = AppDataPaths.variant(bundleIdentifier: "\(AppDataPaths.bundleIdentifier).shelf")
        let release = ScreenshotShelfStore(directory: ScreenshotShelfStore.directory(home: root, variant: nil))
        let preview = ScreenshotShelfStore(directory: ScreenshotShelfStore.directory(home: root, variant: variant))
        preview.enqueue(try image())
        await preview.waitForWrites()
        XCTAssertTrue(release.entries.isEmpty)
        XCTAssertEqual(preview.entries.count, 1)
        XCTAssertTrue(ScreenshotShelfStore(directory: ScreenshotShelfStore.directory(home: root, variant: nil)).entries.isEmpty)
    }

    func testShelfDismissesAfterPointerEntersThenLeaves() async throws {
        _ = NSApplication.shared
        let store = ScreenshotShelfStore(directory: try directory())
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, didDismiss: {})
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.animationsEnabled = false
        panel.show(on: screen, position: .top)
        var pointer = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        var pointerReads = 0
        panel.pointerLocation = {
            pointerReads += 1
            return pointer
        }
        // Wait until the live hover timer samples the pointer inside the shelf and arms dismissal.
        let enterDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while pointerReads < 2, ContinuousClock.now < enterDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertGreaterThanOrEqual(pointerReads, 2, "Hover timer should sample the pointer inside the shelf.")
        XCTAssertTrue(panel.isVisible)
        pointer = CGPoint(x: panel.frame.midX, y: panel.frame.minY - 50)
        let dismissDeadline = ContinuousClock.now.advanced(by: .seconds(2.5))
        while panel.isVisible, ContinuousClock.now < dismissDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(panel.isVisible, "Leaving the shelf without changing key window should dismiss it.")
    }

    func testManualOpenWaitsForEntryAndEdgeOpenKeepsTheMenuBarCorridor() throws {
        let panel = try makePanel()
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        var pointer = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        panel.pointerLocation = { pointer }
        panel.show(on: screen, position: .top)
        let now = ContinuousClock.now
        panel.updatePointerDismissal(at: now)
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(1)))
        XCTAssertTrue(panel.isVisible)
        panel.dismiss()

        pointer = CGPoint(x: screen.frame.midX, y: screen.frame.maxY - 1)
        panel.show(on: screen, position: .top, fromEdge: true)
        panel.updatePointerDismissal(at: now)
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(1)))
        XCTAssertTrue(panel.isVisible)

        pointer = CGPoint(x: panel.frame.midX, y: panel.frame.minY - 30)
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(2)))
        panel.updatePointerDismissal(at: now.advanced(by: .milliseconds(2399)))
        XCTAssertTrue(panel.isVisible)
        panel.updatePointerDismissal(at: now.advanced(by: .milliseconds(2400)))
        XCTAssertFalse(panel.isVisible)
    }

    func testOutsideClickDismissesManualOpenBeforePointerEnters() throws {
        let panel = try makePanel()
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.pointerLocation = { CGPoint(x: screen.frame.midX, y: screen.frame.midY) }
        panel.show(on: screen, position: .top)
        panel.handleOutsideClick()
        XCTAssertFalse(panel.isVisible)
    }

    func testMenuDragAndClearConfirmationHoldOpenOutsideTheShelf() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top, fromEdge: true)
        let outside = CGPoint(x: panel.frame.midX, y: panel.frame.minY - 40)
        panel.pointerLocation = { outside }
        let now = ContinuousClock.now
        func waitOutside(from offset: Int) {
            panel.updatePointerDismissal(at: now.advanced(by: .seconds(offset)))
            panel.updatePointerDismissal(at: now.advanced(by: .seconds(offset + 1)))
            XCTAssertTrue(panel.isVisible)
        }
        panel.trackContextMenu { waitOutside(from: 0) }
        let export = try XCTUnwrap(panel.beginDragExport(for: id))
        waitOutside(from: 2)
        panel.endDrag(accepted: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.stagedFile.fileSystemPath))
        let clearMenu = panel.contextMenu(for: nil)
        clearMenu.performActionForItem(at: clearMenu.numberOfItems - 1)
        let sheet = try XCTUnwrap(panel.attachedSheet)
        waitOutside(from: 4)
        panel.endSheet(sheet, returnCode: .cancel)
        XCTAssertEqual(store.entries.count, 1)
    }

    func testClickCopiesThenDismissesAndArrowKeysOnlyMoveFocus() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        let first = try image()
        let second = try image(width: 40)
        store.enqueue(first)
        store.enqueue(second)
        await store.waitForWrites()
        var copied: [CGSize] = []
        let dismissed = expectation(description: "Copy feedback ends and the shelf closes")
        let panel = try makePanel(store: store, copy: { copied.append($0.size); return true },
                                  didDismiss: { dismissed.fulfill() })
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        try press(124, on: panel)
        XCTAssertTrue(copied.isEmpty)

        let collection = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(panel.contentView))
            .compactMap { $0 as? NSCollectionView }.first)
        collection.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(collection.item(at: IndexPath(item: 0, section: 0)) as? ScreenshotShelfCard)
        let tile = try XCTUnwrap(card.tile)
        let point = tile.convert(CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        panel.sendEvent(down)
        panel.sendEvent(up)
        XCTAssertEqual(copied, [second.size])
        XCTAssertTrue(panel.isVisible)
        await fulfillment(of: [dismissed], timeout: 2)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(store.entries.count, 2)
    }

    func testPastingOnClickIsSavedOnlyOnceThePermissionIsGiven() throws {
        let name = "ScreenshotShelfTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ScreenshotShelfStore(directory: try directory())
        let preferences = ScreenshotShelfPreferences(store: store, defaults: defaults)
        func saved() -> ScreenshotShelfClick { ScreenshotShelfPreferences(store: store, defaults: defaults).click }

        var granted: (() -> Void)?
        preferences.chooseClick(.paste, isTrusted: false) { granted = $0 }
        XCTAssertEqual(preferences.click, .copy, "Cancelling, or leaving System Settings without granting, saves nothing.")
        XCTAssertEqual(saved(), .copy)
        try XCTUnwrap(granted)()
        XCTAssertEqual(preferences.click, .paste)
        XCTAssertEqual(saved(), .paste)

        preferences.dropPasteWithoutPermission(isTrusted: true)
        XCTAssertEqual(preferences.click, .paste)
        preferences.dropPasteWithoutPermission(isTrusted: false)
        XCTAssertEqual(saved(), .copy)
        preferences.chooseClick(.paste, isTrusted: true) { _ in XCTFail("Nothing to ask for.") }
        XCTAssertEqual(saved(), .paste)

        // System Settings can stay open, and the permission be given long after the user changed their mind.
        for changeOfMind in [ScreenshotShelfClick.copy, .paste] {
            preferences.chooseClick(.paste, isTrusted: false) { granted = $0 }
            preferences.chooseClick(changeOfMind, isTrusted: false) { _ in }
            try XCTUnwrap(granted)()
            XCTAssertEqual(saved(), .copy, "\(changeOfMind) then cancelled")
        }
    }

    func testOnlyAPlainClickPastesAndAKeptOpenShelfStaysWithoutTheKeyboard() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        var copySucceeds = true
        var copies = 0
        var pastes = 0
        let panel = try makePanel(store: store, copy: { _ in copies += 1; return copySucceeds })
        defer { panel.dismiss() }
        panel.pastesOnClick = { true }
        panel.pasteCopied = { _, _ in
            XCTAssertEqual(copies, pastes + 1, "Copying comes first.")
            pastes += 1
        }
        let screen = try XCTUnwrap(NSScreen.main)
        for (key, modifiers) in [(UInt16(36), NSEvent.ModifierFlags()), (8, .command)] {
            panel.show(on: screen, position: .top)
            try press(key, on: panel, modifiers: modifiers, characters: key == 8 ? "c" : "")
            XCTAssertEqual(copies, 1)
            XCTAssertEqual(pastes, 0)
            copies = 0
            panel.dismiss()
        }

        panel.show(on: screen, position: .top)
        panel.handleClick(on: id, modifiers: .command)
        XCTAssertEqual(pastes, 0)
        copySucceeds = false
        panel.handleClick(on: id, modifiers: [])
        XCTAssertEqual(pastes, 0, "Nothing new to paste.")
        XCTAssertTrue(panel.isPresented)

        copySucceeds = true
        copies = 0
        panel.toggleKeepOpen()
        panel.handleClick(on: id, modifiers: [])
        XCTAssertEqual(pastes, 1)
        XCTAssertTrue(panel.isPresented)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        try await Task.sleep(for: Design.ScreenshotShelf.feedbackDelay + .milliseconds(200))
        XCTAssertTrue(panel.isVisible)

        // Clicks are ignored until the checkmark is gone, which a busy Mac can delay; let go sooner, the shelf would close with it.
        for _ in 0..<60 where pastes == 1 {
            panel.handleClick(on: id, modifiers: [])
            if pastes == 1 { try await Task.sleep(for: .milliseconds(50)) }
        }
        panel.toggleKeepOpen()
        XCTAssertEqual(pastes, 2)
        XCTAssertTrue(panel.isPresented, "The checkmark shows before the shelf closes.")
        XCTAssertFalse(panel.isKeyWindow, "Pasting does not wait for the shelf to close.")
        let points = stride(from: 5, to: panel.frame.width, by: 10).flatMap { x in
            stride(from: 5, to: panel.frame.height, by: 10).map { CGPoint(x: x, y: $0) }
        }.filter { panel.entryID(atWindowPoint: $0) == id }
        let point = try XCTUnwrap(points.isEmpty ? nil : points[points.count / 2])
        // A click count of 1: AppKit gives the panel the keyboard for a separate click, not for the second of a double click.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        XCTAssertFalse(panel.isKeyWindow, "A second click leaves the keyboard where the paste is going.")
        XCTAssertEqual(pastes, 2, "A second click means the same paste.")
        for _ in 0..<60 where panel.isPresented { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(panel.isPresented)
    }

    func testPinnedImagesNeitherTakeNorKeepTheKeyboardFromAPaste() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        let screen = try XCTUnwrap(NSScreen.main)
        for pinWasClickedLast in [false, true] {
            let panel = try makePanel(store: store, copy: { _ in true })
            let controller = ScreenshotPinWindowController(image: NSImage(size: CGSize(width: 100, height: 80)),
                                                           preferences: ScreenshotPinPreferences())
            defer { panel.dismiss(); controller.close() }
            let pin = try XCTUnwrap(controller.window)
            pin.orderFrontRegardless()
            if pinWasClickedLast {
                pin.makeKey()
                guard NSApp.keyWindow === pin else { throw XCTSkip("This test host cannot hand key focus between windows.") }
            }
            panel.keyboardOwner = { 20 }
            panel.frontmostPID = { 10 }
            panel.pastesOnClick = { true }
            var targets: [NSWindow?] = []
            panel.pasteCopied = { window, _ in targets.append(window) }
            panel.show(on: screen, position: .top)
            guard panel.isKeyWindow else { throw XCTSkip("This test host cannot hand key focus between windows.") }
            // AppKit offers the keyboard to any panel that would take it as soon as the shelf's stand-in goes.
            var pinWouldTakeKeyboard: [Bool] = []
            let observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { pinWouldTakeKeyboard.append(pin.canBecomeKey) }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            panel.handleClick(on: id, modifiers: [])

            XCTAssertFalse(pinWouldTakeKeyboard.isEmpty)
            XCTAssertFalse(pinWouldTakeKeyboard.contains(true), "The keyboard is on its way to the app in front.")
            XCTAssertNil(NSApp.keyWindow)
            XCTAssertEqual(targets.count, 1)
            XCTAssertNil(targets.first ?? nil, "A pin takes no paste, so it goes to the app in front.")
            XCTAssertEqual(panel.keyboardSource, pinWasClickedLast ? 10 : 20, "After a pin only the app in front will do.")
            XCTAssertTrue(pin.canBecomeKey, "Clicking the pin gives it the keyboard as before.")
        }
    }

    func testReturnAndCommandCCopyTheKeyboardFocusedCard() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        let older = try image()
        let newer = try image(width: 40)
        store.enqueue(older)
        store.enqueue(newer)
        await store.waitForWrites()
        var copied: [CGSize] = []
        let panel = try makePanel(store: store, copy: { copied.append($0.size); return true })
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .left)
        try press(124, on: panel)
        try press(125, on: panel)
        try press(36, on: panel)
        XCTAssertEqual(copied, [older.size], "A side column moves focus with the up and down arrows only.")
        panel.dismiss()

        panel.show(on: screen, position: .top)
        try press(8, on: panel, modifiers: .command, characters: "c")
        XCTAssertEqual(copied, [older.size, newer.size])
    }

    func testShelfDragExposesReadablePNGToFileURLReceivers() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        let export = try store.makeDragExport(for: id, temporaryDirectory: directory())
        defer { export.cancel() }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects([export.pasteboardWriter()]))
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let received = try XCTUnwrap(files?.first, "The drag pasteboard must contain a local PNG file URL.")
        XCTAssertEqual(files?.count, 1)
        XCTAssertTrue(received.isFileURL)
        XCTAssertEqual(received.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: received), try Data(contentsOf: export.stagedFile))
    }

    func testSuccessfulDragDismissesAndFileURLSurvivesHistoryDeletionUntilExpiry() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root.appending(path: "History"))
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .right)
        var export = try panel.beginDragExport(for: id, temporaryDirectory: root)
        let file = try XCTUnwrap(export?.stagedFile)
        let bytes = try Data(contentsOf: file)
        panel.endDrag(accepted: true)
        export = nil
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(store.delete(id))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        ScreenshotTemporaryDirectory.removeExpired(from: root, now: Date().addingTimeInterval(23 * 60 * 60))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        ScreenshotTemporaryDirectory.removeExpired(from: root, now: Date().addingTimeInterval(25 * 60 * 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.fileSystemPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "History").fileSystemPath))
    }

    func testShelfEditAndOCRReuseExistingWindowsWithoutArchivingTheOpen() async throws {
        _ = NSApplication.shared
        let app = try application(in: directory())
        let store = app.screenshotShelfPreferences.store
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in },
                                        editImage: { app.editScreenshotFromShelf($0) },
                                        recognizeImage: { app.showScreenshotOCR($0) }, didDismiss: {})
        panel.animationsEnabled = false
        defer { panel.dismiss(); app.ocrWindowController?.close(); app.screenshotEditors.forEach { $0.close() } }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)
        try XCTUnwrap(tile(for: 0, in: panel)).onEdit()
        let editor = try XCTUnwrap(app.screenshotEditors.last)
        XCTAssertTrue(editor.window?.isVisible == true)
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.id), [id])
        editor.close()

        panel.show(on: screen, position: .top)
        activate(.recognize, from: panel.contextMenu(for: id))
        XCTAssertNotNil(app.ocrWindowController)
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.id), [id])
    }

    func testDeleteDoesNotConfirmAndEmptyAreaClearRequiresConfirmation() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        let fixture = try image()
        store.enqueue(fixture)
        store.enqueue(fixture)
        await store.waitForWrites()
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let id = try XCTUnwrap(store.entries.first?.id)
        try XCTUnwrap(tile(for: 0, in: panel)).onDelete()
        XCTAssertNil(panel.attachedSheet)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertFalse(store.entries.contains { $0.id == id })

        let clearMenu = panel.contextMenu(for: nil)
        clearMenu.performActionForItem(at: clearMenu.numberOfItems - 1)
        let sheet = try XCTUnwrap(panel.attachedSheet)
        XCTAssertEqual(store.entries.count, 1)
        panel.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        await Task.yield()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(try XCTUnwrap(panel.contextMenu(for: nil).items.last).isEnabled)
    }

    func testDeletionsUndoOneAtATimeInTheirOldPlacesAndNotAfterRelaunchOrClearing() async throws {
        let folder = try directory()
        let store = ScreenshotShelfStore(directory: folder, limits: .init(count: 4))
        for width in [20, 30, 40, 50] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let all = store.entries
        let content = try all.map { try Data(contentsOf: $0.file) }
        XCTAssertEqual(store.remove([all[1].id, all[3].id]), 2)
        XCTAssertEqual(store.remove([all[0].id]), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: all[1].file.fileSystemPath))
        XCTAssertEqual(store.undoRemoval(), [all[0].id])
        XCTAssertEqual(Set(store.undoRemoval()), [all[1].id, all[3].id])
        XCTAssertEqual(store.entries, all)
        XCTAssertEqual(try store.entries.map { try Data(contentsOf: $0.file) }, content)
        XCTAssertTrue(store.undoRemoval().isEmpty)

        // The shelf filled up meanwhile: the undo costs no other entry until something new arrives.
        XCTAssertEqual(store.remove([all[3].id]), 1)
        store.enqueue(try image(width: 60))
        await store.waitForWrites()
        XCTAssertEqual(store.undoRemoval(), [all[3].id])
        XCTAssertEqual(store.entries.count, 5)
        store.enqueue(try image(width: 70))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 4)

        XCTAssertEqual(store.remove([store.entries[0].id]), 1)
        store.stopPendingWrites()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.fileSystemPath).filter { $0.hasPrefix(".deleted-") }.isEmpty,
                      "Quitting removes what was deleted for good.")
        let relaunched = ScreenshotShelfStore(directory: folder, limits: .init(count: 4))
        XCTAssertEqual(relaunched.entries.count, 3)
        XCTAssertEqual(relaunched.remove([relaunched.entries[0].id]), 1)
        XCTAssertTrue(relaunched.clear())
        XCTAssertFalse(relaunched.canUndoRemoval)
        XCTAssertTrue(relaunched.undoRemoval().isEmpty)
    }

    func testEntriesPastTheirLifetimeGoEvenWhileTheShelfIsOff() async throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let preferences = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertEqual(preferences.retentionDays, 0)
        let day: TimeInterval = 24 * 60 * 60
        let later = Date().addingTimeInterval(day + 60)
        store.removeExpired(at: later)
        XCTAssertEqual(store.entries.count, 2, "Nothing goes by itself unless chosen.")

        preferences.retentionDays = 1
        XCTAssertEqual(store.entriesBeyond(lifetime: day), 0)
        XCTAssertEqual(store.entriesBeyond(lifetime: day, at: later), 2)
        XCTAssertEqual(ScreenshotShelfPreferences(store: store, defaults: defaults).retentionDays, 1)
        preferences.isEnabled = false
        XCTAssertEqual(store.remove([store.entries[0].id]), 1)
        store.removeExpired(at: later)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(store.canUndoRemoval, "What expired cannot come back.")
    }

    func testCardsSlideAlongTheRowIntoAnOrderBothStylesShare() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30, 40, 50] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let ids = store.entries.map(\.id)
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        var saved: [[UUID]] = []
        panel.didReorder = { saved.append($0) }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        panel.contentView?.layoutSubtreeIfNeeded()
        let surface = try XCTUnwrap(panel.contentView.flatMap { screenshotDescendants(of: $0) }?.compactMap { $0 as? ScreenshotShelfSurface }.first)
        let collection = try XCTUnwrap(surface.scroll.documentView as? NSCollectionView)
        let first = try XCTUnwrap(tile(for: 0, in: panel)), third = try XCTUnwrap(tile(for: 2, in: panel))
        let grab = surface.convert(CGPoint(x: first.bounds.midX, y: first.bounds.midY), from: first)
        let goal = surface.convert(CGPoint(x: third.bounds.midX, y: third.bounds.midY), from: third)
        let slide = ScreenshotShelfCardSlide(tile: first, grab: grab, surface: surface, collection: collection)
        XCTAssertEqual(slide.follow(grab), 0)
        XCTAssertEqual(slide.follow(goal), 2)
        XCTAssertFalse(slide.isTornOff(at: goal))
        XCTAssertTrue(slide.isTornOff(at: CGPoint(x: goal.x, y: goal.y + Design.ScreenshotShelf.slideTearDistance)))
        slide.finish(over: nil, animated: false) {}

        panel.commitOrder()
        XCTAssertTrue(saved.isEmpty, "A card put back where it was changes nothing.")
        panel.moveCard(ids[0], to: 2)
        panel.commitOrder()
        let moved = [ids[1], ids[2], ids[0], ids[3]]
        XCTAssertEqual(saved, [moved])
        XCTAssertEqual(store.entries.map(\.id), ids, "Limits still go by age.")
        panel.dismiss()

        let line = ScreenshotShelfPanel(store: store, style: .clothesline, pinImage: { _ in }, didDismiss: {})
        line.animationsEnabled = false
        line.order = moved
        defer { line.dismiss() }
        line.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let view = try XCTUnwrap(line.contentView?.subviews.compactMap { $0 as? ScreenshotClotheslineView }.first)
        XCTAssertEqual(view.motion.pegs.map(\.id), moved)
    }

    func testDraggingACardAlongTheRowSlidesItAndAcrossTakesItOut() throws {
        for isVertical in [false, true] {
            let tile = ScreenshotShelfTile(frame: CGRect(origin: .zero, size: Design.ScreenshotShelf.cardSize))
            tile.slidesVertically = isVertical
            var events: [String] = []
            tile.onSlide = { _, _ in events.append("slide") }
            tile.onDrag = { _, _ in events.append("drag") }
            for end in [CGPoint(x: 60, y: 42), CGPoint(x: 42, y: 60)] {
                tile.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 40, y: 40)))
                tile.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
            }
            XCTAssertEqual(events, isVertical ? ["drag", "slide"] : ["slide", "drag"])
        }
    }

    func testASharedCopyIsKeptOnlyOnceSomethingWasChosen() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        var results: [Bool] = []
        for chooses in [false, true] {
            let exports = try store.makeExports(for: store.entries.map(\.id))
            let files = exports.map(\.stagedFile)
            defer { files.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
            let session = ScreenshotShelfShareSession(exports: exports) { results.append($0) }
            let picker = NSSharingServicePicker(items: files)
            let service = NSSharingService(title: "Test", image: NSImage(), alternateImage: nil) {}
            session.sharingServicePicker(picker, didChoose: chooses ? service : nil)
            session.cancel()
            XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.fileSystemPath) }, [chooses, chooses])
        }
        XCTAssertEqual(results, [false, true])
    }

    func testLowSpaceGivesUpUndoBeforeSkippingAScreenshot() async throws {
        let folder = try directory()
        let store = ScreenshotShelfStore(directory: folder, freeBytes: { url in
            let held = (try? FileManager.default.contentsOfDirectory(atPath: url.fileSystemPath)) ?? []
            return held.contains { $0.hasPrefix(".deleted-") } ? 0 : .max
        })
        store.enqueue(try image())
        await store.waitForWrites()
        XCTAssertEqual(store.remove([store.entries[0].id]), 1)
        store.enqueue(try image(width: 30))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertFalse(store.canUndoRemoval)
    }

    func testCopyingSeveralEntriesPutsNumberedFilesOnThePasteboardInOrder() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30, 40] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let picked = [store.entries[2], store.entries[0]]
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(ScreenshotShelfPanel.copyToPasteboard(picked, from: store, pasteboard: pasteboard))
        let urls = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, try picked.map { try Data(contentsOf: $0.file) })
        XCTAssertEqual(urls.map { $0.deletingPathExtension().lastPathComponent.suffix(2) }, ["_1", "_2"],
                       "Files of one name would replace each other in a folder.")
    }

    func testModifierClicksBuildAnOrderedSelection() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30, 40, 50] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        await store.waitForWrites()
        let ids = store.entries.map(\.id)
        var copied: [CGSize] = []
        let panel = try makePanel(store: store, copy: { copied.append($0.size); return true })
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)

        panel.handleClick(on: ids[2], modifiers: .command)
        panel.handleClick(on: ids[0], modifiers: .command)
        XCTAssertEqual(panel.selection, [ids[2], ids[0]])
        panel.handleClick(on: ids[3], modifiers: .shift)
        XCTAssertEqual(panel.selection, [ids[2], ids[0], ids[1], ids[3]], "Shift extends from the last picked card.")
        panel.handleClick(on: ids[1], modifiers: .command)
        XCTAssertEqual(panel.selection, [ids[2], ids[0], ids[3]])
        XCTAssertTrue(copied.isEmpty)

        XCTAssertEqual(panel.dragIDs(startingAt: ids[0]), [ids[2], ids[0], ids[3]])
        XCTAssertEqual(panel.dragIDs(startingAt: ids[1]), [ids[1]])
        let grabbed = NSImage(size: CGSize(width: 1, height: 1))
        let pictures = panel.dragImages(for: panel.dragIDs(startingAt: ids[0]), grabbed: ids[0], grabbedImage: grabbed)
        XCTAssertEqual(pictures.map { $0 === grabbed }, [false, true, false], "Each dragged file shows its own picture.")
        XCTAssertFalse(pictures.contains { $0 == nil })
        XCTAssertEqual(panel.contextMenu(for: ids[3]).items.filter { $0.action != nil && $0.submenu == nil }.map(\.title),
                       [L10n.format("screenshotShelf.shareSelected", 3), L10n.format("screenshotShelf.deleteSelected", 3)])
        XCTAssertEqual(actionGroups(in: panel.contextMenu(for: ids[1])),
                       [[.copy, .open], [.edit, .pin, .recognize, .translate], [.move], [.preview, .share, .reveal], [.delete]],
                       "The cards offer the clothesline's menu too, hover buttons or not.")

        try XCTUnwrap(tile(for: 1, in: panel)).onToggleSelection()
        XCTAssertEqual(panel.selection, [ids[2], ids[0], ids[3], ids[1]], "The selection circle picks a card like a Command-click.")
        try XCTUnwrap(tile(for: 1, in: panel)).onToggleSelection()
        XCTAssertTrue(copied.isEmpty)

        panel.handleClick(on: ids[1], modifiers: [])
        XCTAssertTrue(panel.selection.isEmpty)
        XCTAssertEqual(copied.count, 1, "A plain click copies only the clicked card.")
    }

    func testMultiCardDragStagesEveryFileAndCleansUpOnFailureOrCancel() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root.appending(path: "History"))
        for width in [20, 30, 40] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        await store.waitForWrites()
        let ids = store.entries.map(\.id)
        let staging = root.appending(path: "Drag", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)

        XCTAssertThrowsError(try panel.beginDragExports(for: [ids[0], UUID()], temporaryDirectory: staging))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.fileSystemPath).isEmpty)

        panel.handleClick(on: ids[2], modifiers: .command)
        panel.handleClick(on: ids[0], modifiers: .command)
        var exports = try panel.beginDragExports(for: panel.dragIDs(startingAt: ids[0]), temporaryDirectory: staging)
        XCTAssertEqual(exports.count, 2)
        XCTAssertEqual(try exports.map { try Data(contentsOf: $0.stagedFile) },
                       try [ids[2], ids[0]].map { id in try Data(contentsOf: try XCTUnwrap(store.entries.first { $0.id == id }).file) })
        let files = exports.map(\.stagedFile)
        panel.endDrag(accepted: false)
        exports = []
        XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.fileSystemPath) })
        XCTAssertEqual(panel.selection, [ids[2], ids[0]], "A cancelled drag keeps the selection for another try.")

        panel.toggleKeepOpen()
        exports = try panel.beginDragExports(for: panel.dragIDs(startingAt: ids[2]), temporaryDirectory: staging)
        panel.endDrag(accepted: true)
        XCTAssertTrue(exports.allSatisfy { FileManager.default.fileExists(atPath: $0.stagedFile.fileSystemPath) })
        XCTAssertTrue(panel.selection.isEmpty)
        XCTAssertTrue(panel.isVisible, "Keep Open holds the shelf after a drop.")
    }

    func testDeleteKeyConfirmsOnlyForSeveralSelectedCards() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30, 40, 50] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        await store.waitForWrites()
        let ids = store.entries.map(\.id)
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)

        panel.handleClick(on: ids[3], modifiers: .command)
        try press(51, on: panel)
        XCTAssertNil(panel.attachedSheet)
        XCTAssertEqual(store.entries.map(\.id), Array(ids[0...2]))

        panel.handleClick(on: ids[0], modifiers: .command)
        panel.handleClick(on: ids[2], modifiers: .command)
        try press(51, on: panel)
        var sheet = try XCTUnwrap(panel.attachedSheet)
        panel.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        await Task.yield()
        XCTAssertEqual(store.entries.count, 3)

        let menu = panel.contextMenu(for: ids[2])
        menu.performActionForItem(at: menu.numberOfItems - 1)
        sheet = try XCTUnwrap(panel.attachedSheet)
        panel.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        await Task.yield()
        XCTAssertEqual(store.entries.map(\.id), [ids[1]])
        XCTAssertTrue(panel.selection.isEmpty)
    }

    func testBarTrashDeletesTheSelectionOrElseOffersToClear() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for width in [20, 30, 40, 50] { store.enqueue(try image(width: width)); await store.waitForWrites() }
        let ids = store.entries.map(\.id)
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let trash = try XCTUnwrap(panel.contentView.flatMap { screenshotDescendants(of: $0) }?
            .compactMap { $0 as? ScreenshotShelfSurface }.first?.clearButton)
        XCTAssertEqual(trash.accessibilityLabel(), L10n.text("screenshotShelf.clearContext"))

        panel.handleClick(on: ids[0], modifiers: .command)
        panel.handleClick(on: ids[2], modifiers: .command)
        XCTAssertEqual(trash.accessibilityLabel(), L10n.format("screenshotShelf.deleteSelected", Int64(2)))
        trash.performClick(nil)
        var sheet = try XCTUnwrap(panel.attachedSheet, "Several cards are confirmed first, as with the Delete key.")
        panel.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        await Task.yield()
        XCTAssertEqual(store.entries.map(\.id), [ids[1], ids[3]])
        XCTAssertEqual(trash.accessibilityLabel(), L10n.text("screenshotShelf.clearContext"))

        panel.handleClick(on: ids[3], modifiers: .command)
        trash.performClick(nil)
        XCTAssertNil(panel.attachedSheet, "One card goes without a prompt.")
        XCTAssertEqual(store.entries.map(\.id), [ids[1]])

        trash.performClick(nil)
        sheet = try XCTUnwrap(panel.attachedSheet)
        XCTAssertEqual((sheet.contentView.flatMap { screenshotDescendants(of: $0) } ?? [])
            .compactMap { ($0 as? NSTextField)?.stringValue }.contains(L10n.text("screenshotShelf.confirmClear")), true)
        panel.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        await Task.yield()
        XCTAssertEqual(store.entries.map(\.id), [ids[1]])
        XCTAssertTrue(panel.isPresented, "Cancelling leaves the shelf open.")

        trash.performClick(nil)
        sheet = try XCTUnwrap(panel.attachedSheet)
        panel.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        await Task.yield()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(panel.isPresented, "Clearing closes the shelf rather than showing it empty.")
    }

    func testKeepOpenHoldsTheShelfAfterLeavingAndCopying() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try image())
        await store.waitForWrites()
        let id = try XCTUnwrap(store.entries.first?.id)
        var copies = 0
        let panel = try makePanel(store: store, copy: { _ in copies += 1; return true })
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        var pointer = CGPoint(x: screen.frame.midX, y: screen.frame.maxY - 1)
        panel.pointerLocation = { pointer }
        panel.show(on: screen, position: .top, fromEdge: true)
        XCTAssertFalse(panel.keepsOpen)
        panel.toggleKeepOpen()
        XCTAssertTrue(panel.keepsOpen)

        pointer = CGPoint(x: panel.frame.midX, y: panel.frame.minY - 60)
        let now = ContinuousClock.now
        panel.updatePointerDismissal(at: now)
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(2)))
        panel.handleOutsideClick()
        XCTAssertTrue(panel.isVisible)

        panel.handleClick(on: id, modifiers: [])
        try await Task.sleep(for: Design.ScreenshotShelf.feedbackDelay + .milliseconds(200))
        XCTAssertEqual(copies, 1)
        XCTAssertTrue(panel.isVisible)

        panel.toggleKeepOpen()
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(3)))
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(4)))
        XCTAssertFalse(panel.isVisible)
        panel.show(on: screen, position: .top)
        XCTAssertFalse(panel.keepsOpen, "Keep Open lasts for one presentation.")
    }

    private func tile(for item: Int, in panel: ScreenshotShelfPanel) throws -> ScreenshotShelfTile? {
        let collection = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(panel.contentView))
            .compactMap { $0 as? NSCollectionView }.first)
        collection.layoutSubtreeIfNeeded()
        return (collection.item(at: IndexPath(item: item, section: 0)) as? ScreenshotShelfCard)?.tile
    }

    /// The menu's actions between its separators; the move submenu counts as `.move`.
    private func actionGroups(in menu: NSMenu) -> [[ScreenshotShelfPanel.Action]] {
        var groups: [[ScreenshotShelfPanel.Action]] = [[]]
        for item in menu.items {
            if item.isSeparatorItem { groups.append([]); continue }
            if let action = item.submenu == nil ? ScreenshotShelfPanel.Action(rawValue: item.tag) : .move { groups[groups.count - 1].append(action) }
        }
        return groups.filter { !$0.isEmpty }
    }

    private func activate(_ action: ScreenshotShelfPanel.Action, from menu: NSMenu) {
        let index = menu.indexOfItem(withTag: action.rawValue)
        if index >= 0 { menu.performActionForItem(at: index) }
        else { XCTFail("Missing action: \(action)") }
    }

    private func press(_ keyCode: UInt16, on panel: ScreenshotShelfPanel,
                       modifiers: NSEvent.ModifierFlags = [], characters: String = "") throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        panel.sendEvent(event)
    }

    private func makePanel(store: ScreenshotShelfStore? = nil, style: ScreenshotShelfStyle = .cards,
                           bar: ScreenshotShelfBar = .full, copy: ((NSImage) -> Bool)? = nil,
                           didDismiss: @escaping () -> Void = {}) throws -> ScreenshotShelfPanel {
        _ = NSApplication.shared
        let store = try store ?? ScreenshotShelfStore(directory: directory())
        let panel = ScreenshotShelfPanel(store: store, style: style, bar: bar, copyImage: copy, pinImage: { _ in }, didDismiss: didDismiss)
        panel.animationsEnabled = false
        return panel
    }

    func testNotchedDesktopMaximizedWindowAllowsTopEdge() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notchHeight: CGFloat = 38
        let maximized = CGRect(x: 0, y: notchHeight, width: display.width, height: display.height - notchHeight)
        let windows = [windowInfo(layer: .normalWindow, bounds: maximized, pid: 42)]
        XCTAssertFalse(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
            edge: .top, displayBounds: display, windows: windows, presentation: [.autoHideDock], frontmostPID: 42
        ), "A maximized desktop window above an auto-hidden Dock must not block the shelf.")
    }

    func testNativeFullscreenBlocksTopEdgeOnTheForegroundDisplay() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let otherDisplay = display.offsetBy(dx: display.width, dy: 0)
        let windows = [
            windowInfo(layer: .normalWindow, bounds: otherDisplay, pid: 73),
            windowInfo(layer: .normalWindow,
                       bounds: CGRect(x: 0, y: 38, width: display.width / 2, height: display.height - 38), pid: 42),
            windowInfo(layer: .normalWindow, bounds: otherDisplay, pid: 42)
        ]
        XCTAssertTrue(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
            edge: .top, displayBounds: display, windows: windows, presentation: [.fullScreen], frontmostPID: 42
        ))
        XCTAssertFalse(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
            edge: .top, displayBounds: otherDisplay, windows: windows, presentation: [.fullScreen], frontmostPID: 42
        ))
        XCTAssertFalse(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
            edge: .left, displayBounds: display, windows: windows, presentation: [.fullScreen], frontmostPID: 42
        ), "Full-screen apps reserve only the top edge.")
    }

    func testPopupMenuBlocksHoverOnlyOnItsDisplay() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let menu = windowInfo(layer: .popUpMenuWindow, bounds: CGRect(x: 300, y: 36, width: 180, height: 260))
        for edge in [ScreenshotShelfPosition.top, .left, .right] {
            XCTAssertTrue(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
                edge: edge, displayBounds: display, windows: [menu], presentation: [], frontmostPID: nil
            ))
            XCTAssertFalse(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
                edge: edge, displayBounds: display.offsetBy(dx: display.width, dy: 0),
                windows: [menu], presentation: [], frontmostPID: nil
            ))
        }
    }

    func testHoverRemainsSuppressedForOneSecondAfterDismissal() {
        let watcher = ScreenshotShelfEdgeWatcher()
        let dismissedAt = ContinuousClock.now
        watcher.suppressReopen(at: dismissedAt)
        XCTAssertTrue(watcher.isHoverSuppressed(at: dismissedAt))
        XCTAssertTrue(watcher.isHoverSuppressed(at: dismissedAt.advanced(by: .milliseconds(999))))
        let cooldownEnd = dismissedAt.advanced(by: .seconds(1))
        XCTAssertFalse(watcher.isHoverSuppressed(at: cooldownEnd))
        watcher.menuIsTracking = true
        XCTAssertTrue(watcher.isHoverSuppressed(at: cooldownEnd))
        watcher.menuIsTracking = false
        XCTAssertFalse(watcher.isHoverSuppressed(at: cooldownEnd))
    }

    func testEdgeWatcherDropsMonitorsDuringMenuTrackingAndRestoresWhenIdle() throws {
        _ = NSApplication.shared
        let preferences = ScreenshotShelfPreferences(
            store: ScreenshotShelfStore(directory: try directory()),
            defaults: try XCTUnwrap(isolatedDefaults())
        )
        let watcher = ScreenshotShelfEdgeWatcher()
        var busy = false
        watcher.isBusy = { busy }
        watcher.start(preferences: preferences)
        defer { watcher.stop() }
        XCTAssertTrue(watcher.isMonitoring, "The top edge installs edge sensor strips by default.")
        let panel = try XCTUnwrap(watcher.activeSensorPanels.first)
        XCTAssertTrue(panel.ignoresMouseEvents, "Edge sensor strips must stay click-through.")
        XCTAssertEqual(panel.level, .screenSaver)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertEqual(panel.sharingType, .none)
        let frames = NSScreen.screens.map(\.frame)
        let expected = try XCTUnwrap(frames.compactMap { frame in
            ScreenshotShelfGeometry.triggerRect(for: .top, screen: frame, otherScreens: frames)?.intersection(frame)
        }.first)
        // AppKit rounds fractional thirds horizontally. The strip must still cover exactly the top two points.
        let installed = watcher.activeSensorPanels.map(\.frame)
        XCTAssertTrue(installed.contains { frame in
            frame.minY == expected.minY && frame.maxY == expected.maxY
                && abs(frame.minX - expected.minX) < 1 && abs(frame.maxX - expected.maxX) < 1
        }, "Expected a top sensor at \(expected), found \(installed)")

        // Reconfiguring while busy without an existing pause must enter busy pause rather than installing strips.
        busy = true
        preferences.position = .right
        XCTAssertFalse(watcher.isMonitoring)
        busy = false
        watcher.resumeIfIdle()
        XCTAssertTrue(watcher.isMonitoring)
        preferences.position = .top

        watcher.menuIsTracking = true
        XCTAssertFalse(watcher.isMonitoring, "Edge sensor strips stay off while the status menu tracks.")

        preferences.position = .left
        XCTAssertFalse(watcher.isMonitoring, "Reconfiguring the edge while tracking does not reinstall monitors.")

        watcher.menuIsTracking = false
        XCTAssertTrue(watcher.isMonitoring, "Monitors return once the menu closes while idle.")

        // Finishing a busy session while the menu is still open must wait until the menu closes.
        busy = true
        watcher.pauseWhileBusy()
        watcher.menuIsTracking = true
        XCTAssertFalse(watcher.isMonitoring)
        busy = false
        watcher.resumeIfIdle()
        XCTAssertFalse(watcher.isMonitoring, "resumeIfIdle does not reinstall monitors while menu tracking is active.")
        watcher.menuIsTracking = false
        XCTAssertTrue(watcher.isMonitoring)

        // Closing the menu while still busy must keep monitors off until the busy session ends.
        busy = true
        watcher.pauseWhileBusy()
        watcher.menuIsTracking = true
        watcher.menuIsTracking = false
        XCTAssertFalse(watcher.isMonitoring)
        busy = false
        watcher.resumeIfIdle()
        XCTAssertTrue(watcher.isMonitoring)

        // Becoming busy during menu tracking without an existing busy pause still defers monitor restoration.
        watcher.menuIsTracking = true
        busy = true
        watcher.menuIsTracking = false
        XCTAssertFalse(watcher.isMonitoring)
        busy = false
        watcher.resumeIfIdle()
        XCTAssertTrue(watcher.isMonitoring)

        // Manual edge opening never installs monitors after menu tracking ends.
        preferences.position = .manual
        XCTAssertFalse(watcher.isMonitoring)
        watcher.menuIsTracking = true
        watcher.menuIsTracking = false
        XCTAssertFalse(watcher.isMonitoring)

        // Stopping the watcher while a menu is open prevents menu close from reinstalling monitors.
        preferences.position = .top
        XCTAssertTrue(watcher.isMonitoring)
        watcher.menuIsTracking = true
        watcher.stop()
        watcher.menuIsTracking = false
        XCTAssertFalse(watcher.isMonitoring)
    }

    func testEdgeWatcherOpensAfterDwellAndHonorsExitClickAndCooldown() async throws {
        _ = NSApplication.shared
        let allFrames = NSScreen.screens.map(\.frame)
        let match = try XCTUnwrap(NSScreen.screens.compactMap { screen -> (NSScreen, CGRect)? in
            guard let rect = ScreenshotShelfGeometry.triggerRect(for: .top, screen: screen.frame, otherScreens: allFrames) else { return nil }
            return (screen, rect)
        }.first)
        let (screen, trigger) = match
        let displayID = try XCTUnwrap((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value)
        let preferences = ScreenshotShelfPreferences(
            store: ScreenshotShelfStore(directory: try directory()),
            defaults: try XCTUnwrap(isolatedDefaults())
        )
        let watcher = ScreenshotShelfEdgeWatcher()
        var opened = 0
        var lastMouseDownAge: Double = 10
        var pointer = CGPoint(x: trigger.midX, y: trigger.midY)
        var blockedBySystemUI = false
        var clockOffset: Duration = .zero
        watcher.dwellDelayLimit = .milliseconds(30)
        watcher.canOpen = { true }
        watcher.now = { ContinuousClock.now.advanced(by: clockOffset) }
        var pointerChecks = 0
        var clickChecks = 0
        var systemUIChecks = 0
        watcher.pointerLocation = { pointerChecks += 1; return pointer }
        watcher.pressedMouseButtons = { 0 }
        watcher.secondsSinceLastMouseDown = { clickChecks += 1; return lastMouseDownAge }
        watcher.systemUIPriority = { _, _ in systemUIChecks += 1; return blockedBySystemUI }
        watcher.open = { _ in opened += 1 }
        watcher.start(preferences: preferences)
        defer { watcher.stop() }

        // Leaving before the dwell completes cancels opening.
        watcher.pointerEntered(display: displayID)
        watcher.pointerExited(display: displayID)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(opened, 0)

        // A mouse click shortly after entering still cancels opening even if dwell wakes up late.
        let enteredAt = ContinuousClock.now
        clockOffset = .milliseconds(400)
        lastMouseDownAge = 0.35
        watcher.pointerEntered(display: displayID, at: enteredAt)
        try await waitUntil { clickChecks == 1 }
        XCTAssertEqual(opened, 0, "Click 50ms after entering must still suppress a delayed wake-up at 400ms.")
        clockOffset = .zero

        // Holding steady with no recent click opens the shelf.
        lastMouseDownAge = 10
        watcher.pointerEntered(display: displayID)
        try await waitUntil { opened == 1 }
        XCTAssertEqual(opened, 1)

        // Sliding along the same strip from a Dock-priority region into an open region retries and opens.
        blockedBySystemUI = true
        let checksBeforeBlock = systemUIChecks
        watcher.pointerEntered(display: displayID)
        try await waitUntil { systemUIChecks > checksBeforeBlock }
        XCTAssertEqual(opened, 1)
        blockedBySystemUI = false
        watcher.pointerMoved(display: displayID)
        try await waitUntil { opened == 2 }
        XCTAssertEqual(opened, 2)

        // Leaving the trigger area before dwell ends suppresses opening even without an explicit exit event.
        pointer = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        let checksBeforeLeaving = pointerChecks
        watcher.pointerEntered(display: displayID)
        try await waitUntil { pointerChecks > checksBeforeLeaving }
        XCTAssertEqual(opened, 2)

        // Entering during the reopen cooldown extends the deadline until the cooldown finishes.
        let now = ContinuousClock.now
        watcher.suppressReopen(at: now)
        XCTAssertEqual(watcher.dwellDeadline(at: now.advanced(by: .milliseconds(200))), now.advanced(by: .seconds(1)))
        XCTAssertEqual(watcher.dwellDeadline(at: now.advanced(by: .milliseconds(990))), now.advanced(by: .milliseconds(1020)))
    }

    /// Waits for the outcome itself, because a loaded machine can wake the dwell task late.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "Timed out waiting for the edge watcher.", file: file, line: line)
    }

    private func windowInfo(layer: CGWindowLevelKey, bounds: CGRect, pid: pid_t = 0) -> [String: Any] {
        [
            kCGWindowLayer as String: CGWindowLevelForKey(layer),
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
            kCGWindowOwnerPID as String: pid
        ]
    }

    func testEdgeTriggersAvoidCornersAndDisplaySeams() throws {
        let screen = CGRect(x: 0, y: 0, width: 900, height: 600)
        let above = CGRect(x: 800, y: 600, width: 800, height: 600)
        let beside = CGRect(x: 900, y: 100, width: 800, height: 600)
        let besideLeft = CGRect(x: -800, y: -300, width: 800, height: 600)
        let top = try XCTUnwrap(ScreenshotShelfGeometry.triggerRect(for: .top, screen: screen, otherScreens: [beside]))
        let left = try XCTUnwrap(ScreenshotShelfGeometry.triggerRect(for: .left, screen: screen, otherScreens: [beside]))
        let right = try XCTUnwrap(ScreenshotShelfGeometry.triggerRect(for: .right, screen: screen, otherScreens: [besideLeft]))
        XCTAssertTrue(top.contains(CGPoint(x: 450, y: 600)))
        XCTAssertFalse(top.contains(CGPoint(x: 50, y: 600)))
        XCTAssertFalse(top.contains(CGPoint(x: 450, y: 570)))
        XCTAssertTrue(left.contains(CGPoint(x: 0, y: 300)))
        XCTAssertFalse(left.contains(CGPoint(x: 0, y: 40)), "The corners stay free for hot corners.")
        XCTAssertFalse(left.contains(CGPoint(x: 0, y: 580)))
        XCTAssertFalse(left.contains(CGPoint(x: 30, y: 300)))
        XCTAssertTrue(right.contains(CGPoint(x: 899, y: 300)))
        XCTAssertFalse(right.contains(CGPoint(x: 870, y: 300)))
        XCTAssertNil(ScreenshotShelfGeometry.triggerRect(for: .top, screen: screen, otherScreens: [above]))
        XCTAssertNil(ScreenshotShelfGeometry.triggerRect(for: .right, screen: screen, otherScreens: [beside]))
        XCTAssertNil(ScreenshotShelfGeometry.triggerRect(for: .left, screen: screen, otherScreens: [besideLeft]))
        XCTAssertNil(ScreenshotShelfGeometry.triggerRect(for: .manual, screen: screen, otherScreens: []))
    }

    func testSideDockTakesPriorityOnlyAtItsOwnSpan() throws {
        let display = CGRect(x: -1200, y: 0, width: 1200, height: 900)
        let bottomDock = CGRect(x: -850, y: 826, width: 500, height: 74)
        let leftDock = CGRect(x: -1200, y: 260, width: 65, height: 380)
        let windows = [
            windowInfo(layer: .dockWindow, bounds: bottomDock, pid: 45),
            windowInfo(layer: .dockWindow, bounds: leftDock, pid: 45),
            windowInfo(layer: .dockWindow, bounds: display, pid: 45)
        ]
        let bounds = try XCTUnwrap(ScreenshotShelfEdgeWatcher.dockBounds(on: display, edge: .left, windows: windows, pid: 45))
        XCTAssertEqual(bounds, leftDock)
        XCTAssertNil(ScreenshotShelfEdgeWatcher.dockBounds(on: display, edge: .right, windows: windows, pid: 45))
        XCTAssertNil(ScreenshotShelfEdgeWatcher.dockBounds(on: display, edge: .top, windows: windows, pid: 45))
        XCTAssertTrue(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
            edge: .left, displayBounds: display, windows: windows, presentation: [], frontmostPID: 42,
            dock: bounds, pointer: CGPoint(x: display.minX, y: 450)
        ))
        XCTAssertFalse(ScreenshotShelfEdgeWatcher.systemUIHasPriority(
            edge: .left, displayBounds: display, windows: windows, presentation: [], frontmostPID: 42,
            dock: bounds, pointer: CGPoint(x: display.minX, y: 220)
        ), "The edge below the Dock still opens the shelf.")
    }

    func testRemovedBottomPositionFallsBackToTop() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let store = ScreenshotShelfStore(directory: try directory())
        defaults.set("bottom", forKey: "screenshotShelf.position.v1")
        XCTAssertEqual(ScreenshotShelfPreferences(store: store, defaults: defaults).position, .top)
        defaults.set("left", forKey: "screenshotShelf.position.v1")
        XCTAssertEqual(ScreenshotShelfPreferences(store: store, defaults: defaults).position, .left)
    }

    func testSideHoverCorridorReachesBackToTheEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let panel = CGRect(x: 8, y: 150, width: 190, height: 400)
        let entry = CGPoint(x: 0, y: 600)
        let safe = ScreenshotShelfGeometry.safeHoverFrame(panel: panel, screen: screen, edge: .left, entryPoint: entry)
        XCTAssertTrue(safe.contains(entry))
        XCTAssertTrue(safe.contains(CGPoint(x: 4, y: 580)))
        XCTAssertTrue(safe.contains(CGPoint(x: 100, y: 300)))
        XCTAssertFalse(safe.contains(CGPoint(x: 260, y: 300)))
        let right = ScreenshotShelfGeometry.safeHoverFrame(panel: panel.offsetBy(dx: 800, dy: 0), screen: screen, edge: .right,
                                                           entryPoint: CGPoint(x: 999, y: 160))
        XCTAssertTrue(right.contains(CGPoint(x: 999, y: 160)))
        XCTAssertFalse(right.contains(CGPoint(x: 700, y: 300)))
    }

    func testPanelAvoidsMenuBarNotchAndSideDockOnOffsetDisplay() {
        let screen = CGRect(x: -1200, y: 80, width: 1200, height: 900)
        let visible = CGRect(x: -1130, y: 80, width: 1130, height: 876)
        let size = CGSize(width: 400, height: 150)
        let top = ScreenshotShelfGeometry.panelFrame(for: .top, screen: screen, visible: visible, safeTop: 40, size: size)
        XCTAssertEqual(top.maxY, screen.maxY - 40)
        XCTAssertEqual(top.midX, screen.midX)
        XCTAssertEqual(ScreenshotShelfGeometry.panelFrame(for: .manual, screen: screen, visible: visible, safeTop: 0, size: size).maxY,
                       visible.maxY)
        let column = CGSize(width: 190, height: 500)
        let left = ScreenshotShelfGeometry.panelFrame(for: .left, screen: screen, visible: visible, safeTop: 40,
                                                       size: column, edgeGap: 4)
        XCTAssertEqual(left.minX, visible.minX + 4, "The column sits beside a Dock on the same side.")
        XCTAssertEqual(left.size, column)
        XCTAssertEqual(left.midY, (screen.maxY - 40 - 4 + visible.minY + 4) / 2)
        let right = ScreenshotShelfGeometry.panelFrame(for: .right, screen: screen, visible: visible, safeTop: 40,
                                                        size: CGSize(width: 190, height: 2_000), edgeGap: 4)
        XCTAssertEqual(right.maxX, visible.maxX - 4)
        XCTAssertEqual(right.maxY, screen.maxY - 40 - 4, "A tall column stops below the menu bar.")
        XCTAssertEqual(right.minY, visible.minY + 4)
    }

    func testSideColumnShowsOnlyWholeCardsAndFlowsTopToBottom() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for _ in 0..<12 {
            store.enqueue(try image())
            await store.waitForWrites()
        }
        let panel = try makePanel(store: store)
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .right)
        XCTAssertGreaterThan(panel.frame.height, panel.frame.width)
        XCTAssertLessThanOrEqual(panel.frame.maxX, screen.visibleFrame.maxX)
        let shelf = Design.ScreenshotShelf.self
        let first = try XCTUnwrap(tile(for: 0, in: panel))
        let second = try XCTUnwrap(tile(for: 1, in: panel))
        let firstFrame = first.convert(first.bounds, to: nil)
        let secondFrame = second.convert(second.bounds, to: nil)
        XCTAssertEqual(firstFrame.minX, secondFrame.minX, accuracy: 0.5)
        XCTAssertEqual(firstFrame.minY - secondFrame.maxY, shelf.cardSpacing, accuracy: 0.5, "Newest on top, one per line.")
        let scroll = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(panel.contentView))
            .compactMap { $0 as? ScreenshotShelfScrollView }.first)
        let stride = shelf.cardSize.height + shelf.cardSpacing
        let held = (scroll.bounds.height - 2 * shelf.ringRoom + shelf.cardSpacing) / stride
        XCTAssertEqual(held, held.rounded(), accuracy: 0.01, "The column is cut to whole cards.")
        XCTAssertTrue(scroll.canScroll(by: 1))
        XCTAssertFalse(scroll.hasVerticalScroller)
    }

    func testResizeEdgeGeometryAndCenteredLengthMath() {
        let bar = CGRect(x: 10, y: 6, width: 600, height: 140)
        let topTargets = ScreenshotShelfGeometry.resizeTargets(
            barRect: bar, position: .top, allowsCountResize: true, allowsCardResize: true,
            outerInset: 6, horizontalInnerInset: 5, verticalInnerInset: 3
        )
        XCTAssertEqual(topTargets.map(\.edge), [.left, .right, .bottom])
        XCTAssertEqual(topTargets.map(\.kind), [.count, .count, .cardScale])
        XCTAssertTrue(topTargets[0].rect.contains(CGPoint(x: 6, y: 70)))
        XCTAssertTrue(topTargets[0].rect.contains(CGPoint(x: 14, y: 70)))
        XCTAssertFalse(topTargets[0].rect.contains(CGPoint(x: 20, y: 70)))
        XCTAssertTrue(topTargets[1].rect.contains(CGPoint(x: 614, y: 70)))
        XCTAssertTrue(topTargets[2].rect.contains(CGPoint(x: 300, y: 150)))
        XCTAssertFalse(topTargets[2].rect.contains(CGPoint(x: 300, y: 70)))

        let leftTargets = ScreenshotShelfGeometry.resizeTargets(
            barRect: bar, position: .left, allowsCountResize: true, allowsCardResize: true,
            outerInset: 6, horizontalInnerInset: 5, verticalInnerInset: 3
        )
        XCTAssertEqual(leftTargets.map(\.edge), [.top, .bottom, .right])
        XCTAssertEqual(leftTargets.map(\.kind), [.count, .count, .cardScale])

        let rightTargets = ScreenshotShelfGeometry.resizeTargets(
            barRect: bar, position: .right, allowsCountResize: true, allowsCardResize: true,
            outerInset: 6, horizontalInnerInset: 5, verticalInnerInset: 3
        )
        XCTAssertEqual(rightTargets.map(\.edge), [.top, .bottom, .left])
        XCTAssertEqual(rightTargets.map(\.kind), [.count, .count, .cardScale])

        XCTAssertEqual(ScreenshotShelfGeometry.resizedLength(startLength: 600, edge: .right,
                                                             startPoint: CGPoint(x: 800, y: 500),
                                                             currentPoint: CGPoint(x: 850, y: 500),
                                                             minLength: 400, maxLength: 1000), 700)
        XCTAssertEqual(ScreenshotShelfGeometry.resizedLength(startLength: 600, edge: .left,
                                                             startPoint: CGPoint(x: 200, y: 500),
                                                             currentPoint: CGPoint(x: 150, y: 500),
                                                             minLength: 400, maxLength: 1000), 700)
        XCTAssertEqual(ScreenshotShelfGeometry.resizedLength(startLength: 600, edge: .top,
                                                             startPoint: CGPoint(x: 50, y: 700),
                                                             currentPoint: CGPoint(x: 50, y: 740),
                                                             minLength: 200, maxLength: 900), 680)
        XCTAssertEqual(ScreenshotShelfGeometry.resizedLength(startLength: 600, edge: .bottom,
                                                             startPoint: CGPoint(x: 50, y: 100),
                                                             currentPoint: CGPoint(x: 50, y: 60),
                                                             minLength: 200, maxLength: 900), 680)
        XCTAssertEqual(ScreenshotShelfGeometry.resizedLength(startLength: 600, edge: .right,
                                                             startPoint: CGPoint(x: 800, y: 500),
                                                             currentPoint: CGPoint(x: 200, y: 500),
                                                             minLength: 400, maxLength: 1000), 400)
        XCTAssertEqual(ScreenshotShelfGeometry.resizedLength(startLength: 600, edge: .right,
                                                             startPoint: CGPoint(x: 800, y: 500),
                                                             currentPoint: CGPoint(x: 1400, y: 500),
                                                             minLength: 400, maxLength: 1000), 1000)

        let base = Design.ScreenshotShelf.cardSize
        XCTAssertEqual(ScreenshotShelfGeometry.cardSize(forWidth: base.width), base)
        let grown = ScreenshotShelfGeometry.scaledCardSize(startSize: base, edge: .bottom,
                                                           startPoint: CGPoint(x: 500, y: 700),
                                                           currentPoint: CGPoint(x: 500, y: 660))
        XCTAssertEqual(grown.height, base.height + 40, accuracy: 1)
        XCTAssertGreaterThan(grown.width, base.width)
        let sideGrown = ScreenshotShelfGeometry.scaledCardSize(startSize: base, edge: .right,
                                                               startPoint: CGPoint(x: 200, y: 400),
                                                               currentPoint: CGPoint(x: 244, y: 400))
        XCTAssertEqual(sideGrown.width, base.width + 44)
        let clampedSmall = ScreenshotShelfGeometry.scaledCardSize(startSize: base, edge: .left,
                                                                  startPoint: CGPoint(x: 900, y: 400),
                                                                  currentPoint: CGPoint(x: 1200, y: 400))
        XCTAssertEqual(clampedSmall.width, Design.ScreenshotShelf.minimumCardWidth)
        let clampedLarge = ScreenshotShelfGeometry.scaledCardSize(startSize: base, edge: .left,
                                                                  startPoint: CGPoint(x: 900, y: 400),
                                                                  currentPoint: CGPoint(x: 500, y: 400))
        XCTAssertEqual(clampedLarge.width, Design.ScreenshotShelf.maximumCardWidth)
    }

    func testVisibleCardsPreferencesPersistSeparatelyForHorizontalAndVertical() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let store = ScreenshotShelfStore(directory: try directory())
        let preferences = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertNil(preferences.horizontalVisibleCards)
        XCTAssertNil(preferences.verticalVisibleCards)
        XCTAssertNil(preferences.horizontalCardWidth)
        XCTAssertNil(preferences.verticalCardWidth)

        preferences.horizontalVisibleCards = 8
        preferences.verticalVisibleCards = 4
        preferences.horizontalCardWidth = 210
        preferences.verticalCardWidth = 144
        let reloaded = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertEqual(reloaded.horizontalVisibleCards, 8)
        XCTAssertEqual(reloaded.verticalVisibleCards, 4)
        XCTAssertEqual(reloaded.horizontalCardWidth, 210)
        XCTAssertEqual(reloaded.verticalCardWidth, 144)

        reloaded.horizontalVisibleCards = nil
        reloaded.verticalVisibleCards = 0
        reloaded.horizontalCardWidth = nil
        reloaded.verticalCardWidth = 0
        let cleared = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertNil(cleared.horizontalVisibleCards)
        XCTAssertNil(cleared.verticalVisibleCards)
        XCTAssertNil(cleared.horizontalCardWidth)
        XCTAssertNil(cleared.verticalCardWidth)
    }

    func testHorizontalShelfEdgeResizeSnapsToWholeCardsBlocksDismissalAndResetsOnDoubleClick() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for _ in 0..<12 {
            store.enqueue(try image())
            await store.waitForWrites()
        }
        var horizontalLimit: Int?
        var verticalLimit: Int?
        let panel = try makePanel(store: store)
        panel.visibleCardsLimit = { isVertical in isVertical ? verticalLimit : horizontalLimit }
        panel.didChangeVisibleCardsLimit = { isVertical, count in
            if isVertical { verticalLimit = count } else { horizontalLimit = count }
        }
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)

        let defaultWidth = panel.frame.width
        let defaultMidX = panel.frame.midX
        let gutter = Design.ScreenshotShelf.shadowGutter
        let rightEdgeWindowPoint = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let leftEdgeWindowPoint = CGPoint(x: gutter.left, y: panel.frame.height / 2)
        let rightTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: rightEdgeWindowPoint))
        XCTAssertEqual(rightTarget.edge, .right)
        XCTAssertEqual(rightTarget.kind, .count)
        XCTAssertEqual(panel.resizeEdge(atWindowPoint: leftEdgeWindowPoint), .left)
        XCTAssertNil(panel.resizeEdge(atWindowPoint: CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)))

        // Shrink by roughly 1.8 cards from the right edge so the snap lands cleanly two cards narrower.
        let stride = Design.ScreenshotShelf.cardSize.width + Design.ScreenshotShelf.cardSpacing
        let startScreen = panel.convertPoint(toScreen: rightEdgeWindowPoint)
        panel.beginResize(target: rightTarget, atScreenPoint: startScreen)
        panel.updateResize(toScreenPoint: CGPoint(x: startScreen.x - stride * 0.9, y: startScreen.y))
        let midDragWidth = panel.frame.width
        XCTAssertLessThan(midDragWidth, defaultWidth)
        XCTAssertEqual(panel.frame.midX, defaultMidX, accuracy: 1, "Resizing keeps the top bar centered.")

        // Moving the pointer far outside during a drag must not auto-dismiss the shelf.
        panel.pointerLocation = { CGPoint(x: screen.frame.minX - 200, y: screen.frame.minY - 200) }
        let startTime = ContinuousClock.Instant.now
        panel.updatePointerDismissal(at: startTime)
        panel.updatePointerDismissal(at: startTime.advanced(by: .seconds(2)))
        XCTAssertTrue(panel.isPresented)

        panel.endResize()
        let saved = try XCTUnwrap(horizontalLimit)
        XCTAssertLessThan(saved, Design.ScreenshotShelf.visibleCards)
        XCTAssertGreaterThanOrEqual(saved, 3)
        XCTAssertNil(verticalLimit, "Resizing the top bar leaves the side column preference untouched.")
        let expectedWidth = defaultWidth - CGFloat(Design.ScreenshotShelf.visibleCards - saved) * stride
        XCTAssertEqual(panel.frame.width, expectedWidth, accuracy: 1, "Releasing snaps to whole cards.")

        // Dragging way inward clamps at the full-bar minimum (3 cards at default card width).
        let clampedPoint = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let clampedTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: clampedPoint))
        let clampedStart = panel.convertPoint(toScreen: clampedPoint)
        panel.beginResize(target: clampedTarget, atScreenPoint: clampedStart)
        panel.updateResize(toScreenPoint: CGPoint(x: clampedStart.x - 1000, y: clampedStart.y))
        panel.endResize()
        XCTAssertEqual(horizontalLimit, 3)

        // Restoring default size from the blank-area context menu resets the top bar back to its default width.
        let blankMenu = panel.contextMenu(for: nil)
        let resetIndex = try XCTUnwrap(blankMenu.items.firstIndex { $0.title == L10n.text("screenshotShelf.resetSize") })
        XCTAssertTrue(blankMenu.items[resetIndex].isEnabled)
        blankMenu.performActionForItem(at: resetIndex)
        XCTAssertNil(horizontalLimit)
        XCTAssertEqual(panel.frame.width, defaultWidth, accuracy: 1)
        let afterReset = panel.contextMenu(for: nil)
        XCTAssertFalse(try XCTUnwrap(afterReset.items.first { $0.title == L10n.text("screenshotShelf.resetSize") }).isEnabled)
    }

    func testCountResizeCanExceedCurrentEntryCountAndKeepsChosenSize() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for index in 0..<3 {
            XCTAssertTrue(store.add(ScreenshotShelfClip(text: "Short item \(index)")))
        }
        var horizontalCount: Int?
        let panel = try makePanel(store: store, bar: .compact)
        panel.visibleCardsLimit = { $0 ? nil : horizontalCount }
        panel.didChangeVisibleCardsLimit = { isVertical, count in
            if !isVertical { horizontalCount = count }
        }
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)

        let threeCardWidth = panel.frame.width
        let gutter = Design.ScreenshotShelf.shadowGutter
        let rightPoint = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let target = try XCTUnwrap(panel.resizeTarget(atWindowPoint: rightPoint))
        let start = panel.convertPoint(toScreen: rightPoint)
        panel.beginResize(target: target, atScreenPoint: start)
        panel.updateResize(toScreenPoint: CGPoint(x: start.x + 2000, y: start.y))
        panel.endResize()

        let widened = try XCTUnwrap(horizontalCount)
        XCTAssertGreaterThan(widened, 3, "Users can widen the shelf beyond current entry count up to screen capacity.")
        XCTAssertGreaterThan(panel.frame.width, threeCardWidth, "Custom width stays put instead of snapping back to 3 entries.")
    }

    func testVerticalAndCompactShelfResizeToOneCardAndOversizedSavedLimitClampsWithoutOverwriting() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for _ in 0..<10 {
            store.enqueue(try image())
            await store.waitForWrites()
        }
        var horizontalLimit: Int? = 50
        var verticalLimit: Int? = 50
        var writes = 0
        let panel = try makePanel(store: store, bar: .compact)
        panel.visibleCardsLimit = { isVertical in isVertical ? verticalLimit : horizontalLimit }
        panel.didChangeVisibleCardsLimit = { isVertical, count in
            writes += 1
            if isVertical { verticalLimit = count } else { horizontalLimit = count }
        }
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)

        // Oversized saved limits clamp to the screen without overwriting the stored value.
        panel.show(on: screen, position: .top)
        XCTAssertLessThanOrEqual(panel.frame.width, screen.visibleFrame.width)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(horizontalLimit, 50)

        // Compact horizontal bar can shrink all the way down to 1 card.
        let gutter = Design.ScreenshotShelf.shadowGutter
        let rightWindowPoint = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let rightTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: rightWindowPoint))
        let rightPoint = panel.convertPoint(toScreen: rightWindowPoint)
        panel.beginResize(target: rightTarget, atScreenPoint: rightPoint)
        panel.updateResize(toScreenPoint: CGPoint(x: rightPoint.x - 2000, y: rightPoint.y))
        panel.endResize()
        XCTAssertEqual(horizontalLimit, 1)
        XCTAssertEqual(verticalLimit, 50)

        // Side column drags via its top/bottom edges and stores its own vertical preference down to 1 card.
        panel.dismiss()
        panel.show(on: screen, position: .right)
        XCTAssertLessThanOrEqual(panel.frame.height, screen.visibleFrame.height)
        XCTAssertEqual(verticalLimit, 50, "Showing on a side edge clamps without overwriting the saved limit.")
        let topEdgePoint = CGPoint(x: panel.frame.width / 2, y: panel.frame.height - gutter.top)
        let topTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: topEdgePoint))
        XCTAssertEqual(topTarget.edge, .top)
        XCTAssertEqual(topTarget.kind, .count)
        let startTop = panel.convertPoint(toScreen: topEdgePoint)
        panel.beginResize(target: topTarget, atScreenPoint: startTop)
        panel.updateResize(toScreenPoint: CGPoint(x: startTop.x, y: startTop.y - 2000))
        panel.endResize()
        XCTAssertEqual(verticalLimit, 1)
        XCTAssertEqual(horizontalLimit, 1)

        // Clothesline mode never exposes standard-card resize edges.
        let linePanel = try makePanel(store: store, style: .clothesline)
        defer { linePanel.dismiss() }
        linePanel.show(on: screen, position: .top)
        XCTAssertNil(linePanel.resizeTarget(atWindowPoint: CGPoint(x: gutter.left, y: linePanel.frame.height / 2)))
    }

    func testCardScaleEdgeDragReflowsTextCardsPersistsSeparatelyAndResetsIndependently() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for index in 0..<8 {
            XCTAssertTrue(store.add(ScreenshotShelfClip(text: "Sample line \(index) with enough words to wrap differently when the card grows larger.")))
        }
        var horizontalCount: Int? = 4
        var verticalCount: Int?
        var horizontalWidth: CGFloat?
        var verticalWidth: CGFloat?
        let panel = try makePanel(store: store)
        panel.visibleCardsLimit = { $0 ? verticalCount : horizontalCount }
        panel.didChangeVisibleCardsLimit = { isVertical, count in
            if isVertical { verticalCount = count } else { horizontalCount = count }
        }
        panel.cardWidthLimit = { $0 ? verticalWidth : horizontalWidth }
        panel.didChangeCardWidthLimit = { isVertical, width in
            if isVertical { verticalWidth = width } else { horizontalWidth = width }
        }
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)

        let gutter = Design.ScreenshotShelf.shadowGutter
        let initialHeight = panel.frame.height
        let initialTile = try XCTUnwrap(tile(for: 0, in: panel))
        let initialPaperWidth = try XCTUnwrap(initialTile.image?.size.width)
        XCTAssertEqual(initialPaperWidth, Design.ScreenshotShelf.cardSize.width - 2 * Design.ScreenshotShelf.wellInset, accuracy: 0.5)

        // Dragging the bottom edge of the top bar scales cards proportionally, keeps width steady, and reflows text live.
        let initialWidth = panel.frame.width
        let bottomEdgePoint = CGPoint(x: panel.frame.width / 2, y: gutter.bottom)
        let bottomTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: bottomEdgePoint))
        XCTAssertEqual(bottomTarget.edge, .bottom)
        XCTAssertEqual(bottomTarget.kind, .cardScale)
        let startBottom = panel.convertPoint(toScreen: bottomEdgePoint)
        panel.beginResize(target: bottomTarget, atScreenPoint: startBottom)
        panel.updateResize(toScreenPoint: CGPoint(x: startBottom.x, y: startBottom.y - 38))
        XCTAssertGreaterThan(panel.frame.height, initialHeight + 30)
        XCTAssertEqual(panel.frame.width, initialWidth, accuracy: 1, "Width stays steady while dragging the bottom edge.")
        let liveTile = try XCTUnwrap(tile(for: 0, in: panel))
        XCTAssertGreaterThan(try XCTUnwrap(liveTile.image?.size.width), initialPaperWidth + 30,
                             "Text cards reflow live during drag so the font never zooms up and snaps back.")
        panel.endResize()

        let savedTopWidth = try XCTUnwrap(horizontalWidth)
        XCTAssertGreaterThan(savedTopWidth, Design.ScreenshotShelf.cardSize.width)
        XCTAssertNil(verticalWidth, "Scaling cards on the top bar does not alter the side column's card size.")
        XCTAssertEqual(horizontalCount, 4, "Scaling cards leaves the saved card count intact.")
        let resizedTile = try XCTUnwrap(tile(for: 0, in: panel))
        let resizedPaperWidth = try XCTUnwrap(resizedTile.image?.size.width)
        XCTAssertEqual(resizedPaperWidth, savedTopWidth - 2 * Design.ScreenshotShelf.wellInset, accuracy: 1,
                       "Text cards re-render to fill the new card area after release.")

        // Restoring default size from the blank-area context menu resets both card size and count for this orientation.
        let blankMenu = panel.contextMenu(for: nil)
        let resetIndex = try XCTUnwrap(blankMenu.items.firstIndex { $0.title == L10n.text("screenshotShelf.resetSize") })
        XCTAssertTrue(blankMenu.items[resetIndex].isEnabled)
        blankMenu.performActionForItem(at: resetIndex)
        XCTAssertNil(horizontalWidth)
        XCTAssertNil(horizontalCount)
        XCTAssertEqual(panel.frame.height, initialHeight, accuracy: 1)

        // Clothesline blank-area menu does not offer standard-card size reset.
        let linePanel = try makePanel(store: store, style: .clothesline)
        defer { linePanel.dismiss() }
        linePanel.show(on: screen, position: .top)
        XCTAssertFalse(linePanel.contextMenu(for: nil).items.contains { $0.title == L10n.text("screenshotShelf.resetSize") })

        // On the left side, only the inward right edge scales cards and persists separately.
        panel.dismiss()
        panel.show(on: screen, position: .left)
        let leftSideOuter = CGPoint(x: gutter.left, y: panel.frame.height / 2)
        XCTAssertNil(panel.resizeTarget(atWindowPoint: leftSideOuter))
        let leftSideInner = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let innerTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: leftSideInner))
        XCTAssertEqual(innerTarget.edge, .right)
        XCTAssertEqual(innerTarget.kind, .cardScale)
        let startInner = panel.convertPoint(toScreen: leftSideInner)
        panel.beginResize(target: innerTarget, atScreenPoint: startInner)
        panel.updateResize(toScreenPoint: CGPoint(x: startInner.x + 50, y: startInner.y))
        panel.endResize()
        XCTAssertEqual(try XCTUnwrap(verticalWidth), Design.ScreenshotShelf.cardSize.width + 50, accuracy: 1)
        XCTAssertNil(horizontalWidth)
    }

    func testResizeReviewEdgeCasesNoOpPressDefaultReturnHoverSuppressionAndNarrowCountFallback() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        for index in 0..<12 {
            XCTAssertTrue(store.add(ScreenshotShelfClip(text: "Item \(index) " + String(repeating: "word ", count: 160))))
        }
        var horizontalCount: Int?
        var horizontalWidth: CGFloat?
        var verticalWidth: CGFloat?
        var countWrites = 0
        var widthWrites = 0
        let panel = try makePanel(store: store)
        panel.visibleCardsLimit = { $0 ? nil : horizontalCount }
        panel.didChangeVisibleCardsLimit = { isVertical, count in
            if !isVertical { countWrites += 1; horizontalCount = count }
        }
        panel.cardWidthLimit = { $0 ? verticalWidth : horizontalWidth }
        panel.didChangeCardWidthLimit = { isVertical, width in
            if isVertical { verticalWidth = width } else { widthWrites += 1; horizontalWidth = width }
        }
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        panel.show(on: screen, position: .top)

        let gutter = Design.ScreenshotShelf.shadowGutter
        // P3 #5: moving parallel to the edge without changing length/size must not write preferences.
        let rightPoint = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let rightTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: rightPoint))
        let rightStart = panel.convertPoint(toScreen: rightPoint)
        panel.beginResize(target: rightTarget, atScreenPoint: rightStart)
        panel.updateResize(toScreenPoint: CGPoint(x: rightStart.x, y: rightStart.y + 8))
        panel.endResize()
        XCTAssertEqual(countWrites, 0)
        XCTAssertNil(horizontalCount)

        // P3 #1: dragging card width away and back to default 156 clears preference so Restore Default Size disables.
        let bottomPoint = CGPoint(x: panel.frame.width / 2, y: gutter.bottom)
        let bottomTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: bottomPoint))
        let bottomStart = panel.convertPoint(toScreen: bottomPoint)
        panel.beginResize(target: bottomTarget, atScreenPoint: bottomStart)
        panel.updateResize(toScreenPoint: CGPoint(x: bottomStart.x, y: bottomStart.y - 40))
        panel.endResize()
        XCTAssertNotNil(horizontalWidth)
        XCTAssertTrue(try XCTUnwrap(panel.contextMenu(for: nil).items.first { $0.title == L10n.text("screenshotShelf.resetSize") }).isEnabled)

        let backBottom = CGPoint(x: panel.frame.width / 2, y: gutter.bottom)
        let backTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: backBottom))
        let backStart = panel.convertPoint(toScreen: backBottom)
        panel.beginResize(target: backTarget, atScreenPoint: backStart)
        panel.updateResize(toScreenPoint: CGPoint(x: backStart.x, y: backStart.y + 40))
        panel.endResize()
        XCTAssertNil(horizontalWidth)
        XCTAssertFalse(try XCTUnwrap(panel.contextMenu(for: nil).items.first { $0.title == L10n.text("screenshotShelf.resetSize") }).isEnabled)

        // P3 #2: scroll-triggered hover resume timer must not re-enable hover while a resize drag is active.
        let scroll = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(panel.contentView))
            .compactMap { $0 as? ScreenshotShelfScrollView }.first)
        let dragPoint = CGPoint(x: panel.frame.width - gutter.right, y: panel.frame.height / 2)
        let dragTarget = try XCTUnwrap(panel.resizeTarget(atWindowPoint: dragPoint))
        let dragStart = panel.convertPoint(toScreen: dragPoint)
        panel.beginResize(target: dragTarget, atScreenPoint: dragStart)
        scroll.onScroll()
        try await Task.sleep(for: .milliseconds(220))
        let cardTile = try XCTUnwrap(tile(for: 0, in: panel))
        XCTAssertTrue(cardTile.hoverSuppressed, "Hover remains suppressed across scroll timer ticks during resize.")
        panel.endResize()
        XCTAssertFalse(cardTile.hoverSuppressed)

        // P3 #6: holding an edge without dragging still reconciles placement after an entry arrives mid-hold.
        let smallStore = ScreenshotShelfStore(directory: try directory())
        XCTAssertTrue(smallStore.add(ScreenshotShelfClip(text: "First")))
        let smallPanel = try makePanel(store: smallStore, bar: .compact)
        defer { smallPanel.dismiss() }
        smallPanel.show(on: screen, position: .top)
        let widthBeforeAdd = smallPanel.frame.width
        let holdPoint = CGPoint(x: smallPanel.frame.width - gutter.right, y: smallPanel.frame.height / 2)
        let holdTarget = try XCTUnwrap(smallPanel.resizeTarget(atWindowPoint: holdPoint))
        smallPanel.beginResize(target: holdTarget, atScreenPoint: smallPanel.convertPoint(toScreen: holdPoint))
        XCTAssertTrue(smallStore.add(ScreenshotShelfClip(text: "Second")))
        XCTAssertEqual(smallPanel.frame.width, widthBeforeAdd, accuracy: 0.5)
        smallPanel.endResize()
        XCTAssertGreaterThan(smallPanel.frame.width, widthBeforeAdd, "Placement catches up after releasing an unmoved hold.")

        // P3 #4: narrow side column falls back to digits-only count when the full localized string would clip.
        let surface = ScreenshotShelfSurface()
        surface.edge = .left
        surface.cardSize = ScreenshotShelfGeometry.cardSize(forWidth: Design.ScreenshotShelf.minimumCardWidth)
        surface.setCountText("128 items", compact: "128")
        surface.frame = CGRect(origin: .zero, size: surface.windowSize(cardCount: 3, limit: 3))
        surface.layoutSubtreeIfNeeded()
        XCTAssertEqual(surface.countLabel.stringValue, "128")
        surface.cardSize = Design.ScreenshotShelf.cardSize
        surface.frame = CGRect(origin: .zero, size: surface.windowSize(cardCount: 3, limit: 3))
        surface.layoutSubtreeIfNeeded()
        XCTAssertEqual(surface.countLabel.stringValue, "128 items")
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                         context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
    }
}
