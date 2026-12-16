import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import os
import ScreenCaptureKit

struct ScreenshotScrollCaptureRegion {
    let displayID: CGDirectDisplayID
    let viewport: CGRect
    let displayFrame: CGRect

    /// Convert AppKit screen coordinates to the selected display's local top-left coordinates.
    func sourceRect(pixelScale: CGFloat) -> CGRect {
        let local = CGRect(x: viewport.minX - displayFrame.minX, y: displayFrame.maxY - viewport.maxY,
                           width: viewport.width, height: viewport.height)
        let pixels = local.applying(CGAffineTransform(scaleX: pixelScale, y: pixelScale)).integral
        return pixels.applying(CGAffineTransform(scaleX: 1 / pixelScale, y: 1 / pixelScale))
    }
}

struct ScreenshotScrollCapturedFrame: Sendable {
    let image: CGImage
    let time: TimeInterval
}

/// One producer and one consumer. The wakeup stream carries no images and coalesces
/// notifications. Pending images stay ordered, with a byte budget independent of SCStream.
final class ScreenshotScrollFrameBuffer: Sendable {
    private struct State {
        var pending: [ScreenshotScrollCapturedFrame] = []
        var latest: ScreenshotScrollCapturedFrame?
        var accepting = true
        var paused = false
        var captureFailed = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let signal: AsyncStream<Void>.Continuation
    let updates: AsyncStream<Void>
    private let byteBudget: Int
    private let trace: ScreenshotScrollTrace?

    init(byteBudget: Int = 48 * 1024 * 1024, trace: ScreenshotScrollTrace? = nil) {
        self.byteBudget = byteBudget
        self.trace = trace
        (updates, signal) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func offer(_ frame: ScreenshotScrollCapturedFrame) {
        let omitted = state.withLock { state -> Int? in
            guard state.accepting, !state.paused else { return nil }
            state.latest = frame
            let bytes = max(1, frame.image.bytesPerRow * frame.image.height)
            let capacity = min(8, max(2, byteBudget / bytes))
            let pending = state.pending.count
            state.pending.append(frame)
            if pending == capacity {
                // Keep the earliest bridge and newest viewport. Drop the interior frame
                // with the closest neighbors when the processor falls behind.
                let frames = state.pending
                let drop = (1..<pending).min {
                    frames[$0 + 1].time - frames[$0 - 1].time < frames[$1 + 1].time - frames[$1 - 1].time
                } ?? 1
                state.pending.remove(at: drop)
            }
            signal.yield(())
            return pending == capacity ? 1 : 0
        }
        if let omitted {
            trace?.record(.frameReceived, pixelWidth: frame.image.width, pixelHeight: frame.image.height, droppedFrames: omitted, timestamp: frame.time)
        }
    }

    func pop() -> ScreenshotScrollCapturedFrame? {
        state.withLock { $0.pending.isEmpty ? nil : $0.pending.removeFirst() }
    }

    func restartFromLatest() {
        state.withLock { state in
            guard state.accepting else { return }
            state.pending = state.latest.map { [$0] } ?? []
            if !state.pending.isEmpty { signal.yield(()) }
        }
    }

    func setPaused(_ paused: Bool) {
        state.withLock { state in
            state.paused = paused
            if paused { state.pending.removeAll(); state.latest = nil }
        }
    }

    func finish(discard: Bool = false, failed: Bool = false) {
        state.withLock { state in
            state.accepting = false
            state.captureFailed = state.captureFailed || failed
            state.latest = nil
            if discard { state.pending.removeAll() }
            signal.finish()
        }
    }

    var failed: Bool { state.withLock { $0.captureFailed } }
    var acceptsFrames: Bool { state.withLock { $0.accepting && !$0.paused } }
}

@MainActor protocol ScreenshotScrollFrameSource {
    func start(deliveringTo buffer: ScreenshotScrollFrameBuffer) async throws
    func stop() async
}

@MainActor final class ScreenshotScrollScreenStream: ScreenshotScrollFrameSource {
    static let framesPerSecond: Int32 = 60
    private let region: ScreenshotScrollCaptureRegion
    private let excludedWindows: Set<CGWindowID>
    private var stream: SCStream?
    private var output: Output?

    init(region: ScreenshotScrollCaptureRegion, excludedWindows: Set<CGWindowID>) {
        self.region = region
        self.excludedWindows = excludedWindows
    }

    func start(deliveringTo buffer: ScreenshotScrollFrameBuffer) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw ScreenshotTranslationError.captureFailed
        }
        let windows = content.windows.filter { excludedWindows.contains($0.windowID) }
        let filter: SCContentFilter
        if windows.count == excludedWindows.count {
            filter = SCContentFilter(display: display, excludingWindows: windows)
        } else if let application = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
            // Some macOS releases omit hidden or transparent panels from the list.
            filter = SCContentFilter(display: display, excludingApplications: [application], exceptingWindows: [])
        } else {
            throw ScreenshotTranslationError.captureFailed
        }
        let scale = CGFloat(filter.pointPixelScale)
        guard scale > 0 else { throw ScreenshotTranslationError.captureFailed }
        let source = region.sourceRect(pixelScale: scale)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = source
        configuration.width = Int((source.width * scale).rounded())
        configuration.height = Int((source.height * scale).rounded())
        guard configuration.width > 0, configuration.height > 0 else { throw ScreenshotTranslationError.captureFailed }
        configuration.captureResolution = .best
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.queueDepth = 4
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
        // Frames keep the display's own color space; this covers buffers that arrive without one attached.
        let output = Output(buffer: buffer, width: configuration.width, height: configuration.height,
                            colorSpace: CGDisplayCopyColorSpace(region.displayID))
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "Seven.ScrollCapture", qos: .userInteractive))
        self.output = output
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        guard let stream else { return }
        try? await stream.stopCapture()
        if let output { try? stream.removeStreamOutput(output, type: .screen) }
        self.stream = nil
        output = nil
    }

    private final class Output: NSObject, SCStreamOutput, SCStreamDelegate {
        let buffer: ScreenshotScrollFrameBuffer
        let width: Int
        let height: Int
        let colorSpace: CGColorSpace

        init(buffer: ScreenshotScrollFrameBuffer, width: Int, height: Int, colorSpace: CGColorSpace) {
            self.buffer = buffer
            self.width = width
            self.height = height
            self.colorSpace = colorSpace
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) {
            buffer.finish(failed: true)
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
            let time = ProcessInfo.processInfo.systemUptime
            guard type == .screen, buffer.acceptsFrames, sample.isValid,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: rawStatus) == .complete,
                  let pixels = sample.imageBuffer,
                  CVPixelBufferGetWidth(pixels) == width, CVPixelBufferGetHeight(pixels) == height,
                  CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            // Own the bytes before returning so queued frames never tie up the compositor's surfaces.
            guard let bytes = CVPixelBufferGetBaseAddress(pixels),
                  let data = CFDataCreate(nil, bytes.assumingMemoryBound(to: UInt8.self), stride * height),
                  let provider = CGDataProvider(data: data),
                  case let colorSpace = CVImageBufferGetColorSpace(pixels)?.takeUnretainedValue() ?? self.colorSpace,
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                                      space: colorSpace, bitmapInfo: .init(alpha: .noneSkipFirst, byteOrder: .order32Little),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
            buffer.offer(.init(image: image, time: time))
        }
    }
}
