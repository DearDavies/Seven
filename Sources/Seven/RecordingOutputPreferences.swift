import Foundation

enum RecordingOutputPreferences {
    static let locationKey = "recording.saveLocation.v1"
    static let folderKey = "recording.saveFolder.v1"
    static let soundKey = "recording.completionSound.v1"

    static func soundEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: soundKey) as? Bool ?? true
    }

    /// Snapshot the old shared preferences before either settings pane can edit them.
    static func migrate(in defaults: UserDefaults) {
        let marker = "capture.separatePreferences.v1"
        guard !defaults.bool(forKey: marker) else { return }
        let copies = [
            (ScreenshotSavePreferences.locationKey, locationKey),
            (ScreenshotSavePreferences.folderKey, folderKey),
            (ScreenshotCapturePreferences.completionSoundKey, soundKey)
        ]
        for (source, target) in copies where defaults.object(forKey: target) == nil {
            if let value = defaults.object(forKey: source) { defaults.set(value, forKey: target) }
        }
        defaults.set(true, forKey: marker)
    }
}
