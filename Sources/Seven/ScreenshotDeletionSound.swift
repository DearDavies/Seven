import AudioToolbox
import Foundation

/// The sound the Dock makes when something is dropped on the Trash, read from the system rather than bundled.
/// Played as an interface sound, so it follows the alert volume and "Play user interface sound effects" in System Settings.
@MainActor
enum ScreenshotDeletionSound {
    private static let sound: SystemSoundID? = {
        let url = URL(filePath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif",
                      directoryHint: .notDirectory)
        var id: SystemSoundID = 0
        return AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError ? id : nil
    }()

    static func play() {
        if let sound { AudioServicesPlaySystemSound(sound) }
    }
}
