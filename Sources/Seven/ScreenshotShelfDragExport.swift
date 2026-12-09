import AppKit

/// A materialized PNG for destinations that read a dropped file by URL.
@MainActor
final class ScreenshotShelfDragExport {
    nonisolated private static let prefix = "Seven-ShelfDrag-"
    nonisolated private static let retentionSeconds: TimeInterval = 24 * 60 * 60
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

    nonisolated static func removeExpired(
        from temporaryDirectory: URL = FileManager.default.temporaryDirectory, now: Date = Date()
    ) {
        ScreenshotTemporaryDirectory.removeExpired(
            prefix: prefix, from: temporaryDirectory, now: now, retentionSeconds: retentionSeconds
        )
    }
}

enum ScreenshotTemporaryDirectory {
    nonisolated static func removeExpired(
        prefix: String,
        from temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        now: Date = Date(),
        retentionSeconds: TimeInterval
    ) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let folders = try? files.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: Array(keys))
        else { return }
        let cutoff = now.addingTimeInterval(-retentionSeconds)
        for folder in folders {
            let name = folder.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let values = try? folder.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink != true, let modified = values.contentModificationDate,
                  modified <= cutoff else { continue }
            try? files.removeItem(at: folder)
        }
    }
}
