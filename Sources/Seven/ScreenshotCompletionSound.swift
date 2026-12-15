import AVFoundation

/// Plays the system screenshot sound directly without bundling system audio assets; still gated by the user's completion-sound preference.
/// Starting audio output can block for tens of milliseconds, so playback runs on its own queue and never delays dismissing the capture interface.
enum ScreenshotCompletionSound {
    static let fileURL=URL(filePath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", directoryHint: .checkFileSystem)
    private static let queue = DispatchQueue(label: "com.crissun.seven.screenshot-sound", qos: .userInitiated)
    private static let player = Player(url: fileURL)

    static func play() { queue.async { player.play() } }

    /// Confined to `queue`; a sound that is still playing is not restarted, matching `NSSound.play()`.
    private final class Player: @unchecked Sendable {
        private let url: URL
        private var player: AVAudioPlayer?

        init(url: URL) { self.url = url }

        func play() {
            if player == nil {
                player = try? AVAudioPlayer(contentsOf: url)
                player?.prepareToPlay()
            }
            guard let player, !player.isPlaying else { return }
            player.play()
        }
    }
}
