import AppKit
import ImageIO
import os
import UniformTypeIdentifiers

enum ScreenshotPNGFile {
    static func withTemporaryFile<T>(_ use: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Seven-PNG-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        return try use(folder.appending(path: "Image.png"))
    }
}

/// Shared immutable image backing for clipboard and shelf export. Encodes to PNG at most once and drops the raw bitmap after idle compaction or first encode.
final class ScreenshotClipboardBacking: Sendable {
    static let defaultCompactionDelay: Duration = .milliseconds(2500)

    private struct State: Sendable {
        var raster: CGImage?
        var pngData: Data?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let compactionTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    let size: CGSize
    let pixelWidth: Int
    let pixelHeight: Int

    init(raster: CGImage, size: CGSize, compactionDelay: Duration? = ScreenshotClipboardBacking.defaultCompactionDelay) {
        self.state = OSAllocatedUnfairLock(initialState: State(raster: raster, pngData: nil))
        self.size = size
        self.pixelWidth = raster.width
        self.pixelHeight = raster.height
        if let compactionDelay {
            let task = Task.detached(priority: .utility) { [weak self] in
                do { try await Task.sleep(for: compactionDelay) }
                catch { return }
                self?.compactIfNeeded()
            }
            compactionTask.withLock { $0 = task }
        }
    }

    deinit {
        compactionTask.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    var hasRawRaster: Bool { state.withLock { $0.raster != nil } }
    var hasCompactedPNG: Bool { state.withLock { $0.pngData != nil } }

    func compactIfNeeded() {
        let raster = state.withLock { state -> CGImage? in
            state.pngData == nil ? state.raster : nil
        }
        guard let raster, let png = Self.encodePNG(raster, size: size) else { return }
        state.withLock { state in
            guard state.pngData == nil else { return }
            state.pngData = png
            state.raster = nil
        }
    }

    func obtainPNGData() -> Data? {
        compactIfNeeded()
        cancelCompaction()
        return state.withLock { $0.pngData }
    }

    private func cancelCompaction() {
        compactionTask.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    static func encodePNG(_ raster: CGImage, size: CGSize) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            properties[kCGImagePropertyDPIWidth] = Double(raster.width) / size.width * 72
            properties[kCGImagePropertyDPIHeight] = Double(raster.height) / size.height * 72
        }
        CGImageDestinationAddImage(destination, raster, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Owns only the immutable rendering snapshot. A copied image outlives its editor until fulfilled or replaced.
@MainActor final class ScreenshotPasteboard: NSObject, NSPasteboardItemDataProvider {
    private enum Source {
        case bands(ScreenshotBandImage)
        case raster(ScreenshotClipboardBacking)
    }

    private static var owners: [NSPasteboard.Name: ScreenshotPasteboard] = [:]
    private var source: Source?
    private var changeCount = 0

    private init(_ source: Source) { self.source = source }

    static func copy(_ image: NSImage, to pasteboard: NSPasteboard = .general,
                     compactionDelay: Duration? = ScreenshotClipboardBacking.defaultCompactionDelay) -> Bool {
        copyWithBacking(image, to: pasteboard, compactionDelay: compactionDelay).copied
    }

    static func copyWithBacking(
        _ image: NSImage,
        to pasteboard: NSPasteboard = .general,
        compactionDelay: Duration? = ScreenshotClipboardBacking.defaultCompactionDelay
    ) -> (copied: Bool, backing: ScreenshotClipboardBacking?) {
        if let bands = image.screenshotBands {
            return (install(.bands(bands), on: pasteboard), nil)
        }
        if let raster = ScreenshotSaving.cgImage(image) {
            let backing = ScreenshotClipboardBacking(raster: raster, size: image.size, compactionDelay: compactionDelay)
            let copied = copy(backing, to: pasteboard)
            return (copied, copied ? backing : nil)
        }
        pasteboard.clearContents()
        return (pasteboard.writeObjects([image]), nil)
    }

    static func copy(_ backing: ScreenshotClipboardBacking, to pasteboard: NSPasteboard = .general) -> Bool {
        install(.raster(backing), on: pasteboard)
    }

    private static func install(_ source: Source, on pasteboard: NSPasteboard) -> Bool {
        if let previous = owners.removeValue(forKey: pasteboard.name) {
            previous.source = nil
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
        defer {
            owner.source = nil
            owners[pasteboard.name] = nil
        }
        guard pasteboard.changeCount == owner.changeCount, let data = owner.encode(),
              pasteboard.changeCount == owner.changeCount else { return }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { return }
        pasteboard.clearContents()
        _ = pasteboard.writeObjects([item])
    }

    private func encode() -> Data? {
        switch source {
        case .bands(let bands):
            return try? ScreenshotPNGFile.withTemporaryFile { url in
                try ScreenshotStreamingPNG.write(bands, to: url)
                return try Data(contentsOf: url, options: .alwaysMapped)
            }
        case .raster(let backing):
            return backing.obtainPNGData()
        case nil:
            return nil
        }
    }
}
