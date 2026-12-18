import Foundation
import Darwin

/// Manages temporary workspaces for active recording sessions and 24-hour staged files for clipboard/drag delivery.
enum ScreenRecordingTemporaryStore {
    nonisolated static let workspacePrefix = "Seven-ScreenRecording-"
    nonisolated static let deliveryPrefix = "Seven-ScreenRecordingExport-"
    nonisolated static let deliveryRetentionSeconds: TimeInterval = 24 * 60 * 60

    nonisolated static func makeSessionDirectory(
        in temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let name = workspacePrefix + String(ProcessInfo.processInfo.processIdentifier) + "-" + UUID().uuidString
        let directory = temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    /// Materializes an independent copy or hard link so external receivers (clipboard/drag) can read it after preview closes.
    nonisolated static func stageForDelivery(
        source: URL,
        filename: String,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> ScreenRecordingStagedFile {
        let directory = temporaryDirectory.appending(path: deliveryPrefix + UUID().uuidString, directoryHint: .isDirectory)
        let destination = directory.appending(path: filename)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            do {
                try files.linkItem(at: source, to: destination)
            } catch {
                try files.copyItem(at: source, to: destination)
            }
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
        return ScreenRecordingStagedFile(directory: directory, fileURL: destination)
    }

    /// Legacy bare UUIDs get the full retention window. Never expire a live process's session.
    nonisolated static func workspaceRetention(for name: String) -> TimeInterval? {
        let suffix = name.dropFirst(workspacePrefix.count)
        if UUID(uuidString: String(suffix)) != nil { return deliveryRetentionSeconds }
        let parts = suffix.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, UUID(uuidString: String(parts[1])) != nil,
              Darwin.kill(pid, 0) == -1, errno == ESRCH else { return nil }
        return 0
    }
}

/// Owns one staged delivery folder; deleting happens either on cancel or after the 24-hour receiver window.
final class ScreenRecordingStagedFile: @unchecked Sendable {
    let directory: URL
    let fileURL: URL
    private var retained = false

    init(directory: URL, fileURL: URL) {
        self.directory = directory
        self.fileURL = fileURL
    }

    deinit {
        if !retained {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func retainForReceiver() {
        guard !retained else { return }
        retained = true
        let directory = self.directory
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.fileSystemPath)
        Task.detached(priority: .utility) {
            do {
                try await Task.sleep(for: .seconds(ScreenRecordingTemporaryStore.deliveryRetentionSeconds))
                try FileManager.default.removeItem(at: directory)
            } catch {
                // Startup cleanup also removes leftovers if the app exits before the timer elapses.
            }
        }
    }

    func cancel() {
        try? FileManager.default.removeItem(at: directory)
    }
}
