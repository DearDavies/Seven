import AppKit

enum ScreenshotPNGFile {
    static func withTemporaryFile<T>(_ use: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Seven-PNG-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        return try use(folder.appending(path: "Image.png"))
    }
}

/// Owns only the immutable rendering snapshot. A copied image outlives its editor until fulfilled or replaced.
@MainActor final class ScreenshotPasteboard: NSObject, NSPasteboardItemDataProvider {
    private static var owners: [NSPasteboard.Name: ScreenshotPasteboard] = [:]
    private var source: ScreenshotBandImage?
    private var changeCount = 0

    private init(_ source: ScreenshotBandImage) { self.source = source }

    static func copy(_ image: NSImage, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let source = ScreenshotBandImage.rasterSource(image) else {
            pasteboard.clearContents()
            return pasteboard.writeObjects([image])
        }
        let provider = ScreenshotPasteboard(source)
        let item = NSPasteboardItem()
        guard item.setDataProvider(provider, forTypes: [.png]) else { return false }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return false }
        provider.changeCount = pasteboard.changeCount
        owners[pasteboard.name] = provider
        return true
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .png, let ownership = pasteboard?.changeCount else { return }
        let bytes = onMain {
            guard self.changeCount == ownership else { return nil as Data? }
            return self.encode()
        }
        guard let bytes, pasteboard?.changeCount == ownership, item.setData(bytes, forType: .png) else { return }
        onMain { self.source = nil }
    }

    nonisolated func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        let name = pasteboard.name
        Task { @MainActor in
            self.source = nil
            if Self.owners[name] === self { Self.owners[name] = nil }
        }
    }

    private nonisolated func onMain<T: Sendable>(_ action: @MainActor @Sendable () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(action) }
        return DispatchQueue.main.sync(execute: action)
    }

    /// Commit the promise to the pasteboard server before normal quit so it remains pasteable after exit.
    static func finishOwnedCopy(on pasteboard: NSPasteboard = .general) {
        guard let owner = owners[pasteboard.name] else { return }
        defer { owners[pasteboard.name] = nil }
        guard pasteboard.changeCount == owner.changeCount, let data = owner.encode(),
              pasteboard.changeCount == owner.changeCount else { return }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { return }
        pasteboard.clearContents()
        _ = pasteboard.writeObjects([item])
    }

    private func encode() -> Data? {
        guard let source else { return nil }
        return try? ScreenshotPNGFile.withTemporaryFile { url in
            try ScreenshotStreamingPNG.write(source, to: url)
            return try Data(contentsOf: url, options: .alwaysMapped)
        }
    }
}
