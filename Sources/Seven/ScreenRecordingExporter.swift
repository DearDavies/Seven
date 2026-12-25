import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ScreenRecordingExportRequest: Equatable, Sendable {
    let format: ScreenRecordingExportFormat
    let trim: ScreenRecordingTrimRange
    let gifQuality: ScreenRecordingGIFQuality
}

struct ScreenRecordingExportArtifact: Equatable, Sendable {
    let url: URL
    let byteSize: Int64
    let pixelSize: CGSize
    let format: ScreenRecordingExportFormat
    let request: ScreenRecordingExportRequest
}

/// Exports an already sized recording, applying only the requested time range and container.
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
            return ScreenRecordingExportArtifact(url: clip.fileURL, byteSize: size, pixelSize: clip.pixelSize,
                                                 format: .mp4, request: request)
        }
        let outputURL = clip.workspaceDirectory.appending(path: "export-\(UUID().uuidString).mp4")
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: outputURL) } }
        let asset = AVURLAsset(url: clip.fileURL)
        let timeRange = makeTimeRange(for: request.trim)
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            try Task.checkCancellation()
            if await runExportSession(asset: asset, preset: preset, timeRange: timeRange, to: outputURL) {
                let size = fileSize(at: outputURL)
                if size > 0 {
                    let pixels = await encodedSize(at: outputURL) ?? clip.pixelSize
                    try Task.checkCancellation()
                    keep = true
                    return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, pixelSize: pixels,
                                                         format: .mp4, request: request)
                }
            }
            try? FileManager.default.removeItem(at: outputURL)
        }
        try Task.checkCancellation()
        throw ScreenRecordingError.exportFailed
    }

    /// Read back dimensions after the system export session completes.
    private static func encodedSize(at url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return nil }
        return try? await track.load(.naturalSize)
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
        let targetFPS = ScreenRecordingSparseGIF.effectiveFramesPerSecond(
            requestedFPS: request.gifQuality.framesPerSecond,
            clipSeconds: request.trim.length
        )
        let timeRange = makeTimeRange(for: request.trim)

        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: outputURL) } }
        try Task.checkCancellation()
        try encodeGIF(asset: asset, videoTrack: videoTrack, timeRange: timeRange,
                      targetSize: targetSize, fps: targetFPS, outputURL: outputURL)
        try Task.checkCancellation()
        let size = fileSize(at: outputURL)
        guard size > 0 else { throw ScreenRecordingError.exportFailed }
        keep = true
        return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, pixelSize: targetSize, format: .gif, request: request)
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

        let targetWidth = max(2, Int(targetSize.width.rounded()))
        let targetHeight = max(2, Int(targetSize.height.rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ciContext = CIContext(options: [.workingColorSpace: colorSpace, .useSoftwareRenderer: false])
        let start = CMTimeGetSeconds(timeRange.start)
        // Round absolute boundaries to GIF centiseconds so fractional frame delays cannot accumulate drift.
        let totalTicks = Int((CMTimeGetSeconds(timeRange.duration) * 100).rounded())
        let stream = try ScreenRecordingSparseGIF.Stream(url: outputURL, width: targetWidth, height: targetHeight)
        defer { if reader.status == .reading { reader.cancelReading() } }
        var lastSlot = -1
        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sample = trackOutput.copyNextSampleBuffer() else { break }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard pts.isFinite else { throw ScreenRecordingError.exportFailed }
            let offset = max(0, pts - start)
            let slot = Int((offset * fps + 0.000001).rounded(.down))
            let tick = Int((offset * 100).rounded())
            guard slot > lastSlot, lastSlot < 0 || tick <= totalTicks - 2 else { continue }
            try autoreleasepool {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw ScreenRecordingError.exportFailed }
                let ciImage = CIImage(cvPixelBuffer: buffer)
                if ciImage.extent == CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight) {
                    let source = try renderFrame(ciImage, using: ciContext, colorSpace: colorSpace)
                    try stream.append(image: source.image, rgba: source.rgba, tick: tick)
                } else {
                    guard let image = ciContext.createCGImage(ciImage, from: ciImage.extent),
                          let (scaled, rgba) = scaleImageAndExtractRGBA(image, width: targetWidth, height: targetHeight, colorSpace: colorSpace)
                    else { throw ScreenRecordingError.exportFailed }
                    try stream.append(image: scaled, rgba: rgba, tick: tick)
                }
            }
            lastSlot = slot
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw ScreenRecordingError.exportFailed }
        try stream.finish(at: totalTicks)
    }

    /// Most recordings already match the GIF dimensions. Render directly into
    /// the comparison raster, keeping row zero at the top for ImageIO patches.
    private static func renderFrame(
        _ frame: CIImage, using context: CIContext, colorSpace: CGColorSpace
    ) throws -> (image: CGImage, rgba: Data) {
        let width = Int(frame.extent.width)
        let height = Int(frame.extent.height)
        let stride = width * 4
        var rgba = Data(count: height * stride)
        try rgba.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { throw ScreenRecordingError.exportFailed }
            let destination = CIRenderDestination(bitmapData: base, width: width, height: height, bytesPerRow: stride, format: .RGBA8)
            destination.isFlipped = true
            destination.colorSpace = colorSpace
            destination.alphaMode = .premultiplied
            do {
                let task = try context.startTask(toRender: frame, to: destination)
                _ = try task.waitUntilCompleted()
            } catch {
                throw ScreenRecordingError.exportFailed
            }
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let provider = CGDataProvider(data: rgba as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: stride, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ScreenRecordingError.exportFailed }
        return (image, rgba)
    }

    private static func scaleImageAndExtractRGBA(
        _ image: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> (CGImage, Data)? {
        let bytesPerRow = width * 4
        var data = Data(count: bytesPerRow * height)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew: Bool = data.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew,
              let provider = CGDataProvider(data: data as CFData),
              let created = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow, space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider,
                  decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return (created, data)
    }

    static func firstFrame(of fileURL: URL, maxSize: CGSize) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: fileURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
        return try? await generator.image(at: .zero).image
    }

    static func generateTimelineThumbnails(
        from fileURL: URL,
        totalSeconds: Double,
        count: Int = 10,
        maxHeight: CGFloat = 64
    ) async -> [CGImage] {
        guard totalSeconds > 0, count > 0 else { return [] }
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
            autoreleasepool {
                let progress = count == 1 ? 0.0 : Double(index) / Double(count)
                let seconds = min(max(0, totalSeconds * progress), max(0, totalSeconds - 0.02))
                let time = CMTime(seconds: seconds, preferredTimescale: 600)
                if let frame = try? generator.copyCGImage(at: time, actualTime: nil) {
                    images.append(frame)
                }
            }
        }
        return images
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
