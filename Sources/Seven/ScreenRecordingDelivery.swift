import AppKit
import Foundation
import UniformTypeIdentifiers

/// Writes exported recordings to the pasteboard, staged drag files, or user-chosen save destinations.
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

    /// Saves the exported recording following Seven's screenshot save location preference (fixed folder or save panel).
    static func save(
        artifact: ScreenRecordingExportArtifact,
        preferences: ScreenshotSavePreferences = ScreenshotSavePreferences(defaults: .standard),
        presentingWindow: NSWindow? = nil
    ) throws -> URL? {
        let filename = ScreenRecordingFormatting.defaultFilename(format: artifact.format)
        if let directory = preferences.directory {
            let destination = uniqueFileURL(in: directory, filename: filename)
            try copyArtifact(from: artifact.url, to: destination)
            return destination
        }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [artifact.format == .gif ? .gif : .mpeg4Movie]
        if let presentingWindow {
            panel.level = NSWindow.Level(rawValue: presentingWindow.level.rawValue + 1)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destination = panel.url else { return nil }
        if FileManager.default.fileExists(atPath: destination.fileSystemPath) {
            try FileManager.default.removeItem(at: destination)
        }
        try copyArtifact(from: artifact.url, to: destination)
        return destination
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

    private static func copyArtifact(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: source, to: destination)
    }

    static func playCompletionSoundIfEnabled(defaults: UserDefaults = .standard) {
        if ScreenshotCapturePreferences(defaults: defaults).completionSound {
            ScreenshotCompletionSound.play()
        }
    }
}
