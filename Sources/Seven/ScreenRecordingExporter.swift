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
    let mp4Quality: ScreenRecordingMP4Quality

    init(
        format: ScreenRecordingExportFormat,
        trim: ScreenRecordingTrimRange,
        gifQuality: ScreenRecordingGIFQuality,
        mp4Quality: ScreenRecordingMP4Quality = .high
    ) {
        self.format = format
        self.trim = trim
        self.gifQuality = gifQuality
        self.mp4Quality = mp4Quality
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(format)
        hasher.combine(Int((trim.start * 1000).rounded()))
        hasher.combine(Int((trim.end * 1000).rounded()))
        hasher.combine(Int((trim.totalSeconds * 1000).rounded()))
        if format == .gif {
            hasher.combine(gifQuality)
        } else {
            hasher.combine(mp4Quality)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.format == rhs.format
            && abs(lhs.trim.start - rhs.trim.start) < 0.005
            && abs(lhs.trim.end - rhs.trim.end) < 0.005
            && abs(lhs.trim.totalSeconds - rhs.trim.totalSeconds) < 0.005
            && (lhs.format != .gif || lhs.gifQuality == rhs.gifQuality)
            && (lhs.format != .mp4 || lhs.mp4Quality == rhs.mp4Quality)
    }
}

struct ScreenRecordingExportArtifact: Equatable, Sendable {
    let url: URL
    let byteSize: Int64
    let pixelSize: CGSize
    let format: ScreenRecordingExportFormat
    let request: ScreenRecordingExportRequest
}

/// Handles non-destructive MP4 trimming & quality re-encoding, differential GIF transcoding with a 600-frame safety cap,
/// and trim-bar filmstrip thumbnails.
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
        // High quality without trimming returns the captured file directly at zero cost.
        if request.mp4Quality == .high && !request.trim.isTrimmed {
            let size = fileSize(at: clip.fileURL)
            guard size > 0 else { throw ScreenRecordingError.exportFailed }
            return ScreenRecordingExportArtifact(url: clip.fileURL, byteSize: size, pixelSize: clip.pixelSize, format: .mp4, request: request)
        }

        let outputURL = clip.workspaceDirectory.appending(path: "export-\(UUID().uuidString).mp4")
        let asset = AVURLAsset(url: clip.fileURL)
        let timeRange = makeTimeRange(for: request.trim)

        if request.mp4Quality == .high {
            // Fast lossless trim first; fall back to quality re-encode if keyframe boundaries fail.
            if await runExportSession(asset: asset, preset: AVAssetExportPresetPassthrough, timeRange: timeRange, to: outputURL) {
                let size = fileSize(at: outputURL)
                if size > 0 {
                    return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, pixelSize: clip.pixelSize, format: .mp4, request: request)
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
            let pixels = await encodedSize(at: outputURL) ?? clip.pixelSize
            return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, pixelSize: pixels, format: .mp4, request: request)
        }

        // Standard / Light tiers re-encode video with bounded dimensions and bitrate while passing audio through.
        let targetSize = try await transcodeMP4(
            asset: asset,
            timeRange: timeRange,
            quality: request.mp4Quality,
            to: outputURL
        )
        try Task.checkCancellation()
        let size = fileSize(at: outputURL)
        guard size > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.exportFailed
        }
        return ScreenRecordingExportArtifact(url: outputURL, byteSize: size, pixelSize: targetSize, format: .mp4, request: request)
    }

    /// Only the fallback export preset chooses its own output dimensions.
    private static func encodedSize(at url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return nil }
        return try? await track.load(.naturalSize)
    }

    private struct SendableSessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
    }

    private struct SendableBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private final class UncheckedFlagBox: @unchecked Sendable {
        var value = false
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

    private static func transcodeMP4(
        asset: AVURLAsset,
        timeRange: CMTimeRange,
        quality: ScreenRecordingMP4Quality,
        to outputURL: URL
    ) async throws -> CGSize {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else { throw ScreenRecordingError.exportFailed }
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let oriented = naturalSize.applying(preferredTransform)
        let sourceSize = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        let target = quality.outputPixelSize(for: sourceSize)
        let nominalFPS = max(15, Int32((try? await videoTrack.load(.nominalFrameRate)) ?? 30))
        let bitRate = ScreenRecordingConfiguration.targetBitRate(
            width: target.width, height: target.height, fps: nominalFPS, factor: quality.bitsPerPixelFactor
        )
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []

        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = timeRange

            let videoOutput = AVAssetReaderTrackOutput(
                track: videoTrack,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            )
            videoOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(videoOutput) else { throw ScreenRecordingError.exportFailed }
            reader.add(videoOutput)

            var audioOutput: AVAssetReaderTrackOutput?
            if let audioTrack = audioTracks.first {
                let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                if reader.canAdd(output) {
                    reader.add(output)
                    audioOutput = output
                }
            }

            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            let videoInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: target.width,
                    AVVideoHeightKey: target.height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: bitRate,
                        AVVideoMaxKeyFrameIntervalKey: Int(nominalFPS) * 2,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                    ]
                ]
            )
            videoInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(videoInput) else { throw ScreenRecordingError.exportFailed }
            writer.add(videoInput)

            var audioInput: AVAssetWriterInput?
            if let audioTrack = audioTracks.first, audioOutput != nil {
                let formatDescriptions = try? await audioTrack.load(.formatDescriptions)
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: formatDescriptions?.first)
                input.expectsMediaDataInRealTime = false
                if writer.canAdd(input) {
                    writer.add(input)
                    audioInput = input
                }
            }

            guard reader.startReading(), writer.startWriting() else {
                try? FileManager.default.removeItem(at: outputURL)
                throw ScreenRecordingError.exportFailed
            }
            writer.startSession(atSourceTime: timeRange.start)

            let group = DispatchGroup()
            let videoQueue = DispatchQueue(label: "Seven.ScreenRecording.TranscodeVideo")
            let audioQueue = DispatchQueue(label: "Seven.ScreenRecording.TranscodeAudio")
            let videoPump = SendableBox((reader, videoInput, videoOutput))
            let writerBox = SendableBox(writer)
            let videoFinished = UncheckedFlagBox()

            group.enter()
            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                guard !videoFinished.value else { return }
                let (readerRef, input, output) = videoPump.value
                while input.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        readerRef.cancelReading()
                        input.markAsFinished()
                        videoFinished.value = true
                        group.leave()
                        return
                    }
                    if let sample = output.copyNextSampleBuffer() {
                        if !input.append(sample) {
                            input.markAsFinished()
                            videoFinished.value = true
                            group.leave()
                            return
                        }
                    } else {
                        input.markAsFinished()
                        videoFinished.value = true
                        group.leave()
                        return
                    }
                }
            }

            if let audioInput, let audioOutput {
                let audioPump = SendableBox((audioInput, audioOutput))
                let audioFinished = UncheckedFlagBox()
                group.enter()
                audioInput.requestMediaDataWhenReady(on: audioQueue) {
                    guard !audioFinished.value else { return }
                    let (input, output) = audioPump.value
                    while input.isReadyForMoreMediaData {
                        if Task.isCancelled {
                            input.markAsFinished()
                            audioFinished.value = true
                            group.leave()
                            return
                        }
                        if let sample = output.copyNextSampleBuffer() {
                            if !input.append(sample) {
                                input.markAsFinished()
                                audioFinished.value = true
                                group.leave()
                                return
                            }
                        } else {
                            input.markAsFinished()
                            audioFinished.value = true
                            group.leave()
                            return
                        }
                    }
                }
            }

            await withCheckedContinuation { continuation in
                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    writerBox.value.finishWriting {
                        continuation.resume()
                    }
                }
            }

            if Task.isCancelled || writer.status != .completed {
                try? FileManager.default.removeItem(at: outputURL)
                if Task.isCancelled { throw CancellationError() }
                throw ScreenRecordingError.exportFailed
            }
            return CGSize(width: target.width, height: target.height)
        }.value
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
        return ScreenRecordingExportArtifact(url: outcome, byteSize: size, pixelSize: targetSize, format: .gif, request: request)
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
        var frames: [ScreenRecordingSparseGIF.RasterFrame] = []
        var lastSlot = -1
        var frameStart = 0

        while reader.status == .reading && frames.count < ScreenRecordingSparseGIF.maximumFrameCount {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let sample = trackOutput.copyNextSampleBuffer() else { break }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard pts.isFinite else { continue }
            let offset = max(0, pts - start)
            let slot = Int((offset * fps + 0.000001).rounded(.down))
            let tick = Int((offset * 100).rounded())
            guard slot > lastSlot, frames.isEmpty || (tick >= frameStart + 2 && tick <= totalTicks - 2) else { continue }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            guard let sourceImage = ciContext.createCGImage(ciImage, from: ciImage.extent),
                  let (scaled, rgba) = scaleImageAndExtractRGBA(
                      sourceImage, width: targetWidth, height: targetHeight, colorSpace: colorSpace
                  ) else { continue }

            lastSlot = slot
            if let previous = frames.last {
                // A repeated sample extends the same hold. Only a visual change starts a new delay.
                guard ScreenRecordingSparseGIF.changedRect(
                    current: rgba, previous: previous.rgba, width: targetWidth, height: targetHeight
                ) != nil else { continue }
                frames[frames.count - 1].delaySeconds = Double(tick - frameStart) / 100
                frameStart = tick
            }
            frames.append(ScreenRecordingSparseGIF.RasterFrame(
                image: scaled,
                rgba: rgba,
                width: targetWidth,
                height: targetHeight,
                delaySeconds: Double(totalTicks - frameStart) / 100
            ))
        }

        if Task.isCancelled {
            reader.cancelReading()
            throw CancellationError()
        }
        guard !frames.isEmpty else { throw ScreenRecordingError.exportFailed }

        // Prefer differential-rectangle GIF encoding; fall back to full-frame ImageIO if needed.
        if let sparseData = ScreenRecordingSparseGIF.encode(frames) {
            try sparseData.write(to: outputURL, options: .atomic)
            return
        }

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else { throw ScreenRecordingError.exportFailed }
        let fileProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        CGImageDestinationSetProperties(destination, fileProps as CFDictionary)
        for frame in frames {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: outputURL)
                throw CancellationError()
            }
            let delay = max(0.02, frame.delaySeconds)
            let props: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ]
            CGImageDestinationAddImage(destination, frame.image, props as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.exportFailed
        }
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
        let created: CGImage? = data.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }
        guard let created else { return nil }
        return (created, data)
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
