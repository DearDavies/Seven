import AppKit
import ImageIO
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

/// Shared immutable image backing for clipboard and shelf export. Encodes to PNG at most once, starting in the background
/// as soon as it is created, and drops the source pixels once the PNG exists. A reader that arrives mid-encode waits for
/// that encode instead of starting another.
final class ScreenshotClipboardBacking: @unchecked Sendable {
    static let defaultCompactionDelay: Duration = .zero
    /// Matches the shelf card thumbnail, so a banded encode can hand the shelf its preview without decoding the PNG again.
    static let thumbnailSide = 384

    /// Band sources are only accepted when their drawing is safe off the main actor (`rendersOffMainActor`).
    private enum Source {
        case raster(CGImage)
        case bands(ScreenshotBandImage)
    }

    private enum Stage {
        case pending(Source)
        case encoding(Source)
        case encoded(Data, thumbnail: CGImage?)
    }

    /// Guards `stage` and `compactionTask`.
    private let condition = NSCondition()
    private var stage: Stage
    private var compactionTask: Task<Void, Never>?
    /// Holds a banded PNG on disk, so the encoded bytes are file-backed instead of resident.
    private let spillDirectory: URL?
    let size: CGSize
    let pixelWidth: Int
    let pixelHeight: Int

    convenience init(raster: CGImage, size: CGSize, compactionDelay: Duration? = ScreenshotClipboardBacking.defaultCompactionDelay) {
        self.init(.raster(raster), size: size, pixelWidth: raster.width, pixelHeight: raster.height,
                  spillDirectory: nil, compactionDelay: compactionDelay)
    }

    /// Returns nil when the bands draw with main-actor state, which must keep using the main-actor export path.
    convenience init?(bands: ScreenshotBandImage, compactionDelay: Duration? = ScreenshotClipboardBacking.defaultCompactionDelay) {
        guard bands.rendersOffMainActor else { return nil }
        self.init(.bands(bands), size: bands.size, pixelWidth: bands.width, pixelHeight: bands.height,
                  spillDirectory: FileManager.default.temporaryDirectory.appending(path: "Seven-PNG-\(UUID())", directoryHint: .isDirectory),
                  compactionDelay: compactionDelay)
    }

    private init(_ source: Source, size: CGSize, pixelWidth: Int, pixelHeight: Int, spillDirectory: URL?,
                 compactionDelay: Duration?) {
        stage = .pending(source)
        self.size = size
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.spillDirectory = spillDirectory
        if let compactionDelay {
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                if compactionDelay > .zero {
                    do { try await Task.sleep(for: compactionDelay) }
                    catch { return }
                }
                self?.compactIfNeeded()
            }
            condition.withLock { compactionTask = task }
        }
    }

    deinit {
        compactionTask?.cancel()
        if let spillDirectory { try? FileManager.default.removeItem(at: spillDirectory) }
    }

    var hasRawRaster: Bool {
        condition.withLock {
            switch stage {
            case .pending, .encoding: true
            case .encoded: false
            }
        }
    }

    var hasCompactedPNG: Bool {
        condition.withLock {
            if case .encoded = stage { return true }
            return false
        }
    }

    /// The preview drawn while encoding a banded source; nil for rasters, whose PNG is small enough to decode.
    var encodedThumbnail: CGImage? {
        condition.withLock {
            if case .encoded(_, let thumbnail) = stage { return thumbnail }
            return nil
        }
    }

    /// Encodes on the calling thread unless another caller already has, or is, encoding.
    func compactIfNeeded() {
        let source: Source? = condition.withLock {
            guard case .pending(let source) = stage else { return nil }
            stage = .encoding(source)
            return source
        }
        guard let source else { return }
        let result = encode(source)
        let releasesBands: Bool = condition.withLock {
            stage = result.map { .encoded($0.png, thumbnail: $0.thumbnail) } ?? .pending(source)
            condition.broadcast()
            if case .bands = source, result != nil { return true }
            return false
        }
        if releasesBands { Self.returnFreedMemory(after: source) }
    }

    /// Takes the last reference to a banded source so its stitched pixels are freed here, then asks malloc to return
    /// cached free pages to the system; otherwise the freed long screenshot stays in the process footprint.
    private static func returnFreedMemory(after source: consuming Source) {
        _ = consume source
        malloc_zone_pressure_relief(nil, 0)
    }

    func obtainPNGData() -> Data? {
        compactIfNeeded()
        let task: Task<Void, Never>? = condition.withLock {
            while case .encoding = stage { condition.wait() }
            defer { compactionTask = nil }
            return compactionTask
        }
        task?.cancel()
        return condition.withLock {
            if case .encoded(let png, _) = stage { return png }
            return nil
        }
    }

    private func encode(_ source: Source) -> (png: Data, thumbnail: CGImage?)? {
        switch source {
        case .raster(let raster):
            return Self.encodePNG(raster, size: size).map { ($0, nil) }
        case .bands(let bands):
            guard let spillDirectory else { return nil }
            do {
                try FileManager.default.createDirectory(at: spillDirectory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let url = spillDirectory.appending(path: "Image.png")
                let writer = try ScreenshotStreamingPNG.Writer(bands, to: url, thumbnailSide: Self.thumbnailSide)
                while try writer.writeNextBand() {}
                try writer.finish()
                return (try Data(contentsOf: url, options: .alwaysMapped), writer.thumbnail?.makeImage())
            } catch {
                return nil
            }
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
            guard let backing = ScreenshotClipboardBacking(bands: bands, compactionDelay: compactionDelay) else {
                return (install(.bands(bands), on: pasteboard), nil)
            }
            let copied = copy(backing, to: pasteboard)
            return (copied, copied ? backing : nil)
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
