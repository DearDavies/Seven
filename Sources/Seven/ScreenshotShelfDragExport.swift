import AppKit
import Darwin

/// A materialized copy for destinations that read a dropped file by URL; a text or link also goes over as itself. Files
/// the user copied in Finder go over as themselves, with nothing staged.
@MainActor
final class ScreenshotShelfDragExport {
    nonisolated static let prefix = "Seven-ShelfDrag-"
    nonisolated static let retentionSeconds: TimeInterval = 24 * 60 * 60
    /// Nil for the user's own files, which are never copied or removed.
    private let directory: URL?
    private var retained = false

    /// The first of `files`.
    var stagedFile: URL { files[0] }
    let files: [URL]

    let text: String?
    private let isLink: Bool

    /// Hands over files where they are; throws when there are none.
    init(references: [URL]) throws {
        guard !references.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        files = references
        directory = nil
        text = nil
        isLink = false
    }

    init(source: URL, filename: String, text: String? = nil, isLink: Bool = false, temporaryDirectory: URL) throws {
        self.text = text
        self.isLink = isLink
        let directory = temporaryDirectory.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        self.directory = directory
        let stagedFile = directory.appending(path: filename)
        files = [stagedFile]
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try manager.copyItem(at: source, to: stagedFile)
            try ScreenshotShelfStore.removeRecord(from: stagedFile)
        } catch {
            cancel()
            throw error
        }
    }

    deinit {
        if !retained, let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func pasteboardWriter() -> NSURL { stagedFile as NSURL }

    /// One per file.
    var pasteboardWriters: [NSPasteboardWriting] { files.map { $0 as NSURL } }

    /// What a drag carries, one item per file: a text or link as such, so it drops into documents, and anything else as its file.
    var dragWriters: [NSPasteboardWriting] {
        guard let text else { return pasteboardWriters }
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if isLink { item.setString(text, forType: .URL) }
        return [item]
    }

    var shareItems: [Any] {
        guard let text else { return files }
        if isLink, let url = URL(string: text) { return [url] }
        return [text]
    }

    func retainForReceiver() {
        guard !retained, let directory else { return }
        retained = true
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

    func cancel() { if let directory { try? FileManager.default.removeItem(at: directory) } }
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
