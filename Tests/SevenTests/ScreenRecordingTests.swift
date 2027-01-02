import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import XCTest
@testable import Seven

final class ScreenRecordingTests: XCTestCase {
    @MainActor
    func testContentWindowFilterExcludesAuxiliaryWindowsButKeepsContent() throws {
        let frame = CGRect(x: 50, y: 50, width: 90, height: 80)
        func window(_ style: NSWindow.StyleMask) -> NSWindow {
            NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        }
        let auxiliary = window(.borderless)
        auxiliary.level = .statusBar
        let normal = window(.titled)
        let recorder = window(.titled)
        let child = window(.titled)
        let content = ContentFontPanel(contentRect: frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        content.level = .statusBar
        let pin = ScreenshotPinWindowController(image: NSImage(size: frame.size), preferences: ScreenshotPinPreferences())
        let pinned = try XCTUnwrap(pin.window)
        let windows = [normal, auxiliary, recorder, child, content, pinned]
        for panel in windows { panel.alphaValue = 0; panel.orderFrontRegardless() }
        recorder.addChildWindow(child, ordered: .above)
        defer {
            recorder.removeChildWindow(child)
            for panel in windows { panel.orderOut(nil) }
        }
        let ids = ScreenRecordingEngine.contentWindowIDs(in: windows, excluding: [CGWindowID(recorder.windowNumber)])
        XCTAssertEqual(ids, Set([normal, content, pinned].map { CGWindowID($0.windowNumber) }))
        normal.orderOut(nil)
        XCTAssertFalse(ScreenRecordingEngine.contentWindowIDs(in: [normal], excluding: []).contains(CGWindowID(normal.windowNumber)))
    }

    func testFilterStopsQueryingPermanentlyMissingWindowWithoutReapplying() {
        var state = ScreenRecordingWindowFilterState(requested: [1, 2], applied: [1])
        var queries = 0
        var updates = 0
        for _ in 0..<30 where state.shouldQuery([1, 2]) {
            queries += 1
            if state.needsUpdate([1]) {
                updates += 1
                state.didApply([1])
            }
        }
        XCTAssertGreaterThan(queries, 0)
        XCTAssertLessThanOrEqual(queries, 3)
        XCTAssertEqual(updates, 0)
        XCTAssertFalse(state.shouldQuery([1]))
        XCTAssertTrue(state.shouldQuery([1, 2]))
    }

    func testFilterRetriesWindowRegistrationAndUpdatesOnlyWhenMatchedSetChanges() {
        var state = ScreenRecordingWindowFilterState(requested: [1], applied: [1])
        XCTAssertFalse(state.shouldQuery([1]))
        XCTAssertTrue(state.shouldQuery([1, 2, 3]))
        XCTAssertTrue(state.needsUpdate([1, 2]))
        state.didApply([1, 2])
        XCTAssertTrue(state.shouldQuery([1, 2, 3]))
        XCTAssertFalse(state.needsUpdate([1, 2]))
        XCTAssertTrue(state.shouldQuery([1, 2, 3]))
        XCTAssertTrue(state.needsUpdate([1, 2, 3]))
        state.didApply([1, 2, 3])
        XCTAssertFalse(state.shouldQuery([1, 2, 3]))
        XCTAssertTrue(state.shouldQuery([]))
        XCTAssertTrue(state.needsUpdate([]))
        state.didApply([])
        XCTAssertFalse(state.shouldQuery([]))
    }

    func testFilterBoundsFailedRefreshesAndRestartsOnNewRequest() {
        var state = ScreenRecordingWindowFilterState(requested: [], applied: [])
        var attempts = 0
        for _ in 0..<30 where state.shouldQuery([1]) {
            attempts += 1
            // A failed lookup or update never commits a new applied set.
            XCTAssertTrue(state.needsUpdate([1]))
        }
        XCTAssertGreaterThan(attempts, 1)
        XCTAssertLessThanOrEqual(attempts, 3)
        XCTAssertTrue(state.shouldQuery([2]))
        XCTAssertTrue(state.needsUpdate([2]))
        state.didApply([2])
        XCTAssertFalse(state.shouldQuery([2]))
    }

    func testTrimRangeClampsBoundsAndPreservesMinimumSpan() {
        let initial = ScreenRecordingTrimRange.full(seconds: 10)
        XCTAssertEqual(initial.start, 0)
        XCTAssertEqual(initial.end, 10)
        XCTAssertFalse(initial.isTrimmed)

        let movedStart = initial.updatingStart(9.9)
        XCTAssertEqual(movedStart.start, 10 - ScreenRecordingTrimRange.minimumClipSeconds, accuracy: 0.001)
        XCTAssertEqual(movedStart.end, 10, accuracy: 0.001)
        XCTAssertTrue(movedStart.isTrimmed)

        let narrowed = ScreenRecordingTrimRange(start: 2, end: 8, totalSeconds: 10)
        let movedEnd = narrowed.updatingEnd(1.0)
        XCTAssertEqual(movedEnd.end, 2 + ScreenRecordingTrimRange.minimumClipSeconds, accuracy: 0.001)
        XCTAssertEqual(movedEnd.start, 2, accuracy: 0.001)

        let shortClip = ScreenRecordingTrimRange(start: -5, end: 5, totalSeconds: 0.1)
        XCTAssertEqual(shortClip.start, 0, accuracy: 0.001)
        XCTAssertEqual(shortClip.end, 0.1, accuracy: 0.001)
    }

    func testPreferencesPersistSelectedFormatAndCountdown() throws {
        let suite = "SevenTests.ScreenRecording.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = ScreenRecordingPreferences(defaults: defaults)
        XCTAssertFalse(prefs.countdownEnabled)
        XCTAssertEqual(prefs.selectedFormat, .mp4)

        prefs.selectedFormat = .gif
        XCTAssertEqual(prefs.selectedFormat, .gif)

        // Selecting GIF disables microphone in recording configuration even if requested.
        let region = ScreenshotScrollCaptureRegion(displayID: 1, viewport: CGRect(x: 0, y: 0, width: 100, height: 100), displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let gifConfig = ScreenRecordingConfiguration(region: region, excludedWindows: [], microphoneEnabled: true, targetFormat: .gif)
        XCTAssertFalse(gifConfig.microphoneEnabled)
        let mp4Config = ScreenRecordingConfiguration(region: region, excludedWindows: [], microphoneEnabled: true, targetFormat: .mp4)
        XCTAssertTrue(mp4Config.microphoneEnabled)

        prefs.countdownEnabled = true
        XCTAssertTrue(prefs.countdownEnabled)
        XCTAssertEqual(prefs.countdownDuration, .three)

        prefs.countdownDuration = .six
        XCTAssertEqual(prefs.countdownDuration, .six)
        XCTAssertEqual(prefs.countdownDuration.seconds, 6)
        XCTAssertTrue(prefs.countdownEnabled)

        prefs.countdownDuration = .nine
        XCTAssertEqual(prefs.countdownDuration, .nine)

        prefs.countdownDuration = .off
        XCTAssertFalse(prefs.countdownEnabled)
        XCTAssertEqual(prefs.countdownDuration, .off)

        // Legacy boolean countdown preference migrates cleanly to 3 seconds when the new key is absent.
        defaults.removeObject(forKey: ScreenRecordingPreferences.countdownSecondsKey)
        defaults.set(true, forKey: ScreenRecordingPreferences.countdownKey)
        XCTAssertEqual(prefs.countdownDuration, .three)
    }

    func testEncodedPixelDimensionsStayEvenAndGIFQualityCapsLongSideWithoutUpscaling() {
        let odd = ScreenRecordingConfiguration.encodedPixelSize(sourceSize: CGSize(width: 301.5, height: 199.5), pixelScale: 1)
        XCTAssertEqual(odd.width % 2, 0)
        XCTAssertEqual(odd.height % 2, 0)
        XCTAssertGreaterThanOrEqual(odd.width, 2)
        XCTAssertGreaterThanOrEqual(odd.height, 2)

        let small = ScreenRecordingGIFQuality.high.outputPixelSize(for: CGSize(width: 400, height: 300))
        XCTAssertEqual(small.width, 400)
        XCTAssertEqual(small.height, 300)

        let retina = ScreenRecordingGIFQuality.light.outputPixelSize(for: CGSize(width: 2880, height: 1800))
        XCTAssertEqual(retina.width, 720)
        XCTAssertEqual(retina.height, 450)
    }

    func testLaunchCleanupOnlyDeletesExpiredOwnedDirectories() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let now = Date()
        func folder(_ name: String, age: TimeInterval) throws -> URL {
            let url = root.appending(path: name, directoryHint: .isDirectory)
            try files.createDirectory(at: url, withIntermediateDirectories: false)
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.fileSystemPath)
            return url
        }
        let share = try folder(ScreenshotSharingSession.prefix + UUID().uuidString, age: 301)
        let drag = try folder(ScreenshotShelfDragExport.prefix + UUID().uuidString, age: 301)
        let active = try ScreenRecordingTemporaryStore.makeSessionDirectory(in: root)
        let later = try folder(ScreenRecordingTemporaryStore.workspacePrefix + "2147483647-" + UUID().uuidString, age: -5)
        let malformed = try folder(ScreenRecordingTemporaryStore.workspacePrefix + "2147483647-not-a-uuid", age: 100_000)
        let unrelated = try folder("Seven-Other-" + UUID().uuidString, age: 100_000)
        let link = root.appending(path: ScreenRecordingTemporaryStore.workspacePrefix + "2147483647-" + UUID().uuidString)
        try files.createSymbolicLink(at: link, withDestinationURL: unrelated)
        let ordinary = root.appending(path: ScreenshotSharingSession.prefix + UUID().uuidString)
        try Data([1]).write(to: ordinary)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: ordinary.fileSystemPath)

        ScreenshotTemporaryDirectory.removeExpired(from: root, now: now)
        XCTAssertFalse(files.fileExists(atPath: share.fileSystemPath))
        for url in [drag, active, later, malformed, unrelated, link, ordinary] {
            XCTAssertTrue(files.fileExists(atPath: url.fileSystemPath))
        }
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.fileSystemPath), unrelated.fileSystemPath)
    }

    func testCleanupKeepsActiveRecordingEvenWhenOld() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let active = try ScreenRecordingTemporaryStore.makeSessionDirectory(in: root)
        let abandoned = root.appending(path: ScreenRecordingTemporaryStore.workspacePrefix + "2147483647-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        ScreenshotTemporaryDirectory.removeExpired(from: root, now: Date().addingTimeInterval(100_000))
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.fileSystemPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.fileSystemPath))
    }

    @MainActor
    func testOrdinaryCaptureCancellationPreservesRecordingAndPreview() async throws {
        let app = AppDelegate()
        let recording = ScreenRecordingWindowController(rect: CGRect(x: 40, y: 40, width: 250, height: 150), onFinished: { _ in true })
        app.screenRecording = recording
        app.cancelScreenshotWork()
        XCTAssertTrue(app.screenRecording === recording)
        recording.cancelAndClose()
        app.screenRecording = nil
        let preview = try await makePreviewController()
        defer { preview.close() }
        app.screenRecordingPreview = preview
        app.cancelScreenshotWork()
        XCTAssertTrue(app.screenRecordingPreview === preview)
        XCTAssertTrue(FileManager.default.fileExists(atPath: preview.clip.fileURL.fileSystemPath))
    }

    @MainActor
    func testRecordingStartCancelledBeforeItReturnsDoesNotLeaveCaptureRunning() async throws {
        let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rect = CGRect(x: 100, y: 100, width: 320, height: 180)
        let clip = ScreenRecordingClip(fileURL: dir.appending(path: "raw.mp4"), workspaceDirectory: dir,
                                       pixelSize: rect.size, seconds: 1, hasAudio: false, targetFormat: .mp4,
                                       captureRect: rect, screenFrame: rect)
        let engine = ClipEngine(clip)
        let started = expectation(description: "Start pending")
        let cancelled = expectation(description: "Cancellation requested")
        var pending: CheckedContinuation<Void, Never>?
        engine.startBarrier = {
            await withCheckedContinuation { pending = $0; started.fulfill() }
        }
        engine.onCancel = { cancelled.fulfill() }
        let controller = ScreenRecordingWindowController(rect: rect, makeEngine: { engine }, onFinished: { _ in true })
        controller.handleGlobalShortcut()
        await fulfillment(of: [started], timeout: 2)
        controller.cancelAndClose()
        await fulfillment(of: [cancelled], timeout: 2)
        let cleaned = expectation(description: "Late start cleaned up")
        engine.onCancel = { cleaned.fulfill() }
        pending?.resume()
        await fulfillment(of: [cleaned], timeout: 2)
        XCTAssertFalse(engine.running)
    }

    @MainActor
    func testOnlyTheShortcutThatStopsARecordingWorksWhileAnAlertIsOpen() async throws {
        _ = NSApplication.shared
        let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rect = CGRect(x: 100, y: 100, width: 320, height: 180)
        let clip = ScreenRecordingClip(fileURL: dir.appending(path: "raw.mp4"), workspaceDirectory: dir,
                                       pixelSize: rect.size, seconds: 1, hasAudio: false, targetFormat: .mp4,
                                       captureRect: rect, screenFrame: rect)
        let engine = ClipEngine(clip)
        let controller = ScreenRecordingWindowController(rect: rect, makeEngine: { engine }, onFinished: { _ in true })
        defer { controller.cancelAndClose() }
        let app = AppDelegate()
        app.screenRecording = controller
        func allowedDuringAlert() -> [Bool] {
            var allowed: [Bool] = []
            let alert = NSAlert()
            alert.messageText = "test"
            let inspect = Timer(timeInterval: 0.1, repeats: false) { _ in
                MainActor.assumeIsolated {
                    allowed = [app.imageEntryShortcuts.record, app.regionCaptureHotKeyManager].map(app.canRunShortcut)
                    NSApp.abortModal()
                }
            }
            RunLoop.main.add(inspect, forMode: .modalPanel)
            _ = alert.runModal()
            return allowed
        }
        XCTAssertEqual(allowedDuringAlert(), [false, false], "录制尚未开始")
        controller.handleGlobalShortcut()
        for _ in 0..<200 where !controller.phase.isRecordingActive { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(controller.phase.isRecordingActive)
        XCTAssertEqual(allowedDuringAlert(), [true, false])
        XCTAssertTrue(app.canRunShortcut(app.historyHotKeyManager), "录制不影响其他快捷键")
    }

    /// An alert opened from a main-actor task keeps every other such task waiting, including the ones that start and stop
    /// the engine, while frames keep arriving on the writer's own queue.
    @MainActor
    func testStoppingBehindAnAlertCutsTheRecordingAtOnceEvenWhileTheEngineIsStarting() async throws {
        _ = NSApplication.shared
        let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rect = CGRect(x: 100, y: 100, width: 320, height: 180)
        let clip = ScreenRecordingClip(fileURL: dir.appending(path: "raw.mp4"), workspaceDirectory: dir,
                                       pixelSize: rect.size, seconds: 1, hasAudio: false, targetFormat: .mp4,
                                       captureRect: rect, screenFrame: rect)
        for stage in ["未启动", "启动中", "已启动"] {
            let engine = ClipEngine(clip)
            engine.stopError = ScreenRecordingError.emptyRecording
            var pending: CheckedContinuation<Void, Never>?
            if stage == "启动中" {
                engine.startBarrier = {
                    engine.running = true
                    await withCheckedContinuation { pending = $0 }
                }
            }
            var cutWhileAlertIsOpen = false
            engine.onPause = { cutWhileAlertIsOpen = NSApp.modalWindow != nil }
            var errors = 0
            let controller = ScreenRecordingWindowController(rect: rect, makeEngine: { engine }, presentAlert: { _ in errors += 1; return .OK },
                                                             onFinished: { _ in true })
            defer { controller.cancelAndClose() }
            let app = AppDelegate()
            app.screenRecording = controller
            controller.handleGlobalShortcut()
            XCTAssertTrue(controller.phase.isRecordingActive)
            if stage != "未启动" {
                for _ in 0..<200 where !engine.running { try await Task.sleep(for: .milliseconds(10)) }
                try await Task.sleep(for: .milliseconds(50))
            }
            let alert = NSAlert()
            alert.messageText = "test"
            let stop = Timer(timeInterval: 0.1, repeats: false) { _ in
                MainActor.assumeIsolated { app.screenRecording?.handleGlobalShortcut(); NSApp.abortModal() }
            }
            RunLoop.main.add(stop, forMode: .modalPanel)
            _ = alert.runModal()
            XCTAssertEqual(cutWhileAlertIsOpen, stage != "未启动", "\(stage)：按下快捷键后的画面和声音不再录入")
            pending?.resume()
            for _ in 0..<200 where controller.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(controller.phase, .ready, stage)
            XCTAssertEqual(errors, 1, "\(stage)：没有画面时说明原因")
            XCTAssertEqual(engine.running, stage != "未启动", "\(stage)：提示关闭后不再开始录制")
        }
    }

    func testTemporaryStoreStagesIndependentCopyAndCleansOnlyStaleFolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SevenTests-RecTemp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory(in: root)
        let source = workspace.appending(path: "raw.mp4")
        try Data("video-bytes".utf8).write(to: source)

        let staged = try ScreenRecordingTemporaryStore.stageForDelivery(source: source, filename: "clip.mp4", temporaryDirectory: root)
        staged.retainForReceiver()

        // Removing the session workspace must not break the staged delivery file.
        try FileManager.default.removeItem(at: workspace)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.fileURL.fileSystemPath))
        XCTAssertEqual(try Data(contentsOf: staged.fileURL), Data("video-bytes".utf8))

        // Create an abandoned workspace and an expired export directory.
        let abandoned = root.appending(path: ScreenRecordingTemporaryStore.workspacePrefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        let expiredDir = root.appending(path: ScreenRecordingTemporaryStore.deliveryPrefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: expiredDir, withIntermediateDirectories: true)
        let oldDate = Date().addingTimeInterval(-(ScreenRecordingTemporaryStore.deliveryRetentionSeconds + 60))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: expiredDir.fileSystemPath)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: abandoned.fileSystemPath)

        ScreenshotTemporaryDirectory.removeExpired(from: root, now: Date())

        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.fileSystemPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredDir.fileSystemPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.fileURL.fileSystemPath))
    }

    func testExporterHandlesFullMP4TrimmedMP4AndGIFTranscode() async throws {
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let rawURL = workspace.appending(path: "raw.mp4")
        try await Self.writeSyntheticMP4(to: rawURL, width: 320, height: 180, frameCount: 30, fps: 30)

        let clip = ScreenRecordingClip(
            fileURL: rawURL,
            workspaceDirectory: workspace,
            pixelSize: CGSize(width: 320, height: 180),
            seconds: 1.0,
            hasAudio: false,
            targetFormat: .mp4,
            captureRect: CGRect(x: 100, y: 100, width: 320, height: 180),
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )

        // Full MP4 returns the source file directly.
        let fullRequest = ScreenRecordingExportRequest(
            format: .mp4,
            trim: .full(seconds: 1.0),
            gifQuality: .standard
        )
        let fullArtifact = try await ScreenRecordingExporter.export(clip: clip, request: fullRequest)
        XCTAssertEqual(fullArtifact.url, rawURL)
        XCTAssertEqual(fullArtifact.pixelSize, clip.pixelSize)
        XCTAssertGreaterThan(fullArtifact.byteSize, 0)

        // Trimmed MP4 outputs a shorter file in the workspace.
        let trimRequest = ScreenRecordingExportRequest(
            format: .mp4,
            trim: ScreenRecordingTrimRange(start: 0.2, end: 0.8, totalSeconds: 1.0),
            gifQuality: .standard
        )
        let trimmedArtifact = try await ScreenRecordingExporter.export(clip: clip, request: trimRequest)
        XCTAssertNotEqual(trimmedArtifact.url, rawURL)
        XCTAssertGreaterThan(trimmedArtifact.byteSize, 0)
        XCTAssertEqual(trimmedArtifact.pixelSize, clip.pixelSize)

        // GIF export produces a valid multi-frame GIF within the requested quality bounds.
        let gifRequest = ScreenRecordingExportRequest(
            format: .gif,
            trim: ScreenRecordingTrimRange(start: 0.1, end: 0.9, totalSeconds: 1.0),
            gifQuality: .light
        )
        let gifArtifact = try await ScreenRecordingExporter.export(clip: clip, request: gifRequest)
        XCTAssertEqual(gifArtifact.format, .gif)
        XCTAssertGreaterThan(gifArtifact.byteSize, 0)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(gifArtifact.url as CFURL, nil))
        XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(source), 2)
        let firstFrame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(gifArtifact.pixelSize, CGSize(width: firstFrame.width, height: firstFrame.height))
        XCTAssertLessThanOrEqual(max(firstFrame.width, firstFrame.height), ScreenRecordingGIFQuality.light.maxLongSidePixels)
    }

    func testFailedAudioMixRejectsUnreadableSourceWithoutRemovingIt() async throws {
        let folder = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "damaged.mp4")
        let bytes = Data("broken movie".utf8)
        try bytes.write(to: source)
        let success = await ScreenRecordingEngine.mixAudioTracksIntoSingleTrack(
            sourceURL: source, destinationURL: folder.appending(path: "mix.mp4")
        )
        XCTAssertFalse(success)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testCancelledGIFDoesNotLeaveAnOutput() async throws {
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let url = workspace.appending(path: "source.mp4")
        try await Self.writeSyntheticMP4(to: url, width: 96, height: 64, frameCount: 150, fps: 15)
        let rect = CGRect(x: 0, y: 0, width: 96, height: 64)
        let clip = ScreenRecordingClip(fileURL: url, workspaceDirectory: workspace, pixelSize: rect.size,
                                       seconds: 10, hasAudio: false, targetFormat: .gif, captureRect: rect, screenFrame: rect)
        let request = ScreenRecordingExportRequest(format: .gif, trim: .full(seconds: 10), gifQuality: .standard)
        let task = Task { try await ScreenRecordingExporter.export(clip: clip, request: request) }
        // Wait until a destination exists so this exercises cancellation during encoding.
        for _ in 0..<1000 {
            if try FileManager.default.contentsOfDirectory(atPath: workspace.fileSystemPath).count > 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled export completed")
        } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(atPath: workspace.fileSystemPath)
        XCTAssertEqual(files, ["source.mp4"])
    }

    func testGIFPreservesRowOrientationAndChannelsAtNonAlignedWidth() async throws {
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let url = workspace.appending(path: "bands.mp4")
        let size = CGSize(width: 126, height: 64)
        try await Self.writeSyntheticMP4(to: url, width: 126, height: 64, frameCount: 5, fps: 10, colorBands: true)
        let rect = CGRect(origin: .zero, size: size)
        let clip = ScreenRecordingClip(fileURL: url, workspaceDirectory: workspace, pixelSize: size,
                                       seconds: 0.5, hasAudio: false, targetFormat: .gif, captureRect: rect, screenFrame: rect)
        let request = ScreenRecordingExportRequest(format: .gif, trim: .full(seconds: 0.5), gifQuality: .high)
        let artifact = try await ScreenRecordingExporter.export(clip: clip, request: request)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(artifact.url as CFURL, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(frame.width, 126)
        XCTAssertEqual(frame.height, 64)
        let bitmap = NSBitmapImageRep(cgImage: frame)
        let top = try XCTUnwrap(bitmap.colorAt(x: 120, y: 8)?.usingColorSpace(.sRGB))
        let bottom = try XCTUnwrap(bitmap.colorAt(x: 120, y: 56)?.usingColorSpace(.sRGB))
        // Compare dominant channels after H.264 decoding and GIF palette quantization.
        XCTAssertGreaterThan(top.redComponent - max(top.greenComponent, top.blueComponent), 0.5)
        XCTAssertGreaterThan(bottom.greenComponent - max(bottom.redComponent, bottom.blueComponent), 0.5)
    }

    func testGIFPreservesOneMinuteOfMotionAndStaticHolds() async throws {
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let size = CGSize(width: 48, height: 32)
        for still in [false, true] {
            let url = workspace.appending(path: still ? "still.mp4" : "motion.mp4")
            let fps = 15
            try await Self.writeSyntheticMP4(to: url, width: 48, height: 32, frameCount: still ? 2 : fps * 60,
                                             fps: Int32(fps), frameStep: still ? 450 : 1)
            let clip = ScreenRecordingClip(
                fileURL: url, workspaceDirectory: workspace, pixelSize: size, seconds: 60,
                hasAudio: false, targetFormat: .gif, captureRect: CGRect(origin: .zero, size: size),
                screenFrame: CGRect(origin: .zero, size: size)
            )
            let request = ScreenRecordingExportRequest(format: .gif, trim: .full(seconds: 60), gifQuality: .standard)
            let artifact = try await ScreenRecordingExporter.export(clip: clip, request: request)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(artifact.url as CFURL, nil))
            let count = CGImageSourceGetCount(source)
            XCTAssertLessThanOrEqual(count, ScreenRecordingSparseGIF.maximumFrameCount)
            var duration = 0.0
            for index in 0..<count {
                let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
                let gif = try XCTUnwrap(props[kCGImagePropertyGIFDictionary] as? [CFString: Any])
                duration += try XCTUnwrap(gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            }
            XCTAssertEqual(duration, 60, accuracy: 0.01, still ? "Static hold" : "Motion")
        }
    }

    func testUniqueFileURLAppendsNumericSuffixWhenFileExists() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "SevenTests-Save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = ScreenRecordingDelivery.uniqueFileURL(in: dir, filename: "Seven-Recording.mp4")
        XCTAssertEqual(first.lastPathComponent, "Seven-Recording.mp4")
        try Data("a".utf8).write(to: first)

        let second = ScreenRecordingDelivery.uniqueFileURL(in: dir, filename: "Seven-Recording.mp4")
        XCTAssertEqual(second.lastPathComponent, "Seven-Recording-2.mp4")
    }

    @MainActor
    func testRecordPurposeAndToolbarActionContracts() {
        XCTAssertTrue(FrozenCapturePurpose.record.permits(.cancel))
        XCTAssertTrue(FrozenCapturePurpose.record.permits(.fullScreen))
        XCTAssertTrue(FrozenCapturePurpose.record.permits(.previousArea))
        XCTAssertFalse(FrozenCapturePurpose.record.permits(.copyColor))

        XCTAssertTrue(ScreenshotToolbarAction.record.contexts.contains(.screenshotEdit))
        XCTAssertEqual(ScreenshotToolbarAction.record.defaultKey, "v")
        XCTAssertTrue(SettingsNavigationGroup.screenshot.sections.contains(.screenRecording))
    }

    func testRecordingSaveDoesNotClobberExistingFilesOnFailureOrCollision() throws {
        let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appending(path: "existing.mp4")
        let source = dir.appending(path: "source.mp4")
        try Data("old".utf8).write(to: first)
        XCTAssertThrowsError(try ScreenRecordingDelivery.place(source, at: .file(first), filename: first.lastPathComponent))
        XCTAssertEqual(try Data(contentsOf: first), Data("old".utf8))
        try Data("new".utf8).write(to: source)
        let second = try ScreenRecordingDelivery.place(source, at: .folder(dir), filename: first.lastPathComponent)
        XCTAssertEqual(second.lastPathComponent, "existing-2.mp4")
        XCTAssertEqual(try Data(contentsOf: first), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("new".utf8))
        _ = try ScreenRecordingDelivery.place(source, at: .file(first), filename: first.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: first), Data("new".utf8))
    }

    func testSmallRecordingSelectionsExpandWithinTheSelectedDisplay() {
        let display = CGRect(x: -1280, y: -200, width: 1280, height: 800)
        func expand(_ rect: CGRect) -> CGRect {
            ScreenRecordingSelection.expanded(rect, within: display)
        }
        let valid = CGRect(x: -900, y: -100, width: 300, height: 100)
        XCTAssertEqual(expand(valid), valid)
        XCTAssertEqual(expand(CGRect(x: -800, y: 120, width: 40, height: 150)),
                       CGRect(x: -830, y: 120, width: 100, height: 150))
        XCTAssertEqual(expand(CGRect(x: -800, y: 120, width: 150, height: 40)),
                       CGRect(x: -800, y: 90, width: 150, height: 100))
        for x in [display.minX, display.maxX - 5] {
            for y in [display.minY, display.maxY - 5] {
                let original = CGRect(x: x, y: y, width: 5, height: 5)
                let expanded = expand(original)
                XCTAssertEqual(expanded.size, CGSize(width: 100, height: 100))
                XCTAssertTrue(expanded.contains(original))
                XCTAssertTrue(display.contains(expanded))
            }
        }
    }

    @MainActor
    func testRecordingSelectionHandlesStopAtMinimumAndDoNotMoveOppositeCorner() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let tiny = CGRect(x: screen.frame.midX - 10, y: screen.frame.midY - 10, width: 20, height: 20)
        let controller = ScreenRecordingWindowController(rect: tiny, onFinished: { _ in true })
        defer { controller.cancelAndClose() }
        let window = try XCTUnwrap(controller.window)
        let border = try XCTUnwrap(window.contentView)
        let original = controller.captureRect
        XCTAssertTrue(original.contains(tiny))
        XCTAssertEqual(original.size, CGSize(width: 100, height: 100))
        func resize(by delta: CGFloat) throws {
            let rect = controller.captureRect
            let corner = CGPoint(x: rect.maxX - screen.frame.minX, y: rect.maxY - screen.frame.minY)
            func event(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: corner.x + offset, y: corner.y + offset),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            border.mouseDown(with: try event(.leftMouseDown, offset: 0))
            border.mouseDragged(with: try event(.leftMouseDragged, offset: delta))
            border.mouseUp(with: try event(.leftMouseUp, offset: delta))
        }
        try resize(by: 40)
        XCTAssertEqual(controller.captureRect.size, CGSize(width: 140, height: 140))
        try resize(by: -110)
        XCTAssertEqual(controller.captureRect, original)
    }

    func testWholeWindowScreenshotSelectionAllowsRecordHandoff() {
        let windowRect = CGRect(x: 120, y: 80, width: 900, height: 640)
        XCTAssertTrue(ScreenshotCaptureHandoffPolicy.allowsRecord(captureRect: windowRect, isWindowComposition: true))
        XCTAssertTrue(ScreenshotCaptureHandoffPolicy.allowsRecord(captureRect: windowRect, isWindowComposition: false))
        XCTAssertFalse(ScreenshotCaptureHandoffPolicy.allowsRecord(captureRect: nil, isWindowComposition: false))
        XCTAssertFalse(ScreenshotCaptureHandoffPolicy.allowsScroll(captureRect: windowRect, isWindowComposition: true))
        XCTAssertTrue(ScreenshotCaptureHandoffPolicy.allowsScroll(captureRect: windowRect, isWindowComposition: false))
    }

    @MainActor
    func testAsyncSaveToFixedDirectoryWritesArtifactOffMainActor() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SevenTests-AsyncSave-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destinationDir = root.appending(path: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appending(path: "clip.mp4")
        try Data("sample-mp4".utf8).write(to: source)
        let request = ScreenRecordingExportRequest(format: .mp4, trim: .full(seconds: 1), gifQuality: .standard)
        let artifact = ScreenRecordingExportArtifact(url: source, byteSize: 10, pixelSize: CGSize(width: 320, height: 180), format: .mp4, request: request)

        let suite = "SevenTests.SavePrefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ScreenshotSaveLocation.folder.rawValue, forKey: ScreenshotSavePreferences.locationKey)
        defaults.set(destinationDir.fileSystemPath, forKey: ScreenshotSavePreferences.folderKey)
        let prefs = ScreenshotSavePreferences(defaults: defaults)

        // Delay the file queue until the recording window has released its workspace.
        let gate = DispatchSemaphore(value: 0)
        ScreenshotSaveQueue.run({ _ = gate.wait(timeout: .now() + 2) }, completion: { _ in })
        let saved: URL? = try await withCheckedThrowingContinuation { continuation in
            ScreenRecordingDelivery.save(artifact: artifact, preferences: prefs) { result in
                continuation.resume(with: result)
            }
            try? FileManager.default.removeItem(at: source)
            gate.signal()
        }
        let savedURL = try XCTUnwrap(saved)
        XCTAssertEqual(savedURL.deletingLastPathComponent().standardizedFileURL, destinationDir.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: savedURL), Data("sample-mp4".utf8))
    }

    func testCaptureRateUsesStoredMP4RateAndIndependentGIFQuality() throws {
        let suite = "SevenTests.Recording.FrameRate.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScreenRecordingPreferences(defaults: defaults)
        for fps in [15, 24, 30, 60] {
            prefs.frameRate = try XCTUnwrap(ScreenRecordingFrameRate(rawValue: fps))
            for (quality, expected) in [(ScreenRecordingGIFQuality.light, 10), (.standard, 15), (.high, 20)] {
                prefs.gifQuality = quality
                let restored = ScreenRecordingPreferences(defaults: defaults)
                XCTAssertEqual(restored.captureFramesPerSecond(for: .mp4), Int32(fps))
                XCTAssertEqual(restored.captureFramesPerSecond(for: .gif), Int32(expected))
            }
        }
    }

    func testPreferencesPersistNewRecordingSettingsAndAudioGating() throws {
        let suite = "SevenTests.ScreenRecording.V2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = ScreenRecordingPreferences(defaults: defaults)
        XCTAssertEqual(prefs.mp4Quality, .standard)
        XCTAssertEqual(prefs.frameRate, .fps30)
        XCTAssertEqual(prefs.microphoneDeviceID, ScreenRecordingMicrophoneDevice.systemDefaultID)
        XCTAssertTrue(prefs.showsCursor)
        XCTAssertTrue(prefs.showsClickRipple)
        XCTAssertFalse(prefs.showsKeystrokes)

        prefs.mp4Quality = .light
        prefs.frameRate = .fps60
        prefs.microphoneDeviceID = "usb-mic-1"
        prefs.showsCursor = false
        prefs.showsClickRipple = false
        prefs.showsKeystrokes = true

        XCTAssertEqual(prefs.mp4Quality, .light)
        XCTAssertEqual(prefs.frameRate, .fps60)
        XCTAssertEqual(prefs.microphoneDeviceID, "usb-mic-1")
        XCTAssertFalse(prefs.showsCursor)
        XCTAssertFalse(prefs.showsClickRipple)
        XCTAssertTrue(prefs.showsKeystrokes)

        let region = ScreenshotScrollCaptureRegion(
            displayID: 1,
            viewport: CGRect(x: 0, y: 0, width: 200, height: 150),
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let gifConfig = ScreenRecordingConfiguration(
            region: region,
            excludedWindows: [],
            microphoneEnabled: true,
            systemAudioEnabled: true,
            targetFormat: .gif
        )
        XCTAssertFalse(gifConfig.microphoneEnabled)
        XCTAssertFalse(gifConfig.systemAudioEnabled)

        let mp4Config = ScreenRecordingConfiguration(
            region: region,
            excludedWindows: [],
            microphoneEnabled: true,
            systemAudioEnabled: true,
            targetFormat: .mp4,
            framesPerSecond: 60
        )
        XCTAssertTrue(mp4Config.microphoneEnabled)
        XCTAssertTrue(mp4Config.systemAudioEnabled)
        XCTAssertEqual(mp4Config.framesPerSecond, 60)
    }

    func testKeystrokeFormatterRejectsPlainTextAndFormatsShortcuts() {
        // Plain typing and Shift-only characters must never be exposed (password safety).
        XCTAssertNil(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_ANSI_A), modifiers: [], charactersIgnoringModifiers: "a"))
        XCTAssertNil(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_ANSI_1), modifiers: [], charactersIgnoringModifiers: "1"))
        XCTAssertNil(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_ANSI_A), modifiers: [.shift], charactersIgnoringModifiers: "A"))
        XCTAssertNil(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_ANSI_1), modifiers: [.shift], charactersIgnoringModifiers: "!"))
        XCTAssertNil(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_Space), modifiers: [], charactersIgnoringModifiers: " "))

        // Modifier combinations and special/function keys are formatted cleanly.
        XCTAssertEqual(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_ANSI_C), modifiers: [.command], charactersIgnoringModifiers: "c"), "⌘C")
        XCTAssertEqual(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_ANSI_4), modifiers: [.command, .shift], charactersIgnoringModifiers: "4"), "⇧⌘4")
        XCTAssertEqual(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_Space), modifiers: [.option], charactersIgnoringModifiers: " "), "⌥Space")
        XCTAssertEqual(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_Escape), modifiers: [], charactersIgnoringModifiers: nil), "Esc")
        XCTAssertEqual(ScreenRecordingKeystrokeFormatter.format(keyCode: UInt16(kVK_F5), modifiers: [], charactersIgnoringModifiers: nil), "F5")
    }

    func testCursorPressHoldsUntilLastAcceptedButtonIsReleased() {
        var press = ScreenRecordingCursorPress()
        // A click on a recorder control was never accepted by the overlay.
        XCTAssertEqual(press.sample(pressedButtons: 1, at: 0), 1)
        press.press(right: false, at: 1)
        XCTAssertEqual(press.sample(pressedButtons: 1, at: 2), 0.85, accuracy: 0.001)
        press.press(right: true, at: 2)
        XCTAssertEqual(press.sample(pressedButtons: 2, at: 3), 0.85, accuracy: 0.001)
        XCTAssertEqual(press.sample(pressedButtons: 0, at: 4), 0.85, accuracy: 0.001)
        XCTAssertGreaterThan(press.sample(pressedButtons: 0, at: 4.07), 1)
        XCTAssertEqual(press.sample(pressedButtons: 0, at: 5), 1)
    }

    func testCursorShortClickAndRapidRepressStayContinuous() {
        var press = ScreenRecordingCursorPress()
        press.press(right: true, at: 0)
        _ = press.sample(pressedButtons: 0, at: 0.01)
        XCTAssertEqual(press.sample(pressedButtons: 0, at: 0.09), 0.85, accuracy: 0.001)
        let rebound = press.sample(pressedButtons: 0, at: 0.16)
        XCTAssertGreaterThan(rebound, 1)
        press.press(right: false, at: 0.16)
        XCTAssertEqual(press.sample(pressedButtons: 1, at: 0.16), rebound, accuracy: 0.001)
        XCTAssertEqual(press.sample(pressedButtons: 1, at: 0.5), 0.85, accuracy: 0.001)
    }

    func testCursorZoomPreservesOffCenterHotSpotAndOnlyDrawsInRecording() throws {
        let canvas = CGRect(x: 0, y: 0, width: 120, height: 80)
        let image = try Self.makeRasterFrame(width: 20, height: 30, r: 255, g: 0, b: 0).image
        let compositor = ScreenRecordingOverlayCompositor()
        for zoom in [CGFloat(1), 0.85, 1.04] {
            let frame = ScreenRecordingCursorFrame(
                image: image, normalizedPoint: CGPoint(x: 0.25, y: 0.75), size: CGSize(width: 10, height: 15),
                hotSpot: CGPoint(x: 2, y: 3), zoom: zoom
            )
            let rect = frame.rect(in: canvas, scale: 2)
            XCTAssertEqual(rect.minX + 4 * zoom, 30, accuracy: 0.001)
            XCTAssertEqual(rect.maxY - 6 * zoom, 60, accuracy: 0.001)
            compositor.setRecordingCursor(frame)
            XCTAssertTrue(compositor.hasVisibleContent(recording: true))
            XCTAssertFalse(compositor.hasVisibleContent())
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 120 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.clear(canvas)
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let alpha = ((79 - 60) * 120 + 30) * 4 + 3
            compositor.draw(in: context, canvasRect: canvas, scale: 2)
            XCTAssertEqual(pixels[alpha], 0)
            compositor.draw(in: context, canvasRect: canvas, scale: 2, recording: true)
            XCTAssertEqual(pixels[alpha], 255)
        }
        let lastRevision = compositor.currentRevision
        compositor.setRecordingCursor(nil)
        XCTAssertGreaterThan(compositor.currentRevision, lastRevision)
        XCTAssertFalse(compositor.hasVisibleContent(recording: true))
    }

    func testOverlayCompositorAutoFadesAllAnnotationTools() {
        let compositor = ScreenRecordingOverlayCompositor()
        let t0: TimeInterval = 100.0
        let customColor = ScreenRecordingStrokeColor(nsColor: .systemBlue)

        for tool in ScreenRecordingAnnotationTool.allCases {
            compositor.beginStroke(tool: tool, color: customColor, at: CGPoint(x: 0.1, y: 0.1))
            compositor.appendPoint(CGPoint(x: 0.6, y: 0.6))
            compositor.endStroke(at: t0)
        }

        XCTAssertTrue(compositor.hasVisibleContent(at: t0))
        XCTAssertTrue(compositor.hasAnimatedContent(at: t0))
        // Still visible during the hold window (2.5s).
        XCTAssertTrue(compositor.hasVisibleContent(at: t0 + Design.ScreenRecording.annotationHoldSeconds - 0.1))
        XCTAssertTrue(compositor.hasAnimatedContent(at: t0 + Design.ScreenRecording.annotationHoldSeconds + 0.1))

        // After hold + fade elapses, pen, arrow, and rectangle all vanish automatically.
        let afterFade = t0 + Design.ScreenRecording.annotationHoldSeconds + Design.ScreenRecording.annotationFadeSeconds + 0.1
        XCTAssertFalse(compositor.hasVisibleContent(at: afterFade))
        XCTAssertFalse(compositor.hasAnimatedContent(at: afterFade))

        // Ripples and keystrokes appear and expire cleanly.
        compositor.addClickRipple(at: CGPoint(x: 0.5, y: 0.5), isRightClick: false, now: t0)
        compositor.showKeystroke("⌘K", now: t0)
        XCTAssertTrue(compositor.hasAnimatedContent(at: t0 + 0.1))
        XCTAssertFalse(compositor.hasVisibleContent(at: t0 + Design.ScreenRecording.keystrokeLifetime + 0.2))
    }

    func testSparseGIFDetectsDirtyRectCapsAt600FramesAndEncodesValidGIF() throws {
        // Long recordings clamp FPS so total frame count stays within the 600-frame memory cap.
        let cappedFPS = ScreenRecordingSparseGIF.effectiveFramesPerSecond(requestedFPS: 20, clipSeconds: 120)
        XCTAssertLessThanOrEqual(Int((cappedFPS * 120).rounded()), ScreenRecordingSparseGIF.maximumFrameCount)

        let base = try Self.makeRasterFrame(width: 64, height: 64, r: 20, g: 30, b: 40)
        let same = try Self.makeRasterFrame(width: 64, height: 64, r: 20, g: 30, b: 40)
        XCTAssertNil(ScreenRecordingSparseGIF.changedRect(current: same.rgba, previous: base.rgba, width: 64, height: 64))

        let patched = try Self.makeRasterFrame(
            width: 64, height: 64, r: 20, g: 30, b: 40,
            patchRect: CGRect(x: 16, y: 20, width: 12, height: 10),
            patchColor: (240, 40, 40)
        )
        let dirty = try XCTUnwrap(ScreenRecordingSparseGIF.changedRect(current: patched.rgba, previous: base.rgba, width: 64, height: 64))
        XCTAssertLessThan(dirty.width, 64)
        XCTAssertLessThan(dirty.height, 64)
        XCTAssertGreaterThanOrEqual(dirty.width, 12)
        XCTAssertGreaterThanOrEqual(dirty.height, 10)

        let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "sparse.gif")
        let stream = try ScreenRecordingSparseGIF.Stream(url: url, width: 64, height: 64)
        try stream.append(image: base.image, rgba: base.rgba, tick: 0)
        try stream.append(image: same.image, rgba: same.rgba, tick: 10)
        try stream.append(image: patched.image, rgba: patched.rgba, tick: 20)
        try stream.finish(at: 40)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
    }

    func testMP4QualityCapsCaptureDimensionsAndReusesRecording() async throws {
        let lightSize = ScreenRecordingMP4Quality.light.outputPixelSize(for: CGSize(width: 2561, height: 1441))
        XCTAssertEqual(lightSize.width % 2, 0)
        XCTAssertEqual(lightSize.height % 2, 0)
        XCTAssertLessThanOrEqual(max(lightSize.width, lightSize.height), 1280)

        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let rect = CGRect(x: 0, y: 0, width: 800, height: 450)
        let region = ScreenshotScrollCaptureRegion(displayID: 1, viewport: rect, displayFrame: rect)
        let quality = ScreenRecordingQuality(mp4: .light, gif: .light)
        let configuration = ScreenRecordingConfiguration(
            region: region, excludedWindows: [], microphoneEnabled: false, targetFormat: .mp4, quality: quality
        )
        let target = configuration.captureSize(sourceSize: rect.size, pixelScale: 2)
        let size = CGSize(width: target.width, height: target.height)
        XCTAssertEqual(size, CGSize(width: 1280, height: 720))
        let rawURL = workspace.appending(path: "raw.mp4")
        try await Self.writeSyntheticMP4(to: rawURL, width: target.width, height: target.height, frameCount: 6, fps: 30)
        let clip = ScreenRecordingClip(
            fileURL: rawURL, workspaceDirectory: workspace, pixelSize: size, seconds: 6.0 / 30.0, hasAudio: false,
            targetFormat: .mp4, captureRect: rect, screenFrame: rect, quality: quality
        )
        let lightRequest = ScreenRecordingExportRequest(format: .mp4, trim: .full(seconds: clip.seconds), gifQuality: .light)
        let lightArtifact = try await ScreenRecordingExporter.export(clip: clip, request: lightRequest)
        XCTAssertEqual(lightArtifact.url, rawURL)
        XCTAssertEqual(lightArtifact.pixelSize, size)
        XCTAssertGreaterThan(lightArtifact.byteSize, 0)

        let gifRequest = ScreenRecordingExportRequest(format: .gif, trim: .full(seconds: clip.seconds), gifQuality: .light)
        let gif = try await ScreenRecordingExporter.export(clip: clip, request: gifRequest)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(gif.url as CFURL, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(gif.pixelSize, CGSize(width: frame.width, height: frame.height))
        XCTAssertEqual(gif.pixelSize, CGSize(width: 720, height: 405))
    }

    func testRecordingPhasePauseHelpers() {
        let active = ScreenRecordingPhase.recording(microphoneEnabled: true, systemAudioEnabled: true, paused: false)
        XCTAssertTrue(active.isRecordingActive)
        XCTAssertFalse(active.isPaused)

        let paused = ScreenRecordingPhase.recording(microphoneEnabled: true, systemAudioEnabled: false, paused: true)
        XCTAssertTrue(paused.isRecordingActive)
        XCTAssertTrue(paused.isPaused)

        XCTAssertFalse(ScreenRecordingPhase.ready.isRecordingActive)
        XCTAssertFalse(ScreenRecordingPhase.finishing.isPaused)
    }

    private final class ClipEngine: ScreenRecordingEngineProtocol {
        var onUnexpectedFailure: ((Error) -> Void)?
        var onLowDiskSpace: (() -> Void)?
        var onAudioLevels: ((ScreenRecordingAudioLevels) -> Void)?
        var overlayCompositor: ScreenRecordingOverlayCompositor?
        let clip: ScreenRecordingClip
        init(_ clip: ScreenRecordingClip) { self.clip = clip }
        var onStart: (() -> Void)?
        var running = false
        var onPause: (() -> Void)?
        var startBarrier: (() async -> Void)?
        var onCancel: (() -> Void)?
        func start(configuration: ScreenRecordingConfiguration) async throws {
            await startBarrier?()
            running = true
            onStart?()
        }
        func pause() { if running { onPause?() } }
        func resume() {}
        var stopError: Error?
        func stop() async throws -> ScreenRecordingClip { if let stopError { throw stopError }; return clip }
        func cancel() async { running = false; onCancel?() }
    }

    @MainActor
    func testRecordingConfirmationDuringStartupPausesLateEngine() async throws {
        let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rect = CGRect(x: 100, y: 100, width: 320, height: 180)
        let clip = ScreenRecordingClip(fileURL: dir.appending(path: "raw.mp4"), workspaceDirectory: dir,
                                       pixelSize: rect.size, seconds: 1, hasAudio: false, targetFormat: .mp4,
                                       captureRect: rect, screenFrame: rect)
        let engine = ClipEngine(clip)
        let started = expectation(description: "Start suspended")
        let paused = expectation(description: "Paused after startup")
        var pending: CheckedContinuation<Void, Never>?
        engine.startBarrier = {
            await withCheckedContinuation { pending = $0; started.fulfill() }
        }
        engine.onPause = { paused.fulfill() }
        let controller = ScreenRecordingWindowController(rect: rect, makeEngine: { engine }, onFinished: { _ in true })
        defer { controller.cancelAndClose() }
        controller.handleGlobalShortcut()
        await fulfillment(of: [started], timeout: 2)
        controller.cancelSession()
        pending?.resume()
        await fulfillment(of: [paused], timeout: 2)
    }

    @MainActor
    func testGIFLimitCountsOnlyActiveTimeAndOpensPreviewOnce() async throws {
        XCTAssertNil(ScreenRecordingExportFormat.gif.remainingWarningSeconds(at: 49.99))
        XCTAssertEqual(ScreenRecordingExportFormat.gif.remainingWarningSeconds(at: 50), 10)
        XCTAssertEqual(ScreenRecordingExportFormat.gif.remainingWarningSeconds(at: 59.99), 1)
        XCTAssertNil(ScreenRecordingExportFormat.mp4.remainingWarningSeconds(at: 55))
        let suite = "SevenTests.RecordingLimit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScreenRecordingPreferences(defaults: defaults)
        prefs.countdownDuration = .off

        for format in ScreenRecordingExportFormat.allCases {
            prefs.selectedFormat = format
            let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
            let clip = ScreenRecordingClip(
                fileURL: dir.appending(path: "clip.mp4"), workspaceDirectory: dir,
                pixelSize: rect.size, seconds: 60, hasAudio: false, targetFormat: format,
                captureRect: rect, screenFrame: rect
            )
            let engine = ClipEngine(clip)
            let started = expectation(description: "Engine started")
            engine.onStart = { started.fulfill() }
            let edited = format == .gif ? expectation(description: "Time limit opens editor") : nil
            var now: TimeInterval = 0
            let controller = ScreenRecordingWindowController(
                rect: rect, preferences: prefs, makeEngine: { engine }, recordingUptime: { now },
                onFinished: { recording in
                    XCTAssertEqual(recording, clip)
                    XCTAssertEqual(format, .gif)
                    edited?.fulfill()
                    return true
                },
                onDeliveredDirectly: { _ in XCTFail("The recording limit must not copy or save.") }
            )
            defer { controller.cancelAndClose() }
            controller.handleGlobalShortcut()
            await fulfillment(of: [started], timeout: 2)
            now = 55
            controller.togglePause()
            now += 90
            controller.updateRecordingLimit()
            XCTAssertTrue(controller.phase.isPaused)
            controller.togglePause()
            now += 4.5
            controller.updateRecordingLimit()
            XCTAssertTrue(controller.phase.isRecordingActive)
            now += 0.5
            controller.updateRecordingLimit()
            controller.updateRecordingLimit()
            if let edited {
                XCTAssertEqual(controller.phase, .finishing)
                await fulfillment(of: [edited], timeout: 2)
            } else {
                now += 3600
                controller.updateRecordingLimit()
                XCTAssertTrue(controller.phase.isRecordingActive)
            }
        }
    }

    @MainActor
    func testLowDiskAlertFollowsThePreviewAndIsSkippedWhenItNeverOpened() async throws {
        let suite = "SevenTests.RecordingLowDisk.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScreenRecordingPreferences(defaults: defaults)
        prefs.countdownDuration = .off
        for opened in [true, false] {
            let dir = try ScreenRecordingTemporaryStore.makeSessionDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
            let clip = ScreenRecordingClip(fileURL: dir.appending(path: "clip.mp4"), workspaceDirectory: dir,
                                           pixelSize: rect.size, seconds: 2, hasAudio: false, targetFormat: .mp4,
                                           captureRect: rect, screenFrame: rect)
            let engine = ClipEngine(clip)
            let started = expectation(description: "Engine started")
            engine.onStart = { started.fulfill() }
            var events: [String] = []
            let controller = ScreenRecordingWindowController(
                rect: rect, preferences: prefs, makeEngine: { engine },
                presentAlert: { _ in events.append("alert"); return .alertFirstButtonReturn },
                onFinished: { _ in await Task.yield(); events.append("preview"); return opened }
            )
            defer { controller.cancelAndClose() }
            controller.handleGlobalShortcut()
            await fulfillment(of: [started], timeout: 2)
            engine.onLowDiskSpace?()
            try await waitUntil { !events.isEmpty }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(events, opened ? ["preview", "alert"] : ["preview"])
        }
    }

    @MainActor
    func testRecordingCompletionRoutesAndWorkspaceOwnership() async throws {
        enum Action: CaseIterable { case shortcut, save, edit, copyFailure, cancelSave, saveFailure }
        let suite = "SevenTests.RecordingOutput.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScreenRecordingPreferences(defaults: defaults)
        prefs.countdownDuration = .off
        prefs.mp4Quality = .high

        for action in Action.allCases {
            let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
            defer { try? FileManager.default.removeItem(at: workspace) }
            let url = workspace.appending(path: "source.mp4")
            try Data("sample".utf8).write(to: url)
            let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
            let clip = ScreenRecordingClip(
                fileURL: url, workspaceDirectory: workspace, pixelSize: rect.size, seconds: 2,
                hasAudio: false, targetFormat: .mp4, captureRect: rect, screenFrame: rect
            )
            var events: [String] = []
            let output = ScreenRecordingDirectOutput(
                copy: { artifact in
                    XCTAssertEqual(artifact.url, url)
                    XCTAssertFalse(artifact.request.trim.isTrimmed)
                    events.append("copy")
                    if action == .copyFailure { throw ScreenRecordingError.exportFailed }
                    return (1, url)
                },
                save: { artifact, _ in
                    XCTAssertEqual(artifact.url, url)
                    events.append("save")
                    if action == .saveFailure { throw ScreenRecordingError.exportFailed }
                    return action == .cancelSave ? nil : url
                },
                playSound: { events.append("sound") }
            )
            let finished = expectation(description: "Recording output \(action)")
            let controller = ScreenRecordingWindowController(
                rect: rect, preferences: prefs, makeEngine: { ClipEngine(clip) }, output: output,
                onFinished: { original in
                    XCTAssertEqual(original, clip)
                    events.append("preview")
                    finished.fulfill()
                    return true
                },
                onDeliveredDirectly: { delivered in
                    XCTAssertEqual(delivered.recording.file, url)
                    XCTAssertEqual(delivered.savedFile, action == .save ? url : nil)
                    XCTAssertEqual(delivered.recording.format, .mp4)
                    XCTAssertEqual(delivered.recording.seconds, 2)
                    events.append("done")
                    finished.fulfill()
                }
            )
            defer { controller.cancelAndClose() }
            controller.handleGlobalShortcut()
            switch action {
            case .shortcut, .copyFailure: controller.handleGlobalShortcut()
            case .save, .cancelSave, .saveFailure: controller.finishAndSave()
            case .edit: controller.finishToPreview()
            }
            controller.handleGlobalShortcut()
            await fulfillment(of: [finished], timeout: 3)
            switch action {
            case .shortcut: XCTAssertEqual(events, ["copy", "sound", "done"])
            case .save: XCTAssertEqual(events, ["save", "sound", "done"])
            case .edit: XCTAssertEqual(events, ["preview"])
            case .copyFailure: XCTAssertEqual(events, ["copy", "preview"])
            case .cancelSave, .saveFailure: XCTAssertEqual(events, ["save", "preview"])
            }
            XCTAssertEqual(FileManager.default.fileExists(atPath: url.fileSystemPath), events.last == "preview")
        }
    }

    @MainActor
    func testRecordingFeedbackHasItsOwnPlayableResource() throws {
        let url = try XCTUnwrap(ScreenRecordingDelivery.completionSoundURL())
        XCTAssertNotEqual(url, ScreenshotCompletionSound.fileURL)
        XCTAssertGreaterThan(try AVAudioPlayer(contentsOf: url).duration, 0)
    }

    @MainActor
    func testRecordingSoundFallsBackWhenSystemResourceIsMissing() {
        let preferred = ScreenRecordingDelivery.completionSoundURL { _ in true }
        XCTAssertEqual(preferred?.lastPathComponent, "recordingDidFinish.wav")
        let fallback = ScreenRecordingDelivery.completionSoundURL { $0.hasSuffix("/Glass.aiff") }
        XCTAssertEqual(fallback?.lastPathComponent, "Glass.aiff")
        XCTAssertNil(ScreenRecordingDelivery.completionSoundURL { _ in false })
    }

    @MainActor
    func testPreviewSizeIsIndependentOfRecordingAspectAndScale() throws {
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        func frame(_ width: CGFloat, _ height: CGFloat) -> CGRect {
            let rect = CGRect(x: 50, y: 50, width: width, height: height)
            let clip = ScreenRecordingClip(
                fileURL: workspace.appending(path: "source.mp4"), workspaceDirectory: workspace,
                pixelSize: CGSize(width: width * 2, height: height * 2), seconds: 1,
                hasAudio: false, targetFormat: .mp4, captureRect: rect,
                screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
            )
            return ScreenRecordingPreviewWindowController.initialWindowFrame(for: clip)
        }
        let size = frame(640, 360).size
        XCTAssertEqual(frame(360, 640).size, size)
        XCTAssertEqual(frame(640, 640).size, size)
        XCTAssertEqual(frame(1280, 120).size, size)
    }

    @MainActor
    func testStopFailureSuspendsFullScreenOverlayBeforePresentingAlert() async throws {
        final class FailingStopEngine: ScreenRecordingEngineProtocol {
            var onUnexpectedFailure: ((Error) -> Void)?
            var onLowDiskSpace: (() -> Void)?
            var onAudioLevels: ((ScreenRecordingAudioLevels) -> Void)?
            var overlayCompositor: ScreenRecordingOverlayCompositor?
            func start(configuration: ScreenRecordingConfiguration) async throws {}
            func pause() {}
            func resume() {}
            func stop() async throws -> ScreenRecordingClip {
                throw ScreenRecordingError.emptyRecording
            }
            func cancel() async {}
        }

        struct NoOpEvents: ScreenshotScrollEventMonitoring {
            func addGlobal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? { nil }
            func addLocal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? { nil }
            func remove(_ monitor: Any) {}
        }

        let suite = "SevenTests.ScreenRecording.AlertSuspend.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScreenRecordingPreferences(defaults: defaults)
        prefs.countdownEnabled = false

        var observedOverlayIgnoredMouse: Bool?
        var observedOverlayVisible: Bool?
        var observedAlertLevel: NSWindow.Level?
        var controllerRef: ScreenRecordingWindowController?

        let controller = ScreenRecordingWindowController(
            rect: CGRect(x: 100, y: 100, width: 320, height: 200),
            preferences: prefs,
            events: NoOpEvents(),
            makeEngine: { FailingStopEngine() },
            presentAlert: { alert in
                observedOverlayIgnoredMouse = controllerRef?.window?.ignoresMouseEvents
                observedOverlayVisible = controllerRef?.window?.isVisible
                observedAlertLevel = alert.window.level
                return .alertFirstButtonReturn
            },
            onFinished: { _ in true }
        )
        controllerRef = controller
        defer { controller.cancelAndClose() }

        controller.showWindow(nil)
        // Start recording via global shortcut, let start() finish, then trigger stop via global shortcut.
        controller.handleGlobalShortcut()
        try await Task.sleep(for: .milliseconds(30))
        controller.handleGlobalShortcut()
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(observedOverlayIgnoredMouse, true)
        XCTAssertEqual(observedOverlayVisible, false)
        let alertLevel = try XCTUnwrap(observedAlertLevel)
        XCTAssertGreaterThan(alertLevel.rawValue, ScreenshotPresentation.overlayLevel.rawValue)
    }

    func testAudioLevelMeterNormalizesSilenceAndLoudPCM() throws {
        XCTAssertEqual(ScreenRecordingAudioLevelMeter.normalizeRMS(0), 0)
        XCTAssertGreaterThan(ScreenRecordingAudioLevelMeter.normalizeRMS(0.1), 0.5)
        XCTAssertEqual(ScreenRecordingAudioLevelMeter.normalizeRMS(1.0), 1.0)

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        XCTAssertEqual(
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            ),
            noErr
        )
        let format = try XCTUnwrap(formatDesc)

        func makeBuffer(amplitude: Float) throws -> CMSampleBuffer {
            let frames = 256
            var samples = [Float](repeating: amplitude, count: frames)
            var block: CMBlockBuffer?
            let byteCount = frames * MemoryLayout<Float>.size
            XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block), noErr)
            let owned = try XCTUnwrap(block)
            XCTAssertEqual(samples.withUnsafeMutableBytes { ptr in
                CMBlockBufferReplaceDataBytes(with: ptr.baseAddress!, blockBuffer: owned, offsetIntoDestination: 0, dataLength: byteCount)
            }, noErr)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sampleSize = 4
            var sampleBuffer: CMSampleBuffer?
            XCTAssertEqual(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: owned, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: format, sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuffer), noErr)
            return try XCTUnwrap(sampleBuffer)
        }

        let silent = try makeBuffer(amplitude: 0)
        let loud = try makeBuffer(amplitude: 0.25)
        XCTAssertEqual(ScreenRecordingAudioLevelMeter.normalizedLevel(from: silent), 0)
        XCTAssertGreaterThan(ScreenRecordingAudioLevelMeter.normalizedLevel(from: loud), 0.7)
    }

    @MainActor
    func testEscIsIgnoredDuringActiveRecording() async throws {
        final class IdleRecordingEngine: ScreenRecordingEngineProtocol {
            var onUnexpectedFailure: ((Error) -> Void)?
            var onLowDiskSpace: (() -> Void)?
            var onAudioLevels: ((ScreenRecordingAudioLevels) -> Void)?
            var overlayCompositor: ScreenRecordingOverlayCompositor?
            func start(configuration: ScreenRecordingConfiguration) async throws {}
            func pause() {}
            func resume() {}
            func stop() async throws -> ScreenRecordingClip { throw ScreenRecordingError.emptyRecording }
            func cancel() async {}
        }

        final class CapturingEvents: ScreenshotScrollEventMonitoring {
            var localKeyHandler: ((NSEvent) -> NSEvent?)?
            func addGlobal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? { nil }
            func addLocal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
                if mask.contains(.keyDown) { localKeyHandler = handler }
                return UUID()
            }
            func remove(_ monitor: Any) {}
        }

        let suite = "SevenTests.ScreenRecording.EscIgnored.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ScreenRecordingPreferences(defaults: defaults)
        prefs.countdownDuration = .off

        let events = CapturingEvents()
        var cancelled = false
        var alertCount = 0

        let controller = ScreenRecordingWindowController(
            rect: CGRect(x: 100, y: 100, width: 320, height: 200),
            preferences: prefs,
            events: events,
            makeEngine: { IdleRecordingEngine() },
            presentAlert: { _ in
                alertCount += 1
                return .alertFirstButtonReturn
            },
            onFinished: { _ in true },
            onCancel: { cancelled = true }
        )
        defer { controller.cancelAndClose() }

        controller.showWindow(nil)
        controller.handleGlobalShortcut()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(controller.phase.isRecordingActive)

        let escEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ))
        // Esc during active non-annotating recording must pass through without cancelling or prompting.
        let returned = events.localKeyHandler?(escEvent)
        XCTAssertNotNil(returned)
        XCTAssertTrue(controller.phase.isRecordingActive)
        XCTAssertFalse(cancelled)
        XCTAssertEqual(alertCount, 0)
    }

    func testAudioBufferCopyCreatesOwnedSampleBufferWithAdjustedPTS() throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        XCTAssertEqual(
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            ),
            noErr
        )
        let desc = try XCTUnwrap(formatDesc)

        let numSamples = 960
        let byteCount = numSamples * 8
        var block: CMBlockBuffer?
        XCTAssertEqual(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: nil,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block
            ),
            noErr
        )
        let srcBlock = try XCTUnwrap(block)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTime(seconds: 10.0, preferredTimescale: 48_000),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault,
                dataBuffer: srcBlock,
                dataReady: true,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: desc,
                sampleCount: numSamples,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sample
            ),
            noErr
        )
        let original = try XCTUnwrap(sample)

        let shiftedPTS = CMTime(seconds: 7.5, preferredTimescale: 48_000)
        let copied = try XCTUnwrap(
            ScreenRecordingAudioBufferCopy.makeCleanCopy(from: original, presentationTimeStamp: shiftedPTS)
        )
        XCTAssertEqual(CMSampleBufferGetNumSamples(copied), numSamples)
        XCTAssertEqual(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(copied)), 7.5, accuracy: 0.0001)
        XCTAssertEqual(CMTimeGetSeconds(CMSampleBufferGetDuration(copied)), Double(numSamples) / 48_000.0, accuracy: 0.0001)
        XCTAssertFalse(CMSampleBufferGetDataBuffer(copied) === srcBlock)
    }

    @MainActor
    private func makePreviewController(
        export: @escaping ScreenRecordingPreviewWindowController.Export = { try await ScreenRecordingExporter.export(clip: $0, request: $1) },
        frames: ScreenRecordingPreviewFrames = ScreenRecordingPreviewFrames()
    ) async throws -> ScreenRecordingPreviewWindowController {
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }

        let rawURL = workspace.appending(path: "preview.mp4")
        try await Self.writeSyntheticMP4(to: rawURL, width: 640, height: 360, frameCount: 15, fps: 30)
        let clip = ScreenRecordingClip(
            fileURL: rawURL,
            workspaceDirectory: workspace,
            pixelSize: CGSize(width: 640, height: 360),
            seconds: 0.5,
            hasAudio: false,
            targetFormat: .mp4,
            captureRect: CGRect(x: 100, y: 100, width: 640, height: 360),
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )

        return ScreenRecordingPreviewWindowController(clip: clip, export: export, frames: frames)
    }

    @MainActor
    func testProcessingDelaysFeedbackAndDisablesOnlyDeliveryUntilReady() async throws {
        // Keep export pending until the delayed feedback has actually been observed.
        let exportGate = ReproGate()
        let controller = try await makePreviewController { clip, request in
            await exportGate.pause()
            return try await ScreenRecordingExporter.export(clip: clip, request: request)
        }
        defer {
            controller.close()
            exportGate.release()
        }
        let started = ContinuousClock.now
        XCTAssertFalse(controller.canDeliver)
        XCTAssertFalse(controller.showsProcessing)
        controller.setPlaybackSpeed(2)
        controller.togglePlayPause()
        XCTAssertEqual(controller.playbackRate, 2)
        controller.togglePlayPause()
        let deadline = started.advanced(by: .seconds(3))
        while !controller.showsProcessing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.showsProcessing)
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(400))
        XCTAssertFalse(controller.canDeliver)
        exportGate.release()
        for _ in 0..<100 where !controller.canDeliver { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(controller.canDeliver)
        XCTAssertFalse(controller.showsProcessing)
    }

    @MainActor
    func testProcessingFailureAndCloseClearWaitingState() async throws {
        let controller = try await makePreviewController { _, _ in
            try await Task.sleep(for: .milliseconds(620))
            throw ScreenRecordingError.exportFailed
        }
        defer { controller.close() }
        for _ in 0..<100 where !controller.canDeliver { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(controller.canDeliver)
        XCTAssertFalse(controller.showsProcessing)
        let pending = try await makePreviewController { _, _ in
            try await Task.sleep(for: .seconds(5))
            throw ScreenRecordingError.exportFailed
        }
        pending.close()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(pending.canDeliver)
        XCTAssertFalse(pending.showsProcessing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.clip.workspaceDirectory.fileSystemPath))
    }

    @MainActor
    func testExportRetryIsExclusiveAndCloseCancelsThePendingAction() async throws {
        actor Attempts {
            var count = 0
            func run() async throws -> ScreenRecordingExportArtifact {
                count += 1
                if count > 1 { try await Task.sleep(for: .seconds(10)) }
                throw ScreenRecordingError.exportFailed
            }
        }
        let attempts = Attempts()
        let controller = try await makePreviewController { _, _ in try await attempts.run() }
        for _ in 0..<100 where !controller.canDeliver { try await Task.sleep(for: .milliseconds(20)) }
        controller.copyClicked()
        controller.copyClicked()
        XCTAssertFalse(controller.canDeliver)
        try await Task.sleep(for: .milliseconds(550))
        let count = await attempts.count
        XCTAssertEqual(count, 2)
        XCTAssertTrue(controller.showsProcessing)
        controller.close()
        XCTAssertFalse(controller.showsProcessing)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: controller.clip.workspaceDirectory.fileSystemPath) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: controller.clip.workspaceDirectory.fileSystemPath))
    }

    private nonisolated static func solidFrame() -> CGImage? {
        CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    @MainActor
    func testPreviewOpensWithItsFirstFrameInTheVideoAndTheWholeFilmstrip() async throws {
        let firstGate = ReproGate(), timelineGate = ReproGate(), deadlineGate = ReproGate()
        let first = try XCTUnwrap(Self.solidFrame()), later = try XCTUnwrap(Self.solidFrame())
        let controller = try await makePreviewController(frames: ScreenRecordingPreviewFrames(
            first: { _ in await firstGate.pause(); return first },
            timeline: { _, _, count in await timelineGate.pause(); return Array(repeating: later, count: count) },
            deadline: { await deadlineGate.pause() }
        ))
        defer {
            controller.close()
            for gate in [firstGate, timelineGate, deadlineGate] { gate.release() }
        }
        // The still stays in place until the window is shown, so what it opens with can be read here.
        firstGate.release()
        await controller.waitForFirstFrame()
        let opening = controller.layoutSnapshotForTesting()
        XCTAssertTrue(opening.coverImage === first)
        XCTAssertGreaterThanOrEqual(opening.filmstrip.count, 10)
        XCTAssertTrue(opening.filmstrip.allSatisfy { $0 === first })
        await AppDelegate().presentScreenRecordingPreview(controller)
        XCTAssertEqual(controller.window?.isVisible, true)

        timelineGate.release()
        try await waitUntil { controller.layoutSnapshotForTesting().filmstrip.first === later }
        XCTAssertEqual(controller.layoutSnapshotForTesting().filmstrip.count, opening.filmstrip.count)
        try await waitUntil { controller.layoutSnapshotForTesting().coverImage == nil }
    }

    @MainActor
    func testPreviewOpensWithoutAFirstFrameWhenItIsLateOrUnreadable() async throws {
        let firstGate = ReproGate()
        let late = try await makePreviewController(frames: ScreenRecordingPreviewFrames(
            first: { _ in await firstGate.pause(); return nil }, timeline: { _, _, _ in [] }, deadline: {}
        ))
        defer { late.close(); firstGate.release() }
        await AppDelegate().presentScreenRecordingPreview(late)
        XCTAssertEqual(late.window?.isVisible, true)

        let deadlineGate = ReproGate()
        let unreadable = try await makePreviewController(frames: ScreenRecordingPreviewFrames(
            first: { _ in nil }, timeline: { _, _, _ in [] }, deadline: { await deadlineGate.pause() }
        ))
        defer { unreadable.close(); deadlineGate.release() }
        await AppDelegate().presentScreenRecordingPreview(unreadable)
        XCTAssertEqual(unreadable.window?.isVisible, true)
    }

    @MainActor
    func testPreviewClosedWhileWaitingForItsFirstFrameNeverOpens() async throws {
        let firstGate = ReproGate(), deadlineGate = ReproGate()
        let controller = try await makePreviewController(frames: ScreenRecordingPreviewFrames(
            first: { _ in await firstGate.pause(); return Self.solidFrame() },
            timeline: { _, _, _ in [] }, deadline: { await deadlineGate.pause() }
        ))
        let app = AppDelegate()
        let presenting = Task { await app.presentScreenRecordingPreview(controller) }
        try await waitUntil { firstGate.entered && deadlineGate.entered }
        XCTAssertEqual(controller.window?.isVisible, false)
        XCTAssertTrue(app.screenRecordingPreview === controller)
        app.cancelRecordingForTermination()
        let opened = await presenting.value
        XCTAssertFalse(opened)
        firstGate.release()
        deadlineGate.release()
        let directory = controller.clip.workspaceDirectory.fileSystemPath
        try await waitUntil { !FileManager.default.fileExists(atPath: directory) }
        XCTAssertEqual(controller.window?.isVisible, false)
        XCTAssertNil(app.screenRecordingPreview)
    }

    @MainActor
    func testPreviewPlayButtonSupportsAccessibilityPress() async throws {
        let controller = try await makePreviewController()
        defer { controller.close() }
        let root = try XCTUnwrap(controller.window?.contentView)
        func playButton(in view: NSView) -> NSControl? {
            if let control = view as? NSControl, control.toolTip == L10n.text("screenRecording.play") { return control }
            for child in view.subviews {
                if let button = playButton(in: child) { return button }
            }
            return nil
        }
        let button = try XCTUnwrap(playButton(in: root))
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(controller.playbackRate, 1)
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(controller.playbackRate, 0)
    }

    @MainActor
    func testPreviewWindowMountsVideoLayerWithoutCollapsing() async throws {
        let controller = try await makePreviewController()
        defer { controller.close() }

        let snapshot = controller.layoutSnapshotForTesting()
        XCTAssertTrue(snapshot.hasPlayerLayer)
        XCTAssertTrue(CGRect(origin: .zero, size: snapshot.windowSize).contains(snapshot.videoFrame))
        XCTAssertEqual(snapshot.videoFrame.width / snapshot.videoFrame.height, 640.0 / 360, accuracy: 0.01)
        XCTAssertGreaterThan(snapshot.videoFrame.height, 0)
        XCTAssertEqual(snapshot.playerLayerFrame.size, snapshot.videoFrame.size)
        XCTAssertGreaterThan(snapshot.consoleFrame.height, 80)
        XCTAssertGreaterThan(snapshot.actionBarFrame.height, 26)
        XCTAssertGreaterThanOrEqual(snapshot.copyButtonFrame.width, Design.ScreenshotEditor.toolbarButtonSize)
        // AppKit coordinates grow upward: the preview sits above the bottom console.
        XCTAssertGreaterThanOrEqual(snapshot.videoFrame.minY, snapshot.consoleFrame.maxY)
    }

    func testPreviewDurationRoundsAtSecondAndMinuteBoundaries() {
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 0.25), L10n.text("screenRecording.underOneSecond"))
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 0.99), L10n.text("screenRecording.underOneSecond"))
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 1), "00:01")
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 2.8), "00:03")
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 15.3), "00:15")
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 59.5), "01:00")
        XCTAssertEqual(ScreenRecordingFormatting.previewDurationText(seconds: 3599.9), "1:00:00")
    }

    @MainActor
    func testPreviewTracksSelectedDurationWhileTrimmingAndScrubbing() async throws {
        let controller = try await makePreviewController()
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let initial = controller.layoutSnapshotForTesting()
        let subsecond = L10n.text("screenRecording.underOneSecond")
        XCTAssertEqual(initial.trimInfo, subsecond)

        let bar = initial.trimFrameInWindow
        let handle = Design.ScreenRecording.trimHandleWidth
        let track = bar.insetBy(dx: handle, dy: 0)
        func drag(from start: CGFloat, to end: CGFloat, expected: Double) throws {
            func event(_ type: NSEvent.EventType, at x: CGFloat) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: bar.midY), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            let down = try event(.leftMouseDown, at: start)
            let target = try XCTUnwrap(window.contentView?.hitTest(down.locationInWindow))
            target.mouseDown(with: down)
            target.mouseDragged(with: try event(.leftMouseDragged, at: end))
            XCTAssertEqual(controller.layoutSnapshotForTesting().trimInfo, subsecond)
            XCTAssertEqual(controller.currentRequest.trim.length, expected, accuracy: 0.001)
            target.mouseUp(with: try event(.leftMouseUp, at: end))
            XCTAssertEqual(controller.layoutSnapshotForTesting().trimInfo, subsecond)
            XCTAssertEqual(controller.currentRequest.trim.length, expected, accuracy: 0.001)
        }

        try drag(from: bar.minX + handle / 2, to: track.minX + track.width * 0.2, expected: 0.4)
        try drag(from: bar.maxX - handle / 2, to: track.minX + track.width * 0.8, expected: 0.3)
        try drag(from: track.midX, to: track.midX + 5, expected: 0.3)
    }

    @MainActor
    func testChangingPreviewSpeedKeepsPausedStateAndExportRequest() async throws {
        let controller = try await makePreviewController()
        defer { controller.close() }
        let request = controller.currentRequest
        controller.setPlaybackSpeed(2)
        XCTAssertEqual(controller.playbackRate, 0)
        controller.togglePlayPause()
        XCTAssertEqual(controller.playbackRate, 2)
        controller.setPlaybackSpeed(0.75)
        XCTAssertEqual(controller.playbackRate, 0.75)
        controller.togglePlayPause()
        XCTAssertEqual(controller.playbackRate, 0)
        controller.togglePlayPause()
        XCTAssertEqual(controller.playbackRate, 0.75)
        XCTAssertEqual(controller.currentRequest, request)
    }

    private static func makeRasterFrame(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        patchRect: CGRect? = nil,
        patchColor: (UInt8, UInt8, UInt8)? = nil
    ) throws -> (image: CGImage, rgba: Data) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let rowBytes = width * 4
        var storage = Data(count: rowBytes * height)
        let image: CGImage = try storage.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw ScreenRecordingError.exportFailed
            }
            ctx.setFillColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if let patchRect, let patchColor {
                ctx.setFillColor(
                    red: CGFloat(patchColor.0) / 255,
                    green: CGFloat(patchColor.1) / 255,
                    blue: CGFloat(patchColor.2) / 255,
                    alpha: 1
                )
                ctx.fill(patchRect)
            }
            return try XCTUnwrap(ctx.makeImage())
        }
        return (image, storage)
    }

    private static func writeSyntheticMP4(to url: URL, width: Int, height: Int, frameCount: Int, fps: Int32, frameStep: Int = 1, colorBands: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        for index in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let pixelBuffer = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                if colorBands {
                    for y in 0..<height {
                        let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt32.self)
                        // Opaque red above green, in native little-endian BGRA.
                        for x in 0..<width { row[x] = y < height / 2 ? 0xffff0000 : 0xff00ff00 }
                    }
                } else {
                    let shade = UInt8((index * 8) % 255)
                    memset(base, Int32(shade), bytesPerRow * height)
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            let pts = CMTime(value: CMTimeValue(index * frameStep), timescale: fps)
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: pts))
        }

        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }
        XCTAssertEqual(writer.status, .completed)
    }
}
