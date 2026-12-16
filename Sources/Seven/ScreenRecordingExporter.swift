import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ScreenRecordingExportRequest: Hashable, Sendable {
    let format: ScreenRecordingExportFormat
    let trim: ScreenRecordingTrimRange
    let gifQuality: ScreenRecordingGIFQuality

    func hash(into hasher: inout Hasher) {
        hasher.combine(format)
        hasher.combine(Int((trim.start * 1000).rounded()))
        hasher.combine(Int((trim.end * 1000).rounded()))
        hasher.combine(Int((trim.totalSeconds * 1000).rounded()))
        if format == .gif {
            hasher.combine(gifQuality)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.format == rhs.format
            && abs(lhs.trim.start - rhs.trim.start) < 0.005
            && abs(lhs.trim.end - rhs.trim.end) < 0.005
            && abs(lhs.trim.totalSeconds - rhs.trim.totalSeconds) < 0.005
            && (lhs.format != .gif || lhs.gifQuality == rhs.gifQuality)
    }
}

struct ScreenRecordingExportArtifact: Equatable, Sendable {
    let url: URL
    let byteSize: Int64
    let format: ScreenRecordingExportFormat
    let request: ScreenRecordingExportRequest
}

/// Handles non-destructive MP4 trimming, native ImageIO GIF transcoding, and trim-bar filmstrip thumbnails.
enum ScreenRecordingExporter {
    static func export(clip: ScreenRecordingClip, request: ScreenRecordingExportRequest) async throws -> ScreenRecordingExportArtifact {
        try Task.checkCancellation()
        switch request.format {
        case .mp4:
            return try await exportMP4(clip: clip, request: request)
        case .gif:
            return try await exportGIF(clip: clip, request: request)
        }
    }

    private static func exportMP4(clip: ScreenRecordingClip, request: ScreenRecordingExportRequest) async throws -> ScreenRecordingExportArtifact {
        if !request.trim.isTrimmed {
            let size = fileSize(at: clip.fileURL)
            guard size > 0 else { throw ScreenRecordingError.exportFailed }
            return ScreenRecordingExportArtifact(url: clip.fileURL, byteSize: size, format: .mp4, request: request)
        }

        let outputURL = clip.workspaceDirectory.appending(path: "trim-\(UUID().uuidString).mp4")
        let asset = AVURLAsset(url: clip.fileURL)
        let timeRange = makeTimeRange(for: request.trim)

        // Try passthrough first for near-instant lossless trimming; fall back to re-encoding if keyframe boundaries fail.
        if await runExportSession(asset: asset, preset: AVAssetExportPresetPassthrough, timeRange: timeRange, to: outputURL) {
            let size = fileSize(at: outputURL)
            if size > 0 {
                return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, format: .mp4, request: request)
            }
        }
        try? FileManager.default.removeItem(at: outputURL)

        guard await runExportSession(asset: asset, preset: AVAssetExportPresetHighestQuality, timeRange: timeRange, to: outputURL) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.exportFailed
        }
        try Task.checkCancellation()
        let size = fileSize(at: outputURL)
        guard size > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.exportFailed
        }
        return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, format: .mp4, request: request)
    }

    private struct SendableSessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
    }

    private static func runExportSession(
        asset: AVAsset,
        preset: String,
        timeRange: CMTimeRange,
        to outputURL: URL
    ) async -> Bool {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { return false }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.timeRange = timeRange
        session.shouldOptimizeForNetworkUse = true
        let box = SendableSessionBox(session: session)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.session.exportAsynchronously {
                    continuation.resume(returning: box.session.status == .completed)
                }
            }
        } onCancel: {
            box.session.cancelExport()
        }
    }

    private static func exportGIF(clip: ScreenRecordingClip, request: ScreenRecordingExportRequest) async throws -> ScreenRecordingExportArtifact {
        let outputURL = clip.workspaceDirectory.appending(path: "export-\(UUID().uuidString).gif")
        let asset = AVURLAsset(url: clip.fileURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = tracks.first else { throw ScreenRecordingError.exportFailed }
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let oriented = naturalSize.applying(preferredTransform)
        let sourceSize = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        let targetSize = request.gifQuality.outputPixelSize(for: sourceSize)
        let targetFPS = request.gifQuality.framesPerSecond
        let timeRange = makeTimeRange(for: request.trim)

        let outcome: URL = try await Task.detached(priority: .userInitiated) {
            try encodeGIF(
                asset: asset,
                videoTrack: videoTrack,
                timeRange: timeRange,
                targetSize: targetSize,
                fps: targetFPS,
                outputURL: outputURL
            )
            return outputURL
        }.value

        try Task.checkCancellation()
        let size = fileSize(at: outcome)
        guard size > 0 else {
            try? FileManager.default.removeItem(at: outcome)
            throw ScreenRecordingError.exportFailed
        }
        return ScreenRecordingExportArtifact(url: outcome, byteSize: size, format: .gif, request: request)
    }

    private static func encodeGIF(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        timeRange: CMTimeRange,
        targetSize: CGSize,
        fps: Double,
        outputURL: URL
    ) throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { throw ScreenRecordingError.exportFailed }
        reader.add(trackOutput)
        guard reader.startReading() else { throw ScreenRecordingError.exportFailed }

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            0,
            nil
        ) else {
            reader.cancelReading()
            throw ScreenRecordingError.exportFailed
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let targetWidth = max(2, Int(targetSize.width.rounded()))
        let targetHeight = max(2, Int(targetSize.height.rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ciContext = CIContext(options: [.workingColorSpace: colorSpace, .useSoftwareRenderer: false])
        let minStep = 1.0 / max(1, fps)

        var pendingFrame: (image: CGImage, time: Double)?
        var writtenFrames = 0

        func flush(_ frame: CGImage, delay: Double) {
            let clampedDelay = max(0.02, min(2.0, delay))
            let properties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: clampedDelay,
                    kCGImagePropertyGIFUnclampedDelayTime: clampedDelay
                ]
            ]
            CGImageDestinationAddImage(destination, frame, properties as CFDictionary)
            writtenFrames += 1
        }

        while reader.status == .reading {
            if Task.isCancelled {
                reader.cancelReading()
                try? FileManager.default.removeItem(at: outputURL)
                throw CancellationError()
            }
            guard let sample = trackOutput.copyNextSampleBuffer() else { break }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard pts.isFinite else { continue }
            if let last = pendingFrame, (pts - last.time) < (minStep * 0.85) {
                continue
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            guard let sourceImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { continue }
            guard let scaled = scaleImage(sourceImage, width: targetWidth, height: targetHeight, colorSpace: colorSpace) else { continue }

            if let previous = pendingFrame {
                flush(previous.image, delay: max(minStep, pts - previous.time))
            }
            pendingFrame = (scaled, pts)
        }

        if Task.isCancelled {
            reader.cancelReading()
            try? FileManager.default.removeItem(at: outputURL)
            throw CancellationError()
        }

        if let tail = pendingFrame {
            let clipEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(timeRange))
            let tailDelay = clipEnd.isFinite ? max(minStep, clipEnd - tail.time) : minStep
            flush(tail.image, delay: tailDelay)
        }

        guard writtenFrames > 0, CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.exportFailed
        }
    }

    private static func scaleImage(_ image: CGImage, width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        if image.width == width && image.height == height {
            return image
        }
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func generateTimelineThumbnails(
        from fileURL: URL,
        totalSeconds: Double,
        count: Int = 10,
        maxHeight: CGFloat = 64
    ) async -> [CGImage] {
        guard totalSeconds > 0, count > 0 else { return [] }
        return await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: fileURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxHeight * 3, height: maxHeight)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)

            var images: [CGImage] = []
            images.reserveCapacity(count)
            for index in 0..<count {
                if Task.isCancelled { break }
                let progress = count == 1 ? 0.0 : Double(index) / Double(count)
                let seconds = min(max(0, totalSeconds * progress), max(0, totalSeconds - 0.02))
                let time = CMTime(seconds: seconds, preferredTimescale: 600)
                if let frame = try? generator.copyCGImage(at: time, actualTime: nil) {
                    images.append(frame)
                }
            }
            return images
        }.value
    }

    static func makeTimeRange(for trim: ScreenRecordingTrimRange) -> CMTimeRange {
        let start = CMTime(seconds: trim.start, preferredTimescale: 600)
        let length = CMTime(seconds: max(0.05, trim.length), preferredTimescale: 600)
        return CMTimeRange(start: start, duration: length)
    }

    static func fileSize(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}
