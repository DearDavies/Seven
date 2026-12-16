import AVFoundation
import CoreGraphics
import CoreMedia
import Dispatch
import Foundation
import ScreenCaptureKit

enum ScreenRecordingError: LocalizedError, Equatable {
    case permissionDenied
    case displayUnavailable
    case emptyRecording
    case writerFailed
    case exportFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .permissionDenied: L10n.text("screenRecording.error.permissionDenied")
        case .displayUnavailable: L10n.text("screenRecording.error.displayUnavailable")
        case .emptyRecording: L10n.text("screenRecording.error.emptyRecording")
        case .writerFailed: L10n.text("screenRecording.error.writerFailed")
        case .exportFailed: L10n.text("screenRecording.error.exportFailed")
        case .cancelled: nil
        }
    }
}

struct ScreenRecordingClip: Equatable, Sendable {
    let fileURL: URL
    let workspaceDirectory: URL
    let pixelSize: CGSize
    let seconds: Double
    let hasAudio: Bool
    let targetFormat: ScreenRecordingExportFormat
    let captureRect: CGRect
    let screenFrame: CGRect
}

struct ScreenRecordingConfiguration: Sendable {
    let region: ScreenshotScrollCaptureRegion
    let excludedWindows: Set<CGWindowID>
    let microphoneEnabled: Bool
    let targetFormat: ScreenRecordingExportFormat
    let framesPerSecond: Int32

    init(
        region: ScreenshotScrollCaptureRegion,
        excludedWindows: Set<CGWindowID>,
        microphoneEnabled: Bool,
        targetFormat: ScreenRecordingExportFormat = .mp4,
        framesPerSecond: Int32 = 30
    ) {
        self.region = region
        self.excludedWindows = excludedWindows
        self.microphoneEnabled = targetFormat == .mp4 && microphoneEnabled
        self.targetFormat = targetFormat
        self.framesPerSecond = framesPerSecond
    }

    /// Video encoders require even dimensions; clamp down to the nearest even pixel size >= 2.
    static func encodedPixelSize(sourceSize: CGSize, pixelScale: CGFloat) -> (width: Int, height: Int) {
        let rawWidth = Int((sourceSize.width * pixelScale).rounded())
        let rawHeight = Int((sourceSize.height * pixelScale).rounded())
        let width = max(2, rawWidth - (rawWidth % 2))
        let height = max(2, rawHeight - (rawHeight % 2))
        return (width, height)
    }

    /// Scales average H.264 bitrate smoothly with pixel area to keep UI text sharp without bloating files.
    static func targetBitRate(width: Int, height: Int, fps: Int32) -> Int {
        let pixelsPerSecond = Double(max(2, width) * max(2, height)) * Double(max(1, fps))
        let scaled = Int(pixelsPerSecond * 0.14)
        return min(16_000_000, max(2_500_000, scaled))
    }
}

enum ScreenRecordingMicrophonePermission {
    static var isAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var status: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

@MainActor
protocol ScreenRecordingEngineProtocol: AnyObject {
    var onUnexpectedFailure: ((Error) -> Void)? { get set }
    func start(configuration: ScreenRecordingConfiguration) async throws
    func stop() async throws -> ScreenRecordingClip
    func cancel() async
}

/// Captures a display region with ScreenCaptureKit and writes MP4 via AVAssetWriter (macOS 14+ compatible).
/// When microphone recording is enabled, an independent AVCaptureSession provides PCM audio aligned on the host clock.
@MainActor
final class ScreenRecordingEngine: ScreenRecordingEngineProtocol {
    var onUnexpectedFailure: ((Error) -> Void)?

    private var stream: SCStream?
    private var streamOutput: StreamOutput?
    private var audioCapture: MicrophoneCapture?
    private var writer: RecordingWriter?
    private var activeConfiguration: ScreenRecordingConfiguration?
    private var workspaceDirectory: URL?
    private var outputURL: URL?
    private var encodedSize: CGSize = .zero
    private var audioActive = false
    private var isStopping = false

    func start(configuration: ScreenRecordingConfiguration) async throws {
        guard stream == nil else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == configuration.region.displayID }) else {
            throw ScreenRecordingError.displayUnavailable
        }
        let excluded = content.windows.filter { configuration.excludedWindows.contains($0.windowID) }
        let filter: SCContentFilter
        if excluded.count == configuration.excludedWindows.count {
            filter = SCContentFilter(display: display, excludingWindows: excluded)
        } else if let ownApp = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
            filter = SCContentFilter(display: display, excludingApplications: [ownApp], exceptingWindows: [])
        } else {
            throw ScreenRecordingError.displayUnavailable
        }

        let scale = CGFloat(filter.pointPixelScale)
        guard scale > 0 else { throw ScreenRecordingError.displayUnavailable }
        let sourceRect = configuration.region.sourceRect(pixelScale: scale)
        let dimensions = ScreenRecordingConfiguration.encodedPixelSize(sourceSize: sourceRect.size, pixelScale: scale)

        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        let fileURL = workspace.appending(path: "raw.mp4")

        var wantsAudio = configuration.microphoneEnabled && ScreenRecordingMicrophonePermission.isAuthorized
        let micCapture: MicrophoneCapture?
        if wantsAudio, let device = AVCaptureDevice.default(for: .audio) {
            micCapture = MicrophoneCapture(device: device)
        } else {
            wantsAudio = false
            micCapture = nil
        }

        let writer: RecordingWriter
        do {
            writer = try RecordingWriter(
                outputURL: fileURL,
                width: dimensions.width,
                height: dimensions.height,
                fps: configuration.framesPerSecond,
                includeAudio: wantsAudio
            )
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw ScreenRecordingError.writerFailed
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.sourceRect = sourceRect
        streamConfig.width = dimensions.width
        streamConfig.height = dimensions.height
        streamConfig.captureResolution = .best
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.colorSpaceName = CGColorSpace.sRGB
        streamConfig.showsCursor = true
        streamConfig.capturesAudio = false
        streamConfig.queueDepth = 5
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: configuration.framesPerSecond)

        let output = StreamOutput(writer: writer) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopping else { return }
                self.onUnexpectedFailure?(error)
            }
        }
        let scStream = SCStream(filter: filter, configuration: streamConfig, delegate: output)
        do {
            try scStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: writer.queue)
            if let micCapture {
                do {
                    try micCapture.start(deliveringTo: writer)
                } catch {
                    // Fall back to silent recording if the microphone fails to start.
                    wantsAudio = false
                    micCapture.stop()
                    writer.disableAudio()
                }
            }
            try await scStream.startCapture()
        } catch {
            micCapture?.stop()
            await writer.cancel()
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }

        self.stream = scStream
        self.streamOutput = output
        self.audioCapture = wantsAudio ? micCapture : nil
        self.writer = writer
        self.activeConfiguration = configuration
        self.workspaceDirectory = workspace
        self.outputURL = fileURL
        self.encodedSize = CGSize(width: dimensions.width, height: dimensions.height)
        self.audioActive = wantsAudio
        self.isStopping = false
    }

    func stop() async throws -> ScreenRecordingClip {
        guard let writer, let configuration = activeConfiguration, let workspace = workspaceDirectory, let outputURL else {
            throw ScreenRecordingError.emptyRecording
        }
        isStopping = true
        let activeStream = stream
        let activeMic = audioCapture
        stream = nil
        streamOutput = nil
        audioCapture = nil
        self.writer = nil
        activeConfiguration = nil

        if let activeStream {
            try? await activeStream.stopCapture()
        }
        activeMic?.stop()

        let result = await writer.finish()
        guard result.succeeded, result.videoFrames > 0 else {
            try? FileManager.default.removeItem(at: workspace)
            throw ScreenRecordingError.emptyRecording
        }

        let asset = AVURLAsset(url: outputURL)
        let loadedLength = try? await asset.load(.duration)
        let rawSeconds = loadedLength.map { CMTimeGetSeconds($0) } ?? result.elapsedSeconds
        let seconds = (rawSeconds.isFinite && rawSeconds > 0.05) ? rawSeconds : max(0.25, result.elapsedSeconds)
        guard seconds.isFinite, seconds > 0 else {
            try? FileManager.default.removeItem(at: workspace)
            throw ScreenRecordingError.emptyRecording
        }

        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let clip = ScreenRecordingClip(
            fileURL: outputURL,
            workspaceDirectory: workspace,
            pixelSize: encodedSize,
            seconds: seconds,
            hasAudio: audioActive && !audioTracks.isEmpty && result.audioSamples > 0,
            targetFormat: configuration.targetFormat,
            captureRect: configuration.region.viewport,
            screenFrame: configuration.region.displayFrame
        )
        workspaceDirectory = nil
        self.outputURL = nil
        return clip
    }

    func cancel() async {
        isStopping = true
        let activeStream = stream
        let activeMic = audioCapture
        let activeWriter = writer
        let workspace = workspaceDirectory
        stream = nil
        streamOutput = nil
        audioCapture = nil
        writer = nil
        activeConfiguration = nil
        workspaceDirectory = nil
        outputURL = nil

        if let activeStream {
            try? await activeStream.stopCapture()
        }
        activeMic?.stop()
        if let activeWriter {
            await activeWriter.cancel()
        }
        if let workspace {
            try? FileManager.default.removeItem(at: workspace)
        }
    }
}

private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let writer: RecordingWriter
    private let onError: (Error) -> Void

    init(writer: RecordingWriter, onError: @escaping (Error) -> Void) {
        self.writer = writer
        self.onError = onError
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        writer.appendVideo(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError(error)
    }
}

private final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let device: AVCaptureDevice
    private let session = AVCaptureSession()
    private weak var writer: RecordingWriter?

    init(device: AVCaptureDevice) {
        self.device = device
        super.init()
    }

    func start(deliveringTo writer: RecordingWriter) throws {
        self.writer = writer
        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw ScreenRecordingError.writerFailed
        }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: writer.queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw ScreenRecordingError.writerFailed
        }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
    }

    func stop() {
        if session.isRunning {
            session.stopRunning()
        }
        writer = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        writer?.appendAudio(sampleBuffer)
    }
}

/// Serializes video and microphone sample appends on one dedicated dispatch queue with synchronized session start time.
private final class RecordingWriter: @unchecked Sendable {
    struct FinishResult: Sendable {
        let succeeded: Bool
        let videoFrames: Int
        let audioSamples: Int
        let elapsedSeconds: Double
    }

    let queue = DispatchQueue(label: "Seven.ScreenRecording.Writer", qos: .userInitiated)
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private var audioInput: AVAssetWriterInput?
    private var sessionStartTime: CMTime?
    private var lastVideoPTS: CMTime?
    private var videoFrames = 0
    private var audioSamples = 0
    private var finished = false

    init(outputURL: URL, width: Int, height: Int, fps: Int32, includeAudio: Bool) throws {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let bitRate = ScreenRecordingConfiguration.targetBitRate(width: width, height: height, fps: fps)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(fps)
            ]
        ]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw ScreenRecordingError.writerFailed }
        writer.add(video)

        var audio: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audio = input
            }
        }

        guard writer.startWriting() else { throw ScreenRecordingError.writerFailed }
        self.assetWriter = writer
        self.videoInput = video
        self.audioInput = audio
    }

    func disableAudio() {
        queue.sync {
            audioInput = nil
        }
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete,
              CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, !pts.isIndefinite else { return }

        if sessionStartTime == nil {
            sessionStartTime = pts
            assetWriter.startSession(atSourceTime: pts)
        }
        if let lastVideoPTS, pts <= lastVideoPTS { return }
        guard videoInput.isReadyForMoreMediaData else { return }
        if videoInput.append(sampleBuffer) {
            videoFrames += 1
            lastVideoPTS = pts
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, let audioInput, let sessionStartTime,
              sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, !pts.isIndefinite, pts >= sessionStartTime else { return }
        guard audioInput.isReadyForMoreMediaData else { return }
        if audioInput.append(sampleBuffer) {
            audioSamples += 1
        }
    }

    func finish() async -> FinishResult {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !finished else {
                    continuation.resume(returning: FinishResult(succeeded: false, videoFrames: 0, audioSamples: 0, elapsedSeconds: 0))
                    return
                }
                finished = true
                let frames = videoFrames
                let samples = audioSamples
                let nowPTS = CMClockGetTime(CMClockGetHostTimeClock())
                let endPTS: CMTime
                if let last = lastVideoPTS, nowPTS.isValid, !nowPTS.isIndefinite, nowPTS > last {
                    endPTS = nowPTS
                } else {
                    endPTS = lastVideoPTS ?? .zero
                }
                let elapsed: Double
                if let start = sessionStartTime, endPTS.isValid {
                    elapsed = max(0, CMTimeGetSeconds(CMTimeSubtract(endPTS, start)))
                } else {
                    elapsed = 0
                }
                guard sessionStartTime != nil, frames > 0 else {
                    assetWriter.cancelWriting()
                    continuation.resume(returning: FinishResult(succeeded: false, videoFrames: 0, audioSamples: 0, elapsedSeconds: 0))
                    return
                }
                videoInput.markAsFinished()
                audioInput?.markAsFinished()
                if let start = sessionStartTime, endPTS > start {
                    assetWriter.endSession(atSourceTime: endPTS)
                }
                assetWriter.finishWriting {
                    let ok = self.assetWriter.status == .completed
                    continuation.resume(returning: FinishResult(succeeded: ok, videoFrames: frames, audioSamples: samples, elapsedSeconds: elapsed))
                }
            }
        }
    }

    func cancel() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !finished else {
                    continuation.resume()
                    return
                }
                finished = true
                assetWriter.cancelWriting()
                continuation.resume()
            }
        }
    }
}
