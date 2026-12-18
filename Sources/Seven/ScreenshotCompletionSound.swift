import AVFoundation

/// Plays the system screenshot sound directly without bundling system audio assets; still gated by the user's completion-sound preference.
/// Starting audio output can block for tens of milliseconds, so playback runs on its own queue and never delays dismissing the capture interface.
enum ScreenshotCompletionSound {
    static let fileURL=URL(filePath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", directoryHint: .checkFileSystem)
    private static let player = CaptureSoundPlayer(url: fileURL)
    static func play() { player.play() }
}

/// Audio state is confined to the playback queue, shared by screenshot and recording feedback.
final class CaptureSoundPlayer: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "com.crissun.seven.capture-sound", qos: .userInitiated)
    private let url: URL
    private var player: AVAudioPlayer?

    init(url: URL) { self.url = url }

    func play() {
        Self.queue.async { [self] in
            if player == nil {
                player = try? AVAudioPlayer(contentsOf: url)
                player?.prepareToPlay()
            }
            guard let player, !player.isPlaying else { return }
            player.play()
        }
    }
}
