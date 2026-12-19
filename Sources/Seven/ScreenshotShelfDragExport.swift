import AppKit
import Darwin

/// A materialized PNG for destinations that read a dropped file by URL.
@MainActor
final class ScreenshotShelfDragExport {
    nonisolated static let prefix = "Seven-ShelfDrag-"
    nonisolated static let retentionSeconds: TimeInterval = 24 * 60 * 60
    private let directory: URL
    private var retained = false

    let stagedFile: URL

    init(source: URL, filename: String, temporaryDirectory: URL) throws {
        directory = temporaryDirectory.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        stagedFile = directory.appending(path: filename)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try files.copyItem(at: source, to: stagedFile)
            try ScreenshotShelfStore.removeRecord(from: stagedFile)
        } catch {
            cancel()
            throw error
        }
    }

    deinit {
        if !retained { try? FileManager.default.removeItem(at: directory) }
    }

    func pasteboardWriter() -> NSURL { stagedFile as NSURL }

    func retainForReceiver() {
        guard !retained else { return }
        retained = true
        let directory = self.directory
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.fileSystemPath)
        Task.detached(priority: .utility) {
            do {
                try await Task.sleep(for: .seconds(Self.retentionSeconds))
                try FileManager.default.removeItem(at: directory)
            } catch {
                // Startup cleanup also covers interrupted cleanup tasks.
            }
        }
    }

    func cancel() { try? FileManager.default.removeItem(at: directory) }
}

/// Walk the shared temporary directory once. Do not build URLs or fetch metadata
/// for other applications' files, even when the directory contains thousands of entries.
enum ScreenshotTemporaryDirectory {
    static func removeExpired(from root: URL = FileManager.default.temporaryDirectory, now: Date) {
        guard let directory = opendir(root.fileSystemPath) else { return }
        defer { closedir(directory) }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        while let entry = readdir(directory) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes -> String? in
                let name = bytes.prefix(length)
                guard name.starts(with: "Seven-".utf8) else { return nil }
                return String(bytes: name, encoding: .utf8)
            }
            guard let name, let age = retention(for: name) else { continue }
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard let values = try? folder.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink != true, let modified = values.contentModificationDate,
                  modified <= now.addingTimeInterval(-age) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static func retention(for name: String) -> TimeInterval? {
        if name.hasPrefix(ScreenRecordingTemporaryStore.workspacePrefix) {
            return ScreenRecordingTemporaryStore.workspaceRetention(for: name)
        }
        for (prefix, age) in [
            (ScreenshotShelfDragExport.prefix, ScreenshotShelfDragExport.retentionSeconds),
            (ScreenshotSharingSession.prefix, ScreenshotSharingSession.defaultRetentionSeconds),
            (ScreenRecordingTemporaryStore.deliveryPrefix, ScreenRecordingTemporaryStore.deliveryRetentionSeconds)
        ] where name.hasPrefix(prefix) {
            return UUID(uuidString: String(name.dropFirst(prefix.count))) == nil ? nil : age
        }
        return nil
    }
}
