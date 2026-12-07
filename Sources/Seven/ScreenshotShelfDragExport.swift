import AppKit
import UniformTypeIdentifiers
import os

/// The drag and its destination own a snapshot independently of the history record.
final class ScreenshotShelfDragExport: NSObject, NSFilePromiseProviderDelegate, Sendable {
    private let directory: URL
    private let filename: String
    private let available = OSAllocatedUnfairLock(initialState: true)
    private static let transferQueue = OperationQueue()

    var stagedFile: URL { directory.appending(path: filename) }

    init(source: URL, filename: String, temporaryDirectory: URL) throws {
        self.filename = filename
        directory = temporaryDirectory.appending(path: "Seven-ShelfDrag-\(UUID())", directoryHint: .isDirectory)
        super.init()
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try files.copyItem(at: source, to: stagedFile)
        } catch {
            cancel()
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    @MainActor func promise() -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: self)
        // AppKit retains userInfo while the destination owns the promise. Its delegate reference is weak.
        provider.userInfo = self
        return provider
    }

    func deliver(to url: URL) throws {
        try available.withLock { available in
            guard available else { throw CocoaError(.fileNoSuchFile) }
            defer {
                available = false
                try? FileManager.default.removeItem(at: directory)
            }
            try FileManager.default.copyItem(at: stagedFile, to: url)
        }
    }

    func cancel() {
        available.withLock { available in
            guard available else { return }
            available = false
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        filename
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.transferQueue }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                        completionHandler: @escaping (Error?) -> Void) {
        do {
            try deliver(to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
