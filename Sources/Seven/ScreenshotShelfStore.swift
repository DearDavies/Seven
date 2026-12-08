import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

/// Owns the committed catalog and orders all publication, removal, and eviction on the main actor.
@MainActor
final class ScreenshotShelfStore: ObservableObject {
    struct Entry: Identifiable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let size: CGSize
        let bytes: Int
        /// The file the user saved this screenshot to, if any; it may since have been moved or deleted.
        var savedFile: URL?
    }

    struct Limits: Sendable {
        /// Counts offered in settings; the default keeps 50.
        static let countOptions = [10, 30, 50, 100]
        static let defaultCount = 50
        var count = defaultCount
        var bytes = byteBudget(forCount: defaultCount)
        var entryBytes = 256 * 1_024 * 1_024
        /// Matches the long screenshot cap, so every long screenshot fits.
        var pixels = ScreenshotScrollPolicy.maximumPixels
        var pending = 2

        /// The disk budget grows with the count: 512 MiB for the default 50.
        static func byteBudget(forCount count: Int) -> Int { count * 512 * 1_024 * 1_024 / defaultCount }

        func accepts(width: Int, height: Int) -> Bool {
            width > 0 && height > 0 && width <= pixels / height
        }
    }

    struct Image: Sendable {
        let raster: CGImage
        let size: CGSize
    }

    private struct Record: Codable {
        let date: Date
        let size: CGSize
        /// Absent in records written before saves were remembered.
        var savedPath: String?
    }

    /// Room for the date, size and one saved path of up to `PATH_MAX` bytes.
    nonisolated private static let recordByteLimit = 2_048

    private enum Removal { case removed, staged, failed }

    private enum Source {
        case screenshot(NSImage)
        case raster(Image)
    }

    private struct Write {
        let id: UUID
        let date: Date
        let source: Source
        let savedFile: URL?
    }

    nonisolated static func directory(home: URL = FileManager.default.homeDirectoryForCurrentUser, variant: String?) -> URL {
        AppDataPaths.directory(homeDirectory: home, variant: variant).appending(path: "Screenshots", directoryHint: .isDirectory)
    }

    @Published private(set) var entries: [Entry] = []
    private(set) var limits: Limits
    private let directory: URL
    private let prepare: @Sendable (Image, URL, Int) async throws -> Int
    private var pending: [Write] = []
    private var writer: Task<Void, Never>?
    private var revision = UUID()
    private var acceptingWrites = true
    private var draining = false

    init(
        directory: URL = ScreenshotShelfStore.directory(variant: AppDataPaths.variant(bundleIdentifier: Bundle.main.bundleIdentifier)),
        limits: Limits = Limits(),
        prepare: (@Sendable (Image, URL, Int) async throws -> Int)? = nil
    ) {
        self.directory = directory
        self.limits = limits
        self.prepare = prepare ?? { try await Self.prepare($0, stage: $1, limit: $2) }
        load()
    }

    var totalBytes: Int { entries.reduce(0) { $0 + $1.bytes } }

    /// Entries a count limit would remove, oldest first, counting the byte budget that comes with it.
    func entriesBeyond(countLimit count: Int) -> Int {
        var kept = 0
        var bytes = 0
        for entry in entries {
            guard kept < count, bytes + entry.bytes <= Limits.byteBudget(forCount: count) else { break }
            kept += 1
            bytes += entry.bytes
        }
        return entries.count - kept
    }

    /// Applies a new retention count and its byte budget, removing the oldest entries beyond it.
    func setCountLimit(_ count: Int) {
        limits.count = count
        limits.bytes = Limits.byteBudget(forCount: count)
        trim()
    }
    private var canEnqueue: Bool { acceptingWrites && !draining && pending.count + (writer == nil ? 0 : 1) < limits.pending }

    func setAcceptingWrites(_ enabled: Bool) {
        acceptingWrites = enabled
        if !enabled { invalidatePendingWrites() }
    }

    /// `savedFile` is the file a save wrote, remembered so the card can show it in Finder.
    func enqueue(_ image: NSImage, savedFile: URL? = nil) {
        enqueue(.screenshot(image), savedFile: savedFile)
    }

    func enqueue(_ image: Image, savedFile: URL? = nil) {
        enqueue(.raster(image), savedFile: savedFile)
    }

    private func enqueue(_ source: Source, savedFile: URL?) {
        guard canEnqueue else { return }
        pending.append(Write(id: UUID(), date: Date(), source: source, savedFile: savedFile))
        startNextWrite()
    }

    /// Remembers a later save of an existing entry; the newest save replaces the previous one.
    func recordSavedFile(_ url: URL, for id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), let path = Self.savedPath(url) else { return }
        let entry = entries[index]
        let recordURL = recordDirectory(id).appending(path: "Record.json")
        guard let previous = try? Self.fileSize(recordURL), previous > 0,
              let metadata = try? Self.encode(Record(date: entry.date, size: entry.size, savedPath: path)),
              (try? metadata.write(to: recordURL, options: .atomic)) != nil else { return }
        entries[index] = Entry(id: entry.id, date: entry.date, size: entry.size,
                               bytes: entry.bytes - previous + metadata.count, savedFile: URL(filePath: path))
    }

    /// The remembered save, only while a regular file is still at that path.
    func existingSavedFile(for id: UUID) -> URL? {
        // Checked on disk each time: URL resource values are cached and would outlive a move or delete.
        var isDirectory: ObjCBool = false
        guard let url = entries.first(where: { $0.id == id })?.savedFile,
              FileManager.default.fileExists(atPath: url.fileSystemPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }

    nonisolated private static func savedPath(_ url: URL?) -> String? {
        guard let url, url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasPrefix("/") && path.utf8.count < Int(PATH_MAX) ? path : nil
    }

    nonisolated private static func encode(_ record: Record) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(record)
        guard data.count <= recordByteLimit else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private func rasterize(_ source: Source) -> Image? {
        let image: Image
        switch source {
        case .raster(let raster):
            image = raster
        case .screenshot(let screenshot):
            guard let raster = ScreenshotSaving.cgImage(screenshot) else { return nil }
            image = Image(raster: raster, size: screenshot.size)
        }
        guard limits.accepts(width: image.raster.width, height: image.raster.height),
              image.size.width.isFinite, image.size.height.isFinite, image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    /// A normal quit stops accepting new exports but lets already accepted work finish.
    func drain() async {
        draining = true
        await waitForWrites()
    }

    func waitForWrites() async {
        while let writer { await writer.value }
    }

    func stopPendingWrites() {
        draining = true
        invalidatePendingWrites()
    }

    func thumbnailURL(for entry: Entry) -> URL {
        recordDirectory(entry.id).appending(path: "Thumbnail.png")
    }

    func makeDragExport(for id: UUID, temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> ScreenshotShelfDragExport {
        guard entries.contains(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        return try ScreenshotShelfDragExport(source: recordDirectory(id).appending(path: "Image.png"),
                                            filename: ScreenshotSaving.filename(format: .png),
                                            temporaryDirectory: temporaryDirectory)
    }

    func pixelDimensions(for id: UUID) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(recordDirectory(id).appending(path: "Image.png") as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    func image(for id: UUID) -> NSImage? {
        guard let entry = entries.first(where: { $0.id == id }),
              let source = CGImageSourceCreateWithURL(recordDirectory(id).appending(path: "Image.png") as CFURL, nil),
              let raster = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: raster, size: entry.size)
    }

    @discardableResult
    func delete(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return true }
        let result = discardDirectory(recordDirectory(id))
        if result != .failed { entries.remove(at: index) }
        return result == .removed
    }

    @discardableResult
    func clear() -> Bool {
        invalidatePendingWrites()
        var succeeded = true
        for entry in entries {
            if !delete(entry.id) { succeeded = false }
        }
        return succeeded
    }

    private func invalidatePendingWrites() {
        revision = UUID()
        pending.removeAll()
        writer?.cancel()
    }

    private func startNextWrite() {
        guard writer == nil, !pending.isEmpty else { return }
        let write = pending.removeFirst()
        let revision = revision
        let stage = directory.appending(path: ".pending-\(write.id.uuidString)", directoryHint: .isDirectory)
        let prepare = prepare
        let byteLimit = min(limits.entryBytes, limits.bytes)
        writer = Task { [self] in
            defer {
                try? FileManager.default.removeItem(at: stage)
                writer = nil
                startNextWrite()
            }
            guard !Task.isCancelled else { return }
            // Long screenshots stay banded: flattening one would hold the main actor for the whole image.
            let bands = streamedBands(write.source)
            let image = bands == nil ? rasterize(write.source) : nil
            guard bands != nil || image != nil else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let size: CGSize
                let imageBytes: Int
                if let bands {
                    size = bands.size
                    imageBytes = try await Self.stream(bands, stage: stage, limit: byteLimit)
                } else if let image {
                    size = image.size
                    let job = Task.detached(priority: .utility) {
                        try await prepare(image, stage, byteLimit)
                    }
                    imageBytes = try await withTaskCancellationHandler {
                        try await job.value
                    } onCancel: {
                        job.cancel()
                    }
                } else {
                    return
                }
                guard !Task.isCancelled, revision == self.revision, acceptingWrites,
                      imageBytes > 0, imageBytes <= byteLimit else { return }
                try publish(write, size: size, imageBytes: imageBytes, stage: stage)
            } catch {
                // Archiving does not change the outcome of the user's copy, save, or pin.
            }
        }
    }

    private func publish(_ write: Write, size: CGSize, imageBytes: Int, stage: URL) throws {
        let savedPath = Self.savedPath(write.savedFile)
        let metadata = try Self.encode(Record(date: write.date, size: size, savedPath: savedPath))
        let bytes = imageBytes + metadata.count
        guard bytes <= min(limits.entryBytes, limits.bytes) else { return }
        try metadata.write(to: stage.appending(path: "Record.json"), options: .atomic)
        let destination = recordDirectory(write.id)
        try FileManager.default.moveItem(at: stage, to: destination)
        entries.insert(Entry(id: write.id, date: write.date, size: size, bytes: bytes,
                             savedFile: savedPath.map { URL(filePath: $0) }), at: 0)
        trim()
        if entries.count > limits.count || totalBytes > limits.bytes { _ = delete(write.id) }
    }

    private func trim() {
        while let oldest = entries.last, entries.count > limits.count || totalBytes > limits.bytes {
            _ = delete(oldest.id)
            if entries.last?.id == oldest.id { return }
        }
    }

    private func recordDirectory(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Renaming out of the catalog prevents a partially removed entry from reappearing on launch.
    private func discardDirectory(_ url: URL) -> Removal {
        let files = FileManager.default
        let discarded = directory.appending(path: ".deleted-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try files.moveItem(at: url, to: discarded)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return .removed
        } catch {
            return .failed
        }
        do {
            try files.removeItem(at: discarded)
            return .removed
        } catch {
            // The tombstone is no longer visible and is retried on the next launch.
            return .staged
        }
    }

    private func load() {
        let files = FileManager.default
        guard let folders = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
        entries = folders.compactMap { folder in
            let name = folder.lastPathComponent
            if name.hasPrefix(".pending-") || name.hasPrefix(".deleted-") {
                try? files.removeItem(at: folder)
                return nil
            }
            guard let id = UUID(uuidString: name), name == id.uuidString,
                  let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { return nil }
            let metadataURL = folder.appending(path: "Record.json")
            guard let metadataSize = try? Self.fileSize(metadataURL), (1...Self.recordByteLimit).contains(metadataSize),
                  let data = try? Data(contentsOf: metadataURL),
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.size.width > 0, record.size.height > 0,
                  let imageBytes = try? Self.fileSize(folder.appending(path: "Image.png")), imageBytes > 0,
                  let thumbnailBytes = try? Self.fileSize(folder.appending(path: "Thumbnail.png")), thumbnailBytes > 0,
                  imageBytes < limits.entryBytes, thumbnailBytes <= limits.entryBytes - imageBytes,
                  data.count <= limits.entryBytes - imageBytes - thumbnailBytes else {
                _ = discardDirectory(folder)
                return nil
            }
            return Entry(id: id, date: record.date, size: record.size, bytes: data.count + imageBytes + thumbnailBytes,
                         savedFile: Self.savedPath(record.savedPath.map { URL(filePath: $0) }).map { URL(filePath: $0) })
        }.sorted { $0.date == $1.date ? $0.id.uuidString > $1.id.uuidString : $0.date > $1.date }
        trim()
    }

    nonisolated private static func fileSize(_ url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink != true ? values.fileSize ?? 0 : 0
    }

    private func streamedBands(_ source: Source) -> ScreenshotBandImage? {
        guard case .screenshot(let screenshot) = source, let bands = screenshot.screenshotBands,
              limits.accepts(width: bands.width, height: bands.height),
              bands.size.width.isFinite, bands.size.height.isFinite, bands.size.width > 0, bands.size.height > 0
        else { return nil }
        return bands
    }

    /// Encodes one band at a time and yields the main actor between short slices, so the interface stays responsive.
    private static func stream(_ bands: ScreenshotBandImage, stage: URL, limit: Int) async throws -> Int {
        let url = stage.appending(path: "Image.png")
        let writer = try ScreenshotStreamingPNG.Writer(bands, to: url, thumbnailSide: thumbnailSide)
        let clock = ContinuousClock()
        var slice = clock.now
        while try writer.writeNextBand() {
            guard writer.bytesWritten < limit else { throw CocoaError(.fileWriteOutOfSpace) }
            if clock.now - slice > .milliseconds(8) {
                try await Task.sleep(for: .milliseconds(1))
                slice = clock.now
            }
        }
        try writer.finish()
        let bytes = try fileSize(url)
        guard bytes > 0, bytes < limit, let thumbnail = writer.thumbnail?.makeImage() else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let thumbnailURL = stage.appending(path: "Thumbnail.png")
        try writePNG(thumbnail, to: thumbnailURL)
        return bytes + (try fileSize(thumbnailURL))
    }

    nonisolated private static let thumbnailSide = 384

    nonisolated static func prepare(_ image: Image, stage: URL, limit: Int) async throws -> Int {
        try Task.checkCancellation()
        let url = stage.appending(path: "Image.png")
        let densityX = Double(image.raster.width) / image.size.width * 72
        let densityY = Double(image.raster.height) / image.size.height * 72
        try writePNG(image.raster, to: url, options: [
            kCGImagePropertyDPIWidth: densityX,
            kCGImagePropertyDPIHeight: densityY
        ])
        let bytes = try fileSize(url)
        guard bytes > 0, bytes < limit else { throw CocoaError(.fileWriteOutOfSpace) }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnailSide
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let thumbnailURL = stage.appending(path: "Thumbnail.png")
        try writePNG(thumbnail, to: thumbnailURL)
        return bytes + (try fileSize(thumbnailURL))
    }

    nonisolated private static func writePNG(_ image: CGImage, to url: URL, options: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.fileSystemPath)
    }
}
