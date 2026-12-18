import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import ScreenCaptureKit

enum ScreenRecordingError: LocalizedError, Equatable {
    case permissionDenied
    case displayUnavailable
    case emptyRecording
    case writerFailed
    case exportFailed
    case lowDiskSpace
    case cancelled

    var errorDescription: String? {
        switch self {
        case .permissionDenied: L10n.text("screenRecording.error.permissionDenied")
        case .displayUnavailable: L10n.text("screenRecording.error.displayUnavailable")
        case .emptyRecording: L10n.text("screenRecording.error.emptyRecording")
        case .writerFailed: L10n.text("screenRecording.error.writerFailed")
        case .exportFailed: L10n.text("screenRecording.error.exportFailed")
        case .lowDiskSpace: L10n.text("screenRecording.error.lowDiskSpace")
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
    var quality = ScreenRecordingQuality()
}

struct ScreenRecordingConfiguration: Sendable {
    let region: ScreenshotScrollCaptureRegion
    let excludedWindows: Set<CGWindowID>
    let microphoneEnabled: Bool
    let microphoneDeviceID: String
    let systemAudioEnabled: Bool
    let showsCursor: Bool
    let targetFormat: ScreenRecordingExportFormat
    let framesPerSecond: Int32
    let quality: ScreenRecordingQuality

    init(
        region: ScreenshotScrollCaptureRegion,
        excludedWindows: Set<CGWindowID>,
        microphoneEnabled: Bool,
        microphoneDeviceID: String = ScreenRecordingMicrophoneDevice.systemDefaultID,
        systemAudioEnabled: Bool = false,
        showsCursor: Bool = true,
        targetFormat: ScreenRecordingExportFormat = .mp4,
        framesPerSecond: Int32 = 30,
        quality: ScreenRecordingQuality = ScreenRecordingQuality()
    ) {
        self.region = region
        self.excludedWindows = excludedWindows
        self.microphoneEnabled = targetFormat == .mp4 && microphoneEnabled
        self.microphoneDeviceID = microphoneDeviceID
        self.systemAudioEnabled = targetFormat == .mp4 && systemAudioEnabled
        self.showsCursor = showsCursor
        self.targetFormat = targetFormat
        self.framesPerSecond = targetFormat == .gif ? Int32(quality.gif.framesPerSecond) : framesPerSecond
        self.quality = quality
    }

    func captureSize(sourceSize: CGSize, pixelScale: CGFloat) -> (width: Int, height: Int) {
        let native = Self.encodedPixelSize(sourceSize: sourceSize, pixelScale: pixelScale)
        let pixels = CGSize(width: native.width, height: native.height)
        if targetFormat == .mp4 { return quality.mp4.outputPixelSize(for: pixels) }
        let gif = quality.gif.outputPixelSize(for: pixels)
        // The intermediate H.264 stream needs even dimensions.
        return Self.encodedPixelSize(sourceSize: gif, pixelScale: 1)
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
    static func targetBitRate(width: Int, height: Int, fps: Int32, factor: Double = 0.14) -> Int {
        let pixelsPerSecond = Double(max(2, width) * max(2, height)) * Double(max(1, fps))
        let scaled = Int(pixelsPerSecond * factor)
        return min(24_000_000, max(1_600_000, scaled))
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

struct ScreenRecordingAudioLevels: Equatable, Sendable {
    var system: Float
    var microphone: Float

    static let silent = Self(system: 0, microphone: 0)
}

/// Computes normalized 0...1 RMS audio levels from PCM CMSampleBuffers for live status-bar feedback.
enum ScreenRecordingAudioLevelMeter {
    static func normalizedLevel(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { return 0 }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return 0 }

        var sizeNeeded = 0
        let probeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &sizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard probeStatus == noErr, sizeNeeded >= MemoryLayout<AudioBufferList>.size else { return 0 }

        var blockBuffer: CMBlockBuffer?
        let rawList = UnsafeMutableRawPointer.allocate(byteCount: sizeNeeded, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawList.deallocate() }
        let audioBufferList = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferList,
            bufferListSize: sizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return 0 }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)

        var sumSquares: Double = 0
        var count = 0

        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            if isFloat && asbd.mBitsPerChannel == 32 {
                let sampleCount = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let stride = max(1, sampleCount / 256)
                var i = 0
                while i < sampleCount {
                    let v = Double(data.loadUnaligned(fromByteOffset: i * MemoryLayout<Float>.size, as: Float.self))
                    if v.isFinite {
                        sumSquares += v * v
                        count += 1
                    }
                    i += stride
                }
            } else if isSignedInt && asbd.mBitsPerChannel == 16 {
                let sampleCount = Int(buffer.mDataByteSize) / MemoryLayout<Int16>.size
                let stride = max(1, sampleCount / 256)
                let scale = 1.0 / Double(Int16.max)
                var i = 0
                while i < sampleCount {
                    let v = Double(data.loadUnaligned(fromByteOffset: i * MemoryLayout<Int16>.size, as: Int16.self)) * scale
                    sumSquares += v * v
                    count += 1
                    i += stride
                }
            }
        }

        guard count > 0 else { return 0 }
        let rms = sqrt(sumSquares / Double(count))
        return normalizeRMS(rms)
    }

    static func normalizeRMS(_ rms: Double) -> Float {
        guard rms > 0.0001 else { return 0 }
        let db = 20.0 * log10(rms)
        // Map -48 dB (quiet noise floor) ... -8 dB (loud speech/audio) onto 0...1.
        let normalized = (db + 48.0) / 40.0
        return Float(min(1, max(0, normalized)))
    }
}

@MainActor
protocol ScreenRecordingEngineProtocol: AnyObject {
    var onUnexpectedFailure: ((Error) -> Void)? { get set }
    var onLowDiskSpace: (() -> Void)? { get set }
    var onAudioLevels: ((ScreenRecordingAudioLevels) -> Void)? { get set }
    var overlayCompositor: ScreenRecordingOverlayCompositor? { get set }
    func start(configuration: ScreenRecordingConfiguration) async throws
    func pause()
    func resume()
    func stop() async throws -> ScreenRecordingClip
    func cancel() async
}

/// AppKit may show a window before ScreenCaptureKit lists it. Allow two more lookups
/// after the initial snapshot, but never resubmit the same set of capture exceptions.
struct ScreenRecordingWindowFilterState {
    private static let retryLimit = 2
    private var requested: Set<CGWindowID>
    private var applied: Set<CGWindowID>
    private var remainingLookups = retryLimit

    init(requested: Set<CGWindowID>, applied: Set<CGWindowID>) {
        self.requested = requested
        self.applied = applied
    }

    mutating func shouldQuery(_ ids: Set<CGWindowID>) -> Bool {
        if ids != requested {
            requested = ids
            remainingLookups = 1 + Self.retryLimit
        }
        guard requested != applied, remainingLookups > 0 else { return false }
        // Charge the attempt before awaiting either system call, including failures.
        remainingLookups -= 1
        return true
    }

    func needsUpdate(_ matched: Set<CGWindowID>) -> Bool { matched != applied }

    mutating func didApply(_ matched: Set<CGWindowID>) {
        applied = matched
    }
}

/// Captures a display region with ScreenCaptureKit and writes crash-resilient fragmented MP4 via AVAssetWriter (macOS 14+).
/// Supports system audio, named microphone selection, virtual-clock pause/resume, live overlay compositing, and single-track audio mixing.
@MainActor
final class ScreenRecordingEngine: ScreenRecordingEngineProtocol {
    nonisolated static let minimumFreeDiskBytes: Int64 = 500 * 1024 * 1024

    var onUnexpectedFailure: ((Error) -> Void)?
    var onLowDiskSpace: (() -> Void)?
    var onAudioLevels: ((ScreenRecordingAudioLevels) -> Void)?
    var overlayCompositor: ScreenRecordingOverlayCompositor?

    private var stream: SCStream?
    private var streamOutput: StreamOutput?
    private var audioCapture: MicrophoneCapture?
    private var writer: RecordingWriter?
    private var diskMonitorTimer: Timer?
    private var activeConfiguration: ScreenRecordingConfiguration?
    private var workspaceDirectory: URL?
    private var outputURL: URL?
    private var encodedSize: CGSize = .zero
    private var audioActive = false
    private var systemAudioActive = false
    private var isStopping = false
    private var isStarting = false
    private var filterUpdates: Task<Void, Never>?
    private var startingMic: MicrophoneCapture?
    private var startingWriter: RecordingWriter?
    private var pauseRequested = false

    func start(configuration: ScreenRecordingConfiguration) async throws {
        guard stream == nil, !isStarting else { throw ScreenRecordingError.writerFailed }
        try Task.checkCancellation()
        isStarting = true
        isStopping = false
        pauseRequested = false
        defer { isStarting = false }
        let workspace = try ScreenRecordingTemporaryStore.makeSessionDirectory()
        var installed = false
        defer {
            startingMic = nil
            startingWriter = nil
            if !installed { try? FileManager.default.removeItem(at: workspace) }
        }
        guard Self.hasSufficientDiskSpace(at: workspace) else { throw ScreenRecordingError.lowDiskSpace }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard !Task.isCancelled, !isStopping else { throw CancellationError() }
        guard let display = content.displays.first(where: { $0.displayID == configuration.region.displayID }) else {
            throw ScreenRecordingError.displayUnavailable
        }
        let visibleIDs = Self.contentWindowIDs(in: NSApp.windows, excluding: configuration.excludedWindows)
        let exceptions = Self.captureExceptions(in: content, including: visibleIDs)
        let filter = try Self.captureFilter(content, display: display, exceptions: exceptions)
        let scale = CGFloat(filter.pointPixelScale)
        guard scale > 0 else { throw ScreenRecordingError.displayUnavailable }
        let sourceRect = configuration.region.sourceRect(pixelScale: scale)
        let dimensions = configuration.captureSize(sourceSize: sourceRect.size, pixelScale: scale)
        let fileURL = workspace.appending(path: "raw.mp4")

        var micCapture: MicrophoneCapture?
        if configuration.microphoneEnabled, ScreenRecordingMicrophonePermission.isAuthorized,
           let device = ScreenRecordingMicrophoneDevice.resolveDevice(preferredID: configuration.microphoneDeviceID) {
            let candidate = MicrophoneCapture(device: device)
            do {
                try candidate.start()
                micCapture = candidate
                startingMic = candidate
            } catch {
                candidate.stop()
            }
        }
        defer { if !installed { micCapture?.stop() } }
        let wantsMic = micCapture != nil
        let wantsSystemAudio = configuration.systemAudioEnabled

        let writer: RecordingWriter
        do {
            writer = try RecordingWriter(
                outputURL: fileURL,
                width: dimensions.width,
                height: dimensions.height,
                pixelScale: CGFloat(dimensions.width) / max(1, sourceRect.width),
                bitrateFactor: configuration.targetFormat == .mp4 ? configuration.quality.mp4.bitsPerPixelFactor : 0.14,
                fps: configuration.framesPerSecond,
                includeMicAudio: wantsMic,
                includeSystemAudio: wantsSystemAudio,
                compositor: overlayCompositor
            )
        } catch {
            throw ScreenRecordingError.writerFailed
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.sourceRect = sourceRect
        streamConfig.width = dimensions.width
        streamConfig.height = dimensions.height
        streamConfig.captureResolution = .best
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.colorSpaceName = CGColorSpace.sRGB
        streamConfig.showsCursor = configuration.showsCursor
        streamConfig.capturesAudio = wantsSystemAudio
        if wantsSystemAudio {
            streamConfig.excludesCurrentProcessAudio = true
            streamConfig.sampleRate = 48_000
            streamConfig.channelCount = 2
        }
        streamConfig.queueDepth = 3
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
            if wantsSystemAudio {
                try scStream.addStreamOutput(output, type: .audio, sampleHandlerQueue: writer.queue)
            }
            startingWriter = writer
            if pauseRequested { writer.pause() }
            micCapture?.deliver(to: writer)
            try Task.checkCancellation()
            try await scStream.startCapture()
            if isStopping || Task.isCancelled {
                micCapture?.stop()
                try? await scStream.stopCapture()
                throw CancellationError()
            }
        } catch {
            await writer.cancel()
            throw error
        }

        installed = true
        if pauseRequested { writer.pause() }
        self.stream = scStream
        self.streamOutput = output
        self.audioCapture = micCapture
        self.writer = writer
        self.activeConfiguration = configuration
        self.workspaceDirectory = workspace
        self.outputURL = fileURL
        self.encodedSize = CGSize(width: dimensions.width, height: dimensions.height)
        self.audioActive = wantsMic
        self.systemAudioActive = wantsSystemAudio
        writer.onAudioLevels = { [weak self] levels in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopping else { return }
                self.onAudioLevels?(levels)
            }
        }
        let matchedIDs = Set(exceptions.map(\.windowID))
        let initial = ScreenRecordingWindowFilterState(requested: visibleIDs, applied: matchedIDs)
        monitorContentWindows(initial: initial, excluding: configuration.excludedWindows)
        writer.startOverlayReplayTimer()
        startDiskSpaceMonitor(directory: workspace)
    }

    /// Include Seven content windows while leaving newly created recorder panels and swatches out by default.
    static func contentWindowIDs(in windows: [NSWindow], excluding excluded: Set<CGWindowID>) -> Set<CGWindowID> {
        Set(windows.compactMap { window in
            guard window.isVisible, window.windowNumber > 0, !(window is NSColorPanel),
                  window is ContentFontPanel || window.windowController is ScreenshotPinWindowController
                    || (window.styleMask.contains(.titled) && window.level == .normal)
            else { return nil }
            var ancestor: NSWindow? = window
            while let current = ancestor {
                if current is NSColorPanel || (current.windowNumber > 0 && excluded.contains(CGWindowID(current.windowNumber))) {
                    return nil
                }
                ancestor = current.parent
            }
            return CGWindowID(window.windowNumber)
        })
    }

    private static func captureExceptions(in content: SCShareableContent, including ids: Set<CGWindowID>) -> [SCWindow] {
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter { ids.contains($0.windowID) && $0.owningApplication?.processID == pid }
    }

    private static func captureFilter(_ content: SCShareableContent, display: SCDisplay,
                                      exceptions: [SCWindow]) throws -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let app = content.applications.first(where: { $0.processID == pid }) else {
            throw ScreenRecordingError.displayUnavailable
        }
        return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: exceptions)
    }

    private func monitorContentWindows(initial: ScreenRecordingWindowFilterState, excluding excluded: Set<CGWindowID>) {
        filterUpdates = Task { @MainActor [weak self] in
            var state = initial
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    guard self?.stream != nil else { return }
                    let ids = Self.contentWindowIDs(in: NSApp.windows, excluding: excluded)
                    guard state.shouldQuery(ids) else { continue }
                    guard let stream = self?.stream, let displayID = self?.activeConfiguration?.region.displayID else { return }
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    guard !Task.isCancelled, self?.stream === stream else { return }
                    guard ids == Self.contentWindowIDs(in: NSApp.windows, excluding: excluded),
                          let display = content.displays.first(where: { $0.displayID == displayID }) else { continue }
                    let exceptions = Self.captureExceptions(in: content, including: ids)
                    let matched = Set(exceptions.map(\.windowID))
                    guard state.needsUpdate(matched) else { continue }
                    let filter = try Self.captureFilter(content, display: display, exceptions: exceptions)
                    try await stream.updateContentFilter(filter)
                    state.didApply(matched)
                } catch {
                    if Task.isCancelled { return }
                }
            }
        }
    }

    func pause() {
        pauseRequested = true
        (writer ?? startingWriter)?.pause()
    }

    func resume() {
        pauseRequested = false
        (writer ?? startingWriter)?.resume()
    }

    func stop() async throws -> ScreenRecordingClip {
        guard let writer, let configuration = activeConfiguration, let workspace = workspaceDirectory, let outputURL else {
            throw ScreenRecordingError.emptyRecording
        }
        isStopping = true
        filterUpdates?.cancel()
        filterUpdates = nil
        startingMic?.stop()
        stopDiskSpaceMonitor()
        let activeStream = stream
        let activeMic = audioCapture
        stream = nil
        streamOutput = nil
        audioCapture = nil
        self.writer = nil
        workspaceDirectory = nil
        self.outputURL = nil
        activeConfiguration = nil

        activeMic?.stop()
        if let activeStream {
            try? await activeStream.stopCapture()
        }

        let result = await writer.finish()
        guard result.videoFrames > 0 else {
            try? FileManager.default.removeItem(at: workspace)
            throw ScreenRecordingError.emptyRecording
        }
        guard result.succeeded else {
            try? FileManager.default.removeItem(at: workspace)
            throw ScreenRecordingError.writerFailed
        }

        // When both system audio and microphone were recorded, mix them into a single AAC track so chat apps never drop track 2.
        let finalURL: URL
        if result.micSamples > 0 && result.systemAudioSamples > 0 {
            let mixedURL = workspace.appending(path: "mixed.mp4")
            if await Self.mixAudioTracksIntoSingleTrack(sourceURL: outputURL, destinationURL: mixedURL) {
                try? FileManager.default.removeItem(at: outputURL)
                finalURL = mixedURL
            } else {
                try? FileManager.default.removeItem(at: mixedURL)
                finalURL = outputURL
            }
        } else {
            finalURL = outputURL
        }

        let asset = AVURLAsset(url: finalURL)
        let loadedLength = try? await asset.load(.duration)
        let rawSeconds = loadedLength.map { CMTimeGetSeconds($0) } ?? result.elapsedSeconds
        let duration = (rawSeconds.isFinite && rawSeconds > 0.05) ? rawSeconds : max(0.25, result.elapsedSeconds)
        // Stopping the stream is asynchronous. Keep any trailing samples outside the editable range.
        let seconds = min(duration, configuration.targetFormat.recordingLimit ?? duration)
        guard seconds.isFinite, seconds > 0 else {
            try? FileManager.default.removeItem(at: workspace)
            throw ScreenRecordingError.emptyRecording
        }

        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let clip = ScreenRecordingClip(
            fileURL: finalURL,
            workspaceDirectory: workspace,
            pixelSize: encodedSize,
            seconds: seconds,
            hasAudio: (audioActive || systemAudioActive) && !audioTracks.isEmpty && (result.micSamples > 0 || result.systemAudioSamples > 0),
            targetFormat: configuration.targetFormat,
            captureRect: configuration.region.viewport,
            screenFrame: configuration.region.displayFrame,
            quality: configuration.quality
        )
        return clip
    }

    func cancel() async {
        isStopping = true
        filterUpdates?.cancel()
        filterUpdates = nil
        startingMic?.stop()
        stopDiskSpaceMonitor()
        let activeStream = stream
        let activeMic = audioCapture
        let activeWriter = writer ?? startingWriter
        let workspace = workspaceDirectory
        stream = nil
        streamOutput = nil
        audioCapture = nil
        writer = nil
        activeConfiguration = nil
        workspaceDirectory = nil
        outputURL = nil

        activeMic?.stop()
        if let activeStream {
            try? await activeStream.stopCapture()
        }
        if let activeWriter {
            await activeWriter.cancel()
        }
        if let workspace {
            try? FileManager.default.removeItem(at: workspace)
        }
    }

    private func startDiskSpaceMonitor(directory: URL) {
        stopDiskSpaceMonitor()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopping else { return }
                if !Self.hasSufficientDiskSpace(at: directory) {
                    self.stopDiskSpaceMonitor()
                    self.onLowDiskSpace?()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        diskMonitorTimer = timer
    }

    private func stopDiskSpaceMonitor() {
        diskMonitorTimer?.invalidate()
        diskMonitorTimer = nil
    }

    nonisolated static func hasSufficientDiskSpace(at directory: URL, minimumBytes: Int64 = minimumFreeDiskBytes) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        return available >= minimumBytes
    }

    /// Merges multi-track audio (system + microphone) into a single AAC track while passing video samples through untouched.
    nonisolated static func mixAudioTracksIntoSingleTrack(sourceURL: URL, destinationURL: URL) async -> Bool {
        do {
            let asset = AVURLAsset(url: sourceURL)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard let videoTrack = videoTracks.first, audioTracks.count >= 2 else { return false }

            let reader = try AVAssetReader(asset: asset)
            let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
            videoOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(videoOutput) else { return false }
            reader.add(videoOutput)

            let audioOutput = AVAssetReaderAudioMixOutput(
                audioTracks: audioTracks,
                audioSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
            )
            audioOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(audioOutput) else { return false }
            reader.add(audioOutput)

            let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
            let formatHints = try await videoTrack.load(.formatDescriptions)
            let videoInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: nil,
                sourceFormatHint: formatHints.first
            )
            videoInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(videoInput) else { return false }
            writer.add(videoInput)

            let audioInput = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 192_000
                ]
            )
            audioInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(audioInput) else { return false }
            writer.add(audioInput)

            guard reader.startReading(), writer.startWriting() else { return false }
            writer.startSession(atSourceTime: .zero)

            let group = DispatchGroup()
            let videoQueue = DispatchQueue(label: "Seven.ScreenRecording.MixVideo")
            let audioQueue = DispatchQueue(label: "Seven.ScreenRecording.MixAudio")
            let videoPump = UncheckedAVBox((videoInput, videoOutput))
            let audioPump = UncheckedAVBox((audioInput, audioOutput))
            let writerBox = UncheckedAVBox(writer)
            let readerBox = UncheckedAVBox(reader)
            let videoFinished = UncheckedFlagBox()
            let audioFinished = UncheckedFlagBox()

            group.enter()
            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                guard !videoFinished.value else { return }
                let (input, output) = videoPump.value
                while input.isReadyForMoreMediaData {
                    if let sample = output.copyNextSampleBuffer() {
                        if !input.append(sample) {
                            readerBox.value.cancelReading()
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

            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                guard !audioFinished.value else { return }
                let (input, output) = audioPump.value
                while input.isReadyForMoreMediaData {
                    if let sample = output.copyNextSampleBuffer() {
                        if !input.append(sample) {
                            readerBox.value.cancelReading()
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

            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        writerBox.value.finishWriting { continuation.resume() }
                    }
                }
            } onCancel: {
                readerBox.value.cancelReading()
            }
            return !Task.isCancelled && reader.status == .completed && writer.status == .completed
        } catch {
            return false
        }
    }
}

private struct UncheckedAVBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

private final class UncheckedFlagBox: @unchecked Sendable {
    var value = false
}

private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let writer: RecordingWriter
    private let onError: (Error) -> Void

    init(writer: RecordingWriter, onError: @escaping (Error) -> Void) {
        self.writer = writer
        self.onError = onError
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen {
            writer.appendVideo(sampleBuffer)
        } else if type == .audio {
            writer.appendSystemAudio(sampleBuffer)
        }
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

    private let output = AVCaptureAudioDataOutput()

    func start() throws {
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw ScreenRecordingError.writerFailed
        }
        session.addInput(input)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw ScreenRecordingError.writerFailed
        }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        guard session.isRunning else { throw ScreenRecordingError.writerFailed }
    }

    func deliver(to writer: RecordingWriter) {
        self.writer = writer
        output.setSampleBufferDelegate(self, queue: writer.queue)
    }

    func stop() {
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning {
            session.stopRunning()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        writer?.appendMicAudio(sampleBuffer)
    }
}

/// Serializes video, system audio, and microphone appends with virtual-clock pause offset, crash-safe 5s fragments,
/// and live overlay compositing (including static-screen replay while fading annotations/ripples/keystrokes are active).
private final class RecordingWriter: @unchecked Sendable {
    struct FinishResult: Sendable {
        let succeeded: Bool
        let videoFrames: Int
        let micSamples: Int
        let systemAudioSamples: Int
        let elapsedSeconds: Double
    }

    let queue = DispatchQueue(label: "Seven.ScreenRecording.Writer", qos: .userInitiated)
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let micAudioInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private let compositor: ScreenRecordingOverlayCompositor?
    private let width: Int
    private let height: Int
    private let pixelScale: CGFloat
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private var sessionStartTime: CMTime?
    private var lastAdjustedVideoPTS: CMTime?
    private var lastMicAudioEndPTS: CMTime?
    private var lastSystemAudioEndPTS: CMTime?
    private var lastFrameWallTime: TimeInterval = 0
    private var lastRawBuffer: CVPixelBuffer?
    private var paused = false
    private var pauseStartPTS: CMTime?
    private var accumulatedPauseOffset = CMTime.zero
    private var lastCompositedRevision: UInt64 = 0
    private var replayTimer: DispatchSourceTimer?
    private let replayInterval: TimeInterval
    private var lastSystemAudioLevel: Float = 0
    private var lastMicAudioLevel: Float = 0
    private var lastSystemAudioLevelTime: TimeInterval = 0
    private var lastMicAudioLevelTime: TimeInterval = 0
    private var lastAudioReportTime: TimeInterval = 0
    var onAudioLevels: ((ScreenRecordingAudioLevels) -> Void)?

    private var videoFrames = 0
    private var micSamples = 0
    private var systemAudioSamples = 0
    private var finished = false

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        pixelScale: CGFloat,
        bitrateFactor: Double,
        fps: Int32,
        includeMicAudio: Bool,
        includeSystemAudio: Bool,
        compositor: ScreenRecordingOverlayCompositor?
    ) throws {
        self.width = width
        self.height = height
        self.pixelScale = pixelScale
        self.compositor = compositor
        self.replayInterval = 1 / Double(max(30, fps))

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        // Write playable 5-second movie fragments so crashes or power loss preserve captured footage.
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)

        let bitRate = ScreenRecordingConfiguration.targetBitRate(width: width, height: height, fps: fps, factor: bitrateFactor)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(fps)
            ]
        ]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw ScreenRecordingError.writerFailed }
        writer.add(video)

        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video,
            sourcePixelBufferAttributes: adaptorAttributes
        )

        var micInput: AVAssetWriterInput?
        if includeMicAudio {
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
                micInput = input
            }
        }

        var sysInput: AVAssetWriterInput?
        if includeSystemAudio {
            let sysSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: sysSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                sysInput = input
            }
        }

        guard writer.startWriting() else { throw ScreenRecordingError.writerFailed }
        self.assetWriter = writer
        self.videoInput = video
        self.pixelBufferAdaptor = adaptor
        self.micAudioInput = micInput
        self.systemAudioInput = sysInput
    }

    func startOverlayReplayTimer() {
        queue.async { [weak self] in
            guard let self, self.compositor != nil, self.replayTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + .milliseconds(40), repeating: self.replayInterval)
            timer.setEventHandler { [weak self] in
                self?.replayStaticFrameIfNeeded()
            }
            timer.resume()
            self.replayTimer = timer
        }
    }

    func pause() {
        queue.async { [self] in
            guard !finished, !paused else { return }
            paused = true
            pauseStartPTS = CMClockGetTime(CMClockGetHostTimeClock())
            lastSystemAudioLevel = 0
            lastMicAudioLevel = 0
            onAudioLevels?(.silent)
        }
    }

    func resume() {
        queue.async { [self] in
            guard !finished, paused else { return }
            paused = false
            if let pauseStart = pauseStartPTS {
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                if now > pauseStart {
                    accumulatedPauseOffset = CMTimeAdd(accumulatedPauseOffset, CMTimeSubtract(now, pauseStart))
                }
            }
            pauseStartPTS = nil
        }
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, !paused, assetWriter.status == .writing,
              sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, !rawPTS.isIndefinite else { return }

        let adjustedPTS = CMTimeSubtract(rawPTS, accumulatedPauseOffset)
        if sessionStartTime == nil {
            sessionStartTime = adjustedPTS
            assetWriter.startSession(atSourceTime: adjustedPTS)
        }
        if let lastAdjustedVideoPTS, adjustedPTS <= lastAdjustedVideoPTS { return }
        guard videoInput.isReadyForMoreMediaData else { return }

        // Retain only the latest complete frame for static-screen replay. It stays
        // read-only; rendering an overlay always writes into a separate pool buffer.
        lastRawBuffer = compositor == nil ? nil : imageBuffer
        lastFrameWallTime = ProcessInfo.processInfo.systemUptime

        if let compositor {
            lastCompositedRevision = compositor.currentRevision
            if compositor.hasVisibleContent(recording: true),
               let composited = renderCompositedBuffer(from: imageBuffer, compositor: compositor) {
                if pixelBufferAdaptor.append(composited, withPresentationTime: adjustedPTS) {
                    videoFrames += 1
                    lastAdjustedVideoPTS = adjustedPTS
                }
                return
            }
        }

        if pixelBufferAdaptor.append(imageBuffer, withPresentationTime: adjustedPTS) {
            videoFrames += 1
            lastAdjustedVideoPTS = adjustedPTS
        }
    }

    /// Re-emits the latest captured frame when overlay animations tick or annotations change on an idle static screen.
    private func replayStaticFrameIfNeeded() {
        guard !finished, !paused, assetWriter.status == .writing, let compositor, sessionStartTime != nil,
              let raw = lastRawBuffer, videoInput.isReadyForMoreMediaData else { return }
        let nowWall = ProcessInfo.processInfo.systemUptime
        // A moving cursor can change every tick. Let active screen frames carry those
        // changes instead of inserting a second stream of frames between them.
        guard nowWall - lastFrameWallTime >= replayInterval * 0.8 else { return }
        let revision = compositor.currentRevision
        let overlayChanged = revision != lastCompositedRevision
        guard overlayChanged || (nowWall - lastFrameWallTime >= 0.04 && compositor.hasAnimatedContent(at: nowWall)) else {
            return
        }

        let rawPTS = CMClockGetTime(CMClockGetHostTimeClock())
        let adjustedPTS = CMTimeSubtract(rawPTS, accumulatedPauseOffset)
        if let lastAdjustedVideoPTS, adjustedPTS <= lastAdjustedVideoPTS { return }
        let bufferToWrite: CVPixelBuffer
        if compositor.hasVisibleContent(at: nowWall, recording: true), let composited = renderCompositedBuffer(from: raw, compositor: compositor) {
            bufferToWrite = composited
        } else {
            bufferToWrite = raw
        }
        if pixelBufferAdaptor.append(bufferToWrite, withPresentationTime: adjustedPTS) {
            videoFrames += 1
            lastAdjustedVideoPTS = adjustedPTS
            lastFrameWallTime = nowWall
            lastCompositedRevision = revision
        }
    }

    func appendMicAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, !paused, let micAudioInput else { return }
        let level = ScreenRecordingAudioLevelMeter.normalizedLevel(from: sampleBuffer)
        let now = ProcessInfo.processInfo.systemUptime
        lastMicAudioLevel = level
        lastMicAudioLevelTime = now
        reportAudioLevelsIfNeeded(now: now)
        if appendAdjustedAudio(sampleBuffer, to: micAudioInput, lastTrackEndPTS: &lastMicAudioEndPTS) {
            micSamples += 1
        }
    }

    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, !paused, let systemAudioInput else { return }
        let level = ScreenRecordingAudioLevelMeter.normalizedLevel(from: sampleBuffer)
        let now = ProcessInfo.processInfo.systemUptime
        lastSystemAudioLevel = level
        lastSystemAudioLevelTime = now
        reportAudioLevelsIfNeeded(now: now)
        if appendAdjustedAudio(sampleBuffer, to: systemAudioInput, lastTrackEndPTS: &lastSystemAudioEndPTS) {
            systemAudioSamples += 1
        }
    }

    private func reportAudioLevelsIfNeeded(now: TimeInterval) {
        guard let onAudioLevels, now - lastAudioReportTime >= 0.055 else { return }
        lastAudioReportTime = now
        let sys = (now - lastSystemAudioLevelTime <= 0.25) ? lastSystemAudioLevel : 0
        let mic = (now - lastMicAudioLevelTime <= 0.25) ? lastMicAudioLevel : 0
        onAudioLevels(ScreenRecordingAudioLevels(system: sys, microphone: mic))
    }

    private func appendAdjustedAudio(
        _ sampleBuffer: CMSampleBuffer,
        to input: AVAssetWriterInput,
        lastTrackEndPTS: inout CMTime?
    ) -> Bool {
        guard assetWriter.status == .writing,
              let sessionStartTime,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0,
              input.isReadyForMoreMediaData else { return false }
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, !rawPTS.isIndefinite else { return false }
        let adjustedPTS = CMTimeSubtract(rawPTS, accumulatedPauseOffset)
        guard adjustedPTS >= sessionStartTime else { return false }
        if let lastEnd = lastTrackEndPTS, adjustedPTS < lastEnd {
            return false
        }

        // Deep-copy into an owned CMBlockBuffer with adjusted timing so recycled SCStream buffers never fail AVAssetWriter.
        guard let cleanBuffer = ScreenRecordingAudioBufferCopy.makeCleanCopy(
            from: sampleBuffer,
            presentationTimeStamp: adjustedPTS
        ) else { return false }

        guard input.append(cleanBuffer) else { return false }
        let duration = CMSampleBufferGetDuration(cleanBuffer)
        if duration.isValid, !duration.isIndefinite, duration > .zero {
            lastTrackEndPTS = CMTimeAdd(adjustedPTS, duration)
        } else {
            lastTrackEndPTS = adjustedPTS
        }
        return true
    }

    private func copyPixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pool = pixelBufferAdaptor.pixelBufferPool else { return nil }
        var dest: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dest) == kCVReturnSuccess, let target = dest else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(target, [])
        defer {
            CVPixelBufferUnlockBaseAddress(target, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(source),
              let dstBase = CVPixelBufferGetBaseAddress(target) else { return nil }
        let srcStride = CVPixelBufferGetBytesPerRow(source)
        let dstStride = CVPixelBufferGetBytesPerRow(target)
        let copyHeight = min(CVPixelBufferGetHeight(source), CVPixelBufferGetHeight(target))
        let copyRowBytes = min(srcStride, dstStride)
        if srcStride == dstStride {
            memcpy(dstBase, srcBase, copyHeight * srcStride)
        } else {
            for row in 0..<copyHeight {
                memcpy(dstBase.advanced(by: row * dstStride), srcBase.advanced(by: row * srcStride), copyRowBytes)
            }
        }
        return target
    }

    private func renderCompositedBuffer(from source: CVPixelBuffer, compositor: ScreenRecordingOverlayCompositor) -> CVPixelBuffer? {
        guard let target = copyPixelBuffer(source) else { return nil }
        CVPixelBufferLockBaseAddress(target, [])
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        guard let base = CVPixelBufferGetBaseAddress(target) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(target)
        let w = CVPixelBufferGetWidth(target)
        let h = CVPixelBufferGetHeight(target)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: base,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        compositor.draw(
            in: context,
            canvasRect: CGRect(x: 0, y: 0, width: w, height: h),
            scale: pixelScale,
            recording: true,
            flippedToTopOrigin: false
        )
        return target
    }

    func finish() async -> FinishResult {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                replayTimer?.cancel()
                replayTimer = nil
                guard !finished else {
                    continuation.resume(returning: FinishResult(succeeded: false, videoFrames: 0, micSamples: 0, systemAudioSamples: 0, elapsedSeconds: 0))
                    return
                }
                finished = true
                lastRawBuffer = nil
                let frames = videoFrames
                let mic = micSamples
                let sys = systemAudioSamples

                let rawEnd: CMTime
                if paused, let pauseStart = pauseStartPTS {
                    rawEnd = pauseStart
                } else {
                    rawEnd = CMClockGetTime(CMClockGetHostTimeClock())
                }
                let adjustedNow = CMTimeSubtract(rawEnd, accumulatedPauseOffset)
                var endPTS = lastAdjustedVideoPTS ?? .zero
                for candidate in [adjustedNow, lastMicAudioEndPTS, lastSystemAudioEndPTS].compactMap({ $0 }) {
                    if candidate.isValid, !candidate.isIndefinite, candidate > endPTS {
                        endPTS = candidate
                    }
                }
                let elapsed: Double
                if let start = sessionStartTime, endPTS.isValid {
                    elapsed = max(0, CMTimeGetSeconds(CMTimeSubtract(endPTS, start)))
                } else {
                    elapsed = 0
                }
                guard sessionStartTime != nil, frames > 0 else {
                    assetWriter.cancelWriting()
                    continuation.resume(returning: FinishResult(succeeded: false, videoFrames: 0, micSamples: 0, systemAudioSamples: 0, elapsedSeconds: 0))
                    return
                }
                if assetWriter.status != .writing {
                    continuation.resume(returning: FinishResult(succeeded: false, videoFrames: frames, micSamples: mic, systemAudioSamples: sys, elapsedSeconds: elapsed))
                    return
                }
                videoInput.markAsFinished()
                micAudioInput?.markAsFinished()
                systemAudioInput?.markAsFinished()
                if let start = sessionStartTime, endPTS > start {
                    assetWriter.endSession(atSourceTime: endPTS)
                }
                assetWriter.finishWriting {
                    if let pool = self.pixelBufferAdaptor.pixelBufferPool {
                        CVPixelBufferPoolFlush(pool, .excessBuffers)
                    }
                    let ok = self.assetWriter.status == .completed
                    continuation.resume(returning: FinishResult(succeeded: ok, videoFrames: frames, micSamples: mic, systemAudioSamples: sys, elapsedSeconds: elapsed))
                }
            }
        }
    }

    func cancel() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                replayTimer?.cancel()
                replayTimer = nil
                guard !finished else {
                    continuation.resume()
                    return
                }
                finished = true
                lastRawBuffer = nil
                assetWriter.cancelWriting()
                if let pool = pixelBufferAdaptor.pixelBufferPool {
                    CVPixelBufferPoolFlush(pool, .excessBuffers)
                }
                continuation.resume()
            }
        }
    }
}

/// Deep-copies incoming SCStream / AVCapture audio CMSampleBuffers into freshly owned CMBlockBuffers
/// with adjusted presentation timestamps so AVAssetWriter never reads recycled capture buffers.
enum ScreenRecordingAudioBufferCopy {
    static func makeCleanCopy(from sampleBuffer: CMSampleBuffer, presentationTimeStamp: CMTime) -> CMSampleBuffer? {
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0,
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc),
              let sourceBlock = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return nil
        }

        let dataLength = CMBlockBufferGetDataLength(sourceBlock)
        guard dataLength > 0 else { return nil }

        var copiedBlock: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: dataLength,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: dataLength,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &copiedBlock
        ) == noErr,
              let block = copiedBlock else {
            return nil
        }

        var destPointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            block,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: nil,
            dataPointerOut: &destPointer
        ) == noErr,
              let dstPtr = destPointer,
              CMBlockBufferCopyDataBytes(
                  sourceBlock,
                  atOffset: 0,
                  dataLength: dataLength,
                  destination: dstPtr
              ) == noErr else {
            return nil
        }

        let sampleRate = max(1, asbd.pointee.mSampleRate)
        let perSampleDuration = CMTime(value: 1, timescale: CMTimeScale(sampleRate.rounded()))
        var timing = CMSampleTimingInfo(
            duration: perSampleDuration,
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )

        var outputBuffer: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: numSamples,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &outputBuffer
        ) == noErr else {
            return nil
        }
        return outputBuffer
    }
}
