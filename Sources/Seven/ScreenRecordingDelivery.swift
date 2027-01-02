import AppKit
import Foundation
import UniformTypeIdentifiers

/// A recording that reached the user, named by a file that outlives the window: the 24-hour staged copy
/// behind a clipboard copy, or the file a save wrote.
struct ScreenRecordingDelivered: Sendable {
    let recording: ScreenshotShelfStore.Recording
    let savedFile: URL?

    init(_ artifact: ScreenRecordingExportArtifact, file: URL, savedFile: URL?) {
        recording = .init(file: file, format: artifact.format, seconds: artifact.request.trim.length,
                          pixelSize: artifact.pixelSize)
        self.savedFile = savedFile
    }
}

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
        pasteboard.clearForOwnWrite()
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
        preferences: ScreenshotSavePreferences = .recording(in: .standard),
        presentingWindow: NSWindow? = nil,
        completed: @escaping @MainActor (Result<URL?, Error>) -> Void
    ) {
        let filename = ScreenRecordingFormatting.defaultFilename(format: artifact.format)
        // Pin the source before either the save queue or a panel can outlive the preview.
        let staged: ScreenRecordingStagedFile
        do {
            staged = try ScreenRecordingTemporaryStore.stageForDelivery(source: artifact.url, filename: filename)
        } catch {
            completed(.failure(error))
            return
        }
        func enqueue(_ destination: ScreenshotSaveDestination) {
            ScreenshotSaveQueue.run({
                defer { staged.cancel() }
                return try place(staged.fileURL, at: destination, filename: filename) as URL?
            }, completion: completed)
        }
        if let directory = preferences.directory {
            enqueue(.folder(directory))
            return
        }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [artifact.format == .gif ? .gif : .mpeg4Movie]
        panel.level = NSWindow.Level(rawValue: (presentingWindow?.level.rawValue ?? 0) + 2)
        AppAlert.raiseAboveOwnOverlays(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let destination = panel.url else {
                    completed(.success(nil))
                    return
                }
                enqueue(.file(destination))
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

    nonisolated static func place(_ source: URL, at destination: ScreenshotSaveDestination, filename: String) throws -> URL {
        let directory: URL
        switch destination {
        case .folder(let folder): directory = folder
        case .file(let file): directory = file.deletingLastPathComponent()
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Preserve the recording naming scheme. Exclusive placement also covers a race after this check.
        let name = uniqueFileURL(in: directory, filename: filename).lastPathComponent
        return try ScreenshotSaveFile.place(destination, name: name) { staging in
            try FileManager.default.copyItem(at: source, to: staging)
        }
    }

    static func completionSoundURL(
        isReadable: (String) -> Bool = FileManager.default.isReadableFile(atPath:)
    ) -> URL? {
        // The voice banking resource may be absent on other macOS versions.
        let paths = [
            "/System/Library/PrivateFrameworks/TextToSpeechVoiceBankingSupport.framework/Resources/recordingDidFinish.wav",
            "/System/Library/Sounds/Glass.aiff"
        ]
        return paths.first(where: isReadable).map { URL(filePath: $0, directoryHint: .notDirectory) }
    }

    private static let completionSound = completionSoundURL().map(CaptureSoundPlayer.init(url:))

    static func playCompletionSoundIfEnabled(defaults: UserDefaults = .standard) {
        if RecordingOutputPreferences.soundEnabled(in: defaults) {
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
