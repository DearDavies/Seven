import AVFoundation
import Foundation

enum ScreenRecordingExportFormat: String, CaseIterable, Identifiable, Sendable {
    case mp4
    case gif

    var id: Self { self }

    var fileExtension: String { rawValue }

    var recordingLimit: TimeInterval? {
        switch self {
        case .gif: 60
        case .mp4: nil
        }
    }

    static let warningInterval: TimeInterval = 10

    func remainingWarningSeconds(at elapsed: TimeInterval) -> Int? {
        guard let recordingLimit else { return nil }
        let remaining = recordingLimit - elapsed
        guard remaining > 0, remaining <= Self.warningInterval else { return nil }
        return Int(ceil(remaining))
    }

    var title: String {
        switch self {
        case .mp4: "MP4"
        case .gif: "GIF"
        }
    }
}

enum ScreenRecordingGIFQuality: String, CaseIterable, Identifiable, Sendable {
    case light
    case standard
    case high

    var id: Self { self }

    var maxLongSidePixels: Int {
        switch self {
        case .light: 720
        case .standard: 1080
        case .high: 1440
        }
    }

    var framesPerSecond: Double {
        switch self {
        case .light: 10
        case .standard: 15
        case .high: 20
        }
    }

    var title: String {
        switch self {
        case .light: L10n.text("screenRecording.gifQuality.light")
        case .standard: L10n.text("screenRecording.gifQuality.standard")
        case .high: L10n.text("screenRecording.gifQuality.high")
        }
    }

    /// Fits the source pixel size within the tier's long-side cap without upscaling.
    func outputPixelSize(for source: CGSize) -> CGSize {
        let width = max(2, source.width)
        let height = max(2, source.height)
        let longSide = max(width, height)
        let cap = CGFloat(maxLongSidePixels)
        let scale = longSide > cap ? cap / longSide : 1
        let scaledWidth = max(2, Int((width * scale).rounded()))
        let scaledHeight = max(2, Int((height * scale).rounded()))
        return CGSize(width: scaledWidth, height: scaledHeight)
    }
}

enum ScreenRecordingMP4Quality: String, CaseIterable, Identifiable, Sendable {
    case light
    case standard
    case high

    var id: Self { self }

    /// Maximum long side in pixels; nil preserves the native recorded pixels.
    var maxLongSidePixels: Int? {
        switch self {
        case .light: 1280
        case .standard: 1920
        case .high: nil
        }
    }

    var bitsPerPixelFactor: Double {
        switch self {
        case .light: 0.06
        case .standard: 0.11
        case .high: 0.18
        }
    }

    var title: String {
        switch self {
        case .light: L10n.text("screenRecording.mp4Quality.light")
        case .standard: L10n.text("screenRecording.mp4Quality.standard")
        case .high: L10n.text("screenRecording.mp4Quality.high")
        }
    }

    /// Fits the source pixel size within the tier's cap and rounds down to even dimensions for H.264.
    func outputPixelSize(for source: CGSize) -> (width: Int, height: Int) {
        let srcW = max(2, source.width)
        let srcH = max(2, source.height)
        let scale: CGFloat
        if let cap = maxLongSidePixels, max(srcW, srcH) > CGFloat(cap) {
            scale = CGFloat(cap) / max(srcW, srcH)
        } else {
            scale = 1
        }
        let rawW = Int((srcW * scale).rounded())
        let rawH = Int((srcH * scale).rounded())
        let evenW = max(2, rawW - (rawW % 2))
        let evenH = max(2, rawH - (rawH % 2))
        return (evenW, evenH)
    }
}

/// The recording owns this snapshot even if Settings changes during capture or preview.
struct ScreenRecordingQuality: Equatable, Sendable {
    var mp4: ScreenRecordingMP4Quality = .standard
    var gif: ScreenRecordingGIFQuality = .standard

    func title(for format: ScreenRecordingExportFormat) -> String {
        format == .gif ? gif.title : mp4.title
    }
}

enum ScreenRecordingFrameRate: Int, CaseIterable, Identifiable, Sendable {
    case fps15 = 15
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }

    var title: String { "\(rawValue) fps" }
}

enum ScreenRecordingCountdownDuration: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case three = 3
    case six = 6
    case nine = 9

    var id: Int { rawValue }

    var seconds: Int { rawValue }

    var title: String {
        switch self {
        case .off: L10n.text("screenRecording.countdown.off")
        case .three, .six, .nine: L10n.format("screenRecording.countdown.seconds", Int64(rawValue))
        }
    }
}

struct ScreenRecordingMicrophoneDevice: Equatable, Identifiable, Sendable {
    let id: String
    let name: String

    static let systemDefaultID = ""

    static func availableDevices() -> [Self] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.map { Self(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func resolveDevice(preferredID: String) -> AVCaptureDevice? {
        if !preferredID.isEmpty, let matched = AVCaptureDevice(uniqueID: preferredID), !matched.isSuspended {
            return matched
        }
        return AVCaptureDevice.default(for: .audio)
    }
}

/// Non-destructive head/tail trim bounds in seconds within a recorded clip.
struct ScreenRecordingTrimRange: Equatable, Sendable {
    static let minimumClipSeconds: Double = 0.25

    let start: Double
    let end: Double
    let totalSeconds: Double

    init(start: Double, end: Double, totalSeconds: Double) {
        let clampedTotal = max(0, totalSeconds)
        let minimumSpan = min(Self.minimumClipSeconds, clampedTotal)
        let clampedStart = min(max(0, start), max(0, clampedTotal - minimumSpan))
        let clampedEnd = min(max(clampedStart + minimumSpan, end), clampedTotal)
        self.start = clampedStart
        self.end = clampedEnd
        self.totalSeconds = clampedTotal
    }

    static func full(seconds: Double) -> Self {
        Self(start: 0, end: max(0, seconds), totalSeconds: max(0, seconds))
    }

    var length: Double { max(0, end - start) }

    var isTrimmed: Bool {
        totalSeconds > 0 && (start > 0 || end < totalSeconds)
    }

    func updatingStart(_ candidate: Double) -> Self {
        let minimumSpan = min(Self.minimumClipSeconds, totalSeconds)
        let clamped = min(max(0, candidate), max(0, end - minimumSpan))
        return Self(start: clamped, end: end, totalSeconds: totalSeconds)
    }

    func updatingEnd(_ candidate: Double) -> Self {
        let minimumSpan = min(Self.minimumClipSeconds, totalSeconds)
        let clamped = max(min(totalSeconds, candidate), min(totalSeconds, start + minimumSpan))
        return Self(start: start, end: clamped, totalSeconds: totalSeconds)
    }
}

/// Persistent screen recording preferences. Per-session audio toggles (mic/system) default off each time.
struct ScreenRecordingPreferences {
    static let countdownKey = "screenRecording.countdown.v1"
    static let countdownSecondsKey = "screenRecording.countdownSeconds.v1"
    static let selectedFormatKey = "screenRecording.lastFormat.v1"
    static let gifQualityKey = "screenRecording.gifQuality.v1"
    static let mp4QualityKey = "screenRecording.mp4Quality.v1"
    static let frameRateKey = "screenRecording.frameRate.v1"
    static let microphoneDeviceIDKey = "screenRecording.microphoneDeviceID.v1"
    static let showsCursorKey = "screenRecording.showsCursor.v1"
    static let showsClickRippleKey = "screenRecording.showsClickRipple.v1"
    static let showsKeystrokesKey = "screenRecording.showsKeystrokes.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var countdownDuration: ScreenRecordingCountdownDuration {
        get {
            if defaults.object(forKey: Self.countdownSecondsKey) != nil {
                return ScreenRecordingCountdownDuration(rawValue: defaults.integer(forKey: Self.countdownSecondsKey)) ?? .off
            }
            return defaults.bool(forKey: Self.countdownKey) ? .three : .off
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.countdownSecondsKey)
            defaults.set(newValue != .off, forKey: Self.countdownKey)
        }
    }

    var countdownEnabled: Bool {
        get { countdownDuration != .off }
        nonmutating set { countdownDuration = newValue ? .three : .off }
    }

    var selectedFormat: ScreenRecordingExportFormat {
        get {
            defaults.string(forKey: Self.selectedFormatKey).flatMap(ScreenRecordingExportFormat.init(rawValue:)) ?? .mp4
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.selectedFormatKey)
        }
    }

    var gifQuality: ScreenRecordingGIFQuality {
        get {
            defaults.string(forKey: Self.gifQualityKey).flatMap(ScreenRecordingGIFQuality.init(rawValue:)) ?? .standard
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.gifQualityKey)
        }
    }

    var mp4Quality: ScreenRecordingMP4Quality {
        get {
            defaults.string(forKey: Self.mp4QualityKey).flatMap(ScreenRecordingMP4Quality.init(rawValue:)) ?? .standard
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.mp4QualityKey)
        }
    }

    var recordingQuality: ScreenRecordingQuality {
        ScreenRecordingQuality(mp4: mp4Quality, gif: gifQuality)
    }

    func captureFramesPerSecond(for format: ScreenRecordingExportFormat) -> Int32 {
        switch format {
        case .mp4: Int32(frameRate.rawValue)
        case .gif: Int32(gifQuality.framesPerSecond)
        }
    }

    var frameRate: ScreenRecordingFrameRate {
        get {
            let stored = defaults.integer(forKey: Self.frameRateKey)
            return ScreenRecordingFrameRate(rawValue: stored) ?? .fps30
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.frameRateKey)
        }
    }

    var microphoneDeviceID: String {
        get { defaults.string(forKey: Self.microphoneDeviceIDKey) ?? ScreenRecordingMicrophoneDevice.systemDefaultID }
        nonmutating set { defaults.set(newValue, forKey: Self.microphoneDeviceIDKey) }
    }

    var showsCursor: Bool {
        get { defaults.object(forKey: Self.showsCursorKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.showsCursorKey) }
    }

    var showsClickRipple: Bool {
        get { defaults.object(forKey: Self.showsClickRippleKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.showsClickRippleKey) }
    }

    var showsKeystrokes: Bool {
        get { defaults.bool(forKey: Self.showsKeystrokesKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.showsKeystrokesKey) }
    }
}

/// Pure session state transitions used by the recording controller and unit tests.
enum ScreenRecordingPhase: Equatable, Sendable {
    case ready
    case countdown(remaining: Int)
    case recording(microphoneEnabled: Bool, systemAudioEnabled: Bool, paused: Bool)
    case finishing

    var isRecordingActive: Bool {
        if case .recording = self { return true }
        return false
    }

    var isPaused: Bool {
        if case .recording(_, _, let paused) = self { return paused }
        return false
    }
}

enum ScreenRecordingFormatting {
    static func clockText(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%02d:%02d", minutes, remainder)
    }

    static func previewDurationText(seconds: Double) -> String {
        if seconds > 0 && seconds < 1 { return L10n.text("screenRecording.underOneSecond") }
        return clockText(seconds: seconds.rounded())
    }

    static func byteSizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }

    static func defaultFilename(format: ScreenRecordingExportFormat, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "Seven-Recording-\(formatter.string(from: date)).\(format.fileExtension)"
    }
}
