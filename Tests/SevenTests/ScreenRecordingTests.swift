import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import XCTest
@testable import Seven

final class ScreenRecordingTests: XCTestCase {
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

    func testPreferencesDefaultFormatAndSilentMemory() throws {
        let suite = "SevenTests.ScreenRecording.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = ScreenRecordingPreferences(defaults: defaults)
        XCTAssertFalse(prefs.countdownEnabled)
        XCTAssertEqual(prefs.defaultExportFormat(hasAudio: false), .mp4)
        XCTAssertEqual(prefs.defaultExportFormat(hasAudio: true), .mp4)

        // Switching to GIF on an audio clip must not overwrite the silent clip preference.
        prefs.rememberFormatIfSilent(.gif, hasAudio: true)
        XCTAssertEqual(prefs.defaultExportFormat(hasAudio: false), .mp4)

        // Switching to GIF on a silent clip remembers GIF for future silent clips only.
        prefs.rememberFormatIfSilent(.gif, hasAudio: false)
        XCTAssertEqual(prefs.defaultExportFormat(hasAudio: false), .gif)
        XCTAssertEqual(prefs.defaultExportFormat(hasAudio: true), .mp4)

        prefs.countdownEnabled = true
        XCTAssertTrue(prefs.countdownEnabled)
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
        let abandoned = try ScreenRecordingTemporaryStore.makeSessionDirectory(in: root)
        let expiredDir = root.appending(path: ScreenRecordingTemporaryStore.deliveryPrefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: expiredDir, withIntermediateDirectories: true)
        let oldDate = Date().addingTimeInterval(-(ScreenRecordingTemporaryStore.deliveryRetentionSeconds + 60))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: expiredDir.fileSystemPath)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-10)], ofItemAtPath: abandoned.fileSystemPath)

        ScreenRecordingTemporaryStore.removeStaleFiles(from: root, now: Date())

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
        XCTAssertLessThanOrEqual(max(firstFrame.width, firstFrame.height), ScreenRecordingGIFQuality.light.maxLongSidePixels)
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

    @MainActor
    func testAsyncSaveToFixedDirectoryWritesArtifactOffMainActor() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SevenTests-AsyncSave-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destinationDir = root.appending(path: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appending(path: "clip.mp4")
        try Data("sample-mp4".utf8).write(to: source)
        let request = ScreenRecordingExportRequest(format: .mp4, trim: .full(seconds: 1), gifQuality: .standard)
        let artifact = ScreenRecordingExportArtifact(url: source, byteSize: 10, format: .mp4, request: request)

        let suite = "SevenTests.SavePrefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ScreenshotSaveLocation.folder.rawValue, forKey: ScreenshotSavePreferences.locationKey)
        defaults.set(destinationDir.fileSystemPath, forKey: ScreenshotSavePreferences.folderKey)
        let prefs = ScreenshotSavePreferences(defaults: defaults)

        let saved: URL? = try await withCheckedThrowingContinuation { continuation in
            ScreenRecordingDelivery.save(artifact: artifact, preferences: prefs) { result in
                continuation.resume(with: result)
            }
        }
        let savedURL = try XCTUnwrap(saved)
        XCTAssertEqual(savedURL.deletingLastPathComponent().standardizedFileURL, destinationDir.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: savedURL), Data("sample-mp4".utf8))
    }

    private static func writeSyntheticMP4(to url: URL, width: Int, height: Int, frameCount: Int, fps: Int32) async throws {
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
                let shade = UInt8((index * 8) % 255)
                memset(base, Int32(shade), bytesPerRow * height)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            let pts = CMTime(value: CMTimeValue(index), timescale: fps)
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
