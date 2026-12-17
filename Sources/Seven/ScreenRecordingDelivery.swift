import AppKit
import Foundation
import UniformTypeIdentifiers

/// Writes exported recordings to the pasteboard, staged drag/share files, or user-chosen save destinations.
@MainActor
enum ScreenRecordingDelivery {
    /// Copies the exported MP4/GIF via a 24-hour staged file URL so external apps can paste it after preview closes.
    static func copyToPasteboard(
        artifact: ScreenRecordingExportArtifact,
        pasteboard: NSPasteboard = .general
    ) throws -> (lease: Int, staged: ScreenRecordingStagedFile) {
        let filename = ScreenRecordingFormatting.defaultFilename(format: artifact.format)
        let staged = try ScreenRecordingTemporaryStore.stageForDelivery(source: artifact.url, filename: filename)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([staged.fileURL as NSURL]) else {
            staged.cancel()
            throw ScreenRecordingError.exportFailed
        }
        staged.retainForReceiver()
        return (pasteboard.changeCount, staged)
    }

    /// Resolves the save destination non-blockingly and writes off the main actor so the save panel never deadlocks the UI.
    static func save(
        artifact: ScreenRecordingExportArtifact,
        preferences: ScreenshotSavePreferences = ScreenshotSavePreferences(defaults: .standard),
        presentingWindow: NSWindow? = nil,
        completed: @escaping @MainActor (Result<URL?, Error>) -> Void
    ) {
        let filename = ScreenRecordingFormatting.defaultFilename(format: artifact.format)
        let sourceURL = artifact.url

        if let directory = preferences.directory {
            ScreenshotSaveQueue.run({
                let destination = uniqueFileURL(in: directory, filename: filename)
                try copyArtifact(from: sourceURL, to: destination, overwrite: false)
                return destination as URL?
            }, completion: completed)
            return
        }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [artifact.format == .gif ? .gif : .mpeg4Movie]
        panel.level = NSWindow.Level(rawValue: (presentingWindow?.level.rawValue ?? 0) + 2)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let destination = panel.url else {
                    completed(.success(nil))
                    return
                }
                ScreenshotSaveQueue.run({
                    try copyArtifact(from: sourceURL, to: destination, overwrite: true)
                    return destination as URL?
                }, completion: completed)
            }
        }
    }

    nonisolated static func uniqueFileURL(in directory: URL, filename: String) -> URL {
        let files = FileManager.default
        let candidate = directory.appending(path: filename)
        if !files.fileExists(atPath: candidate.fileSystemPath) { return candidate }
        let ext = candidate.pathExtension
        let stem = candidate.deletingPathExtension().lastPathComponent
        for index in 2...999 {
            let numbered = directory.appending(path: "\(stem)-\(index).\(ext)")
            if !files.fileExists(atPath: numbered.fileSystemPath) { return numbered }
        }
        return directory.appending(path: "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)")
    }

    nonisolated private static func copyArtifact(from source: URL, to destination: URL, overwrite: Bool) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if overwrite, files.fileExists(atPath: destination.fileSystemPath) {
            try files.removeItem(at: destination)
        }
        try files.copyItem(at: source, to: destination)
    }

    static var completionSoundURL: URL? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.url(forResource: "RecordingComplete", withExtension: "wav")
    }

    private static let completionSound = completionSoundURL.map(CaptureSoundPlayer.init(url:))

    static func playCompletionSoundIfEnabled(defaults: UserDefaults = .standard) {
        if ScreenshotCapturePreferences(defaults: defaults).completionSound {
            completionSound?.play()
        }
    }
}

/// Presents the native macOS Share menu (AirDrop, Messages, Mail, etc.) for a staged MP4/GIF file.
@MainActor
final class ScreenRecordingShareSession: NSObject, NSSharingServicePickerDelegate {
    private let staged: ScreenRecordingStagedFile
    private let onChosen: () -> Void
    private let onDismissed: () -> Void
    private var keepAlive: ScreenRecordingShareSession?

    init(artifact: ScreenRecordingExportArtifact, onChosen: @escaping () -> Void, onDismissed: @escaping () -> Void) throws {
        let filename = ScreenRecordingFormatting.defaultFilename(format: artifact.format)
        self.staged = try ScreenRecordingTemporaryStore.stageForDelivery(source: artifact.url, filename: filename)
        self.onChosen = onChosen
        self.onDismissed = onDismissed
        super.init()
    }

    func show(relativeTo anchorView: NSView) {
        keepAlive = self
        let picker = NSSharingServicePicker(items: [staged.fileURL])
        picker.delegate = self
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        let choseService = service != nil
        MainActor.assumeIsolated {
            defer { keepAlive = nil }
            if choseService {
                staged.retainForReceiver()
                onChosen()
            } else {
                staged.cancel()
                onDismissed()
            }
        }
    }
}
