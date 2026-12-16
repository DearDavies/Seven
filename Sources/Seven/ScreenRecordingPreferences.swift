import Foundation

enum ScreenRecordingExportFormat: String, CaseIterable, Identifiable, Sendable {
    case mp4
    case gif

    var id: Self { self }

    var fileExtension: String { rawValue }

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
        totalSeconds > 0 && (start > 0.02 || (totalSeconds - end) > 0.02)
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

/// Persistent screen recording preferences. Microphone state is intentionally excluded and defaults off per session.
struct ScreenRecordingPreferences {
    static let countdownKey = "screenRecording.countdown.v1"
    static let lastFormatKey = "screenRecording.lastFormat.v1"
    static let gifQualityKey = "screenRecording.gifQuality.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var countdownEnabled: Bool {
        get { defaults.bool(forKey: Self.countdownKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.countdownKey) }
    }

    var lastNonAudioFormat: ScreenRecordingExportFormat {
        get {
            defaults.string(forKey: Self.lastFormatKey).flatMap(ScreenRecordingExportFormat.init(rawValue:)) ?? .mp4
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.lastFormatKey)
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

    /// Recorded clips with microphone audio always default to MP4 so narration is preserved; silent clips reuse the last choice.
    func defaultExportFormat(hasAudio: Bool) -> ScreenRecordingExportFormat {
        hasAudio ? .mp4 : lastNonAudioFormat
    }

    func rememberFormatIfSilent(_ format: ScreenRecordingExportFormat, hasAudio: Bool) {
        guard !hasAudio else { return }
        lastNonAudioFormat = format
    }
}

/// Pure session state transitions used by the recording controller and unit tests.
enum ScreenRecordingPhase: Equatable, Sendable {
    case ready
    case countdown(remaining: Int)
    case recording(microphoneEnabled: Bool)
    case finishing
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

    static func preciseClockText(seconds: Double) -> String {
        let clamped = max(0, seconds)
        let minutes = Int(clamped) / 60
        let remainder = clamped - Double(minutes * 60)
        return String(format: "%02d:%04.1f", minutes, remainder)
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
