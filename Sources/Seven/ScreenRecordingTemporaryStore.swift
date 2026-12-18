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

    /// Removes expired delivery exports and any abandoned session workspaces left by an unclean exit.
    nonisolated static func removeStaleFiles(
        from temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        now: Date = Date()
    ) {
        ScreenshotTemporaryDirectory.removeExpired(
            prefix: deliveryPrefix,
            from: temporaryDirectory,
            now: now,
            retentionSeconds: deliveryRetentionSeconds
        )
        // Older builds used bare UUIDs. Give those directories a full retention period.
        ScreenshotTemporaryDirectory.removeExpired(
            prefix: workspacePrefix, from: temporaryDirectory, now: now, retentionSeconds: deliveryRetentionSeconds
        )
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: Array(keys)) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(workspacePrefix) {
            let parts = entry.lastPathComponent.dropFirst(workspacePrefix.count).split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, UUID(uuidString: String(parts[1])) != nil,
                  let props = try? entry.resourceValues(forKeys: keys), props.isSymbolicLink != true, props.isDirectory == true,
                  let modified = props.contentModificationDate, modified <= now,
                  Darwin.kill(pid, 0) == -1, errno == ESRCH else { continue }
            try? files.removeItem(at: entry)
        }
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
