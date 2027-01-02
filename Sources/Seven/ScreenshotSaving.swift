import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ScreenshotSaveLocation: String, CaseIterable, Identifiable {
    case ask, desktop, folder
    var id: Self {self}
    var title:String {switch self {case .ask:return L10n.text("askEveryTime");case .desktop:return L10n.text("desktop");case .folder:return L10n.text("specifiedFolder")}}
}
enum ScreenshotSaveFormat: String, CaseIterable, Identifiable {
    case png, jpeg
    var id: Self { self }
    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPG (JPEG)"
        }
    }
    var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        }
    }
    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        }
    }
    /// ImageIO compression quality for a lossy format; nil keeps the format lossless.
    var lossyQuality: Double? {
        switch self {
        case .png: nil
        case .jpeg: 0.9
        }
    }
    /// A format without an alpha channel is flattened onto the save background before encoding.
    var keepsTransparency: Bool {
        switch self {
        case .png: true
        case .jpeg: false
        }
    }
    /// Whether this system's ImageIO can write the format, so settings offer only formats that can be saved.
    var isEncodable: Bool { self == .png || Self.encodableTypes.contains(type.identifier) }
    static var available: [Self] { allCases.filter(\.isEncodable) }
    private static let encodableTypes = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
}

/// Where a save goes: a fixed folder takes the next free numbered name; a file the user chose in the save panel
/// replaces any existing file, which the panel already confirmed.
enum ScreenshotSaveDestination {
    case folder(URL)
    case file(URL)
}

struct ScreenshotSaveOutcome {
    let url: URL
    /// The PNG encode the save produced, which the shelf reuses instead of encoding again.
    let backing: ScreenshotClipboardBacking?
}

final class ScreenshotSavePreferences {
    static let locationKey="screenshotSave.location.v1",folderKey="screenshotSave.folder.v1",formatKey="screenshotSave.format.v1"
    private let defaults:UserDefaults?
    private let locationStorageKey: String
    private let folderStorageKey: String
    init(defaults: UserDefaults? = nil, locationKey: String = ScreenshotSavePreferences.locationKey,
         folderKey: String = ScreenshotSavePreferences.folderKey) {
        self.defaults = defaults
        locationStorageKey = locationKey
        folderStorageKey = folderKey
    }
    static func recording(in defaults: UserDefaults) -> ScreenshotSavePreferences {
        ScreenshotSavePreferences(defaults: defaults, locationKey: RecordingOutputPreferences.locationKey,
                                  folderKey: RecordingOutputPreferences.folderKey)
    }
    var location:ScreenshotSaveLocation {defaults?.string(forKey:locationStorageKey).flatMap(ScreenshotSaveLocation.init(rawValue:)) ?? .ask}
    var format:ScreenshotSaveFormat {defaults?.string(forKey:Self.formatKey).flatMap(ScreenshotSaveFormat.init(rawValue:)).flatMap { $0.isEncodable ? $0 : nil } ?? .png}
    var folder:URL? {defaults?.string(forKey:folderStorageKey).flatMap { $0.isEmpty ? nil : $0 }.map {URL(filePath: $0, directoryHint: .isDirectory)}}
    var directory:URL? {switch location {case .ask:return nil;case .desktop:return FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first;case .folder:return folder}}
}

@MainActor enum ScreenshotSaving {
    static func filename(date:Date=Date(),format:ScreenshotSaveFormat,timeZone:TimeZone = .current)->String {
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.calendar=Calendar(identifier:.gregorian)
        formatter.timeZone=timeZone;formatter.dateFormat="yyyy-MM-dd_HH-mm-ss"
        return "Seven_\(formatter.string(from:date)).\(format.fileExtension)"
    }
    static func cgImage(_ image: NSImage) -> CGImage? {
        largestRasterRepresentation(of: image)?.raster ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func bitmap(_ image: NSImage) -> NSBitmapImageRep? {
        let best = largestRasterRepresentation(of: image)
        if let bitmap = best?.representation as? NSBitmapImageRep { return bitmap }
        guard let raster = best?.raster ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: raster)
        let size = image.size
        if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            bitmap.size = size
        }
        return bitmap
    }

    private static func largestRasterRepresentation(of image: NSImage) -> (representation: NSImageRep, raster: CGImage?, pixels: Double)? {
        image.representations.compactMap { representation -> (representation: NSImageRep, raster: CGImage?, pixels: Double)? in
            guard representation.pixelsWide > 0, representation.pixelsHigh > 0 else { return nil }
            if let bitmap = representation as? NSBitmapImageRep {
                let pixels = Double(bitmap.pixelsWide) * Double(bitmap.pixelsHigh)
                return (bitmap, bitmap.cgImage, pixels)
            }
            // On 1x displays, NSCGImageSnapshotRep.pixelsWide reports logical 1x dimensions while cgImage retains the full backing pixels.
            let raster = representation.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let width = max(representation.pixelsWide, raster?.width ?? 0)
            let height = max(representation.pixelsHigh, raster?.height ?? 0)
            return (representation, raster, Double(width) * Double(height))
        }.max { $0.pixels < $1.pixels }
    }
    static func data(_ image:NSImage,format:ScreenshotSaveFormat)->Data? {
        if format == .png, let bands = image.screenshotBands {
            return try? ScreenshotPNGFile.withTemporaryFile { url in
                try ScreenshotStreamingPNG.write(bands, to: url)
                return try Data(contentsOf: url, options: .alwaysMapped)
            }
        }
        if format == .png {
            return bitmap(image)?.representation(using: .png, properties: [:])
        }
        guard let raster = rasterForEncoding(image, format: format) else { return nil }
        return ScreenshotImageEncoding.encode(raster, format: format, size: image.size)
    }

    /// Flattens a format without alpha onto the save background; band sources draw straight into the one flattened
    /// bitmap instead of first producing a separate full-size raster.
    private static func rasterForEncoding(_ image: NSImage, format: ScreenshotSaveFormat) -> CGImage? {
        let background = Design.ScreenshotSave.jpegBackground.cgColor
        if let bands = image.screenshotBands {
            return ScreenshotImageEncoding.flatten(bands, onto: format.keepsTransparency ? nil : background)
        }
        guard let raster = bitmap(image)?.cgImage else { return nil }
        return format.keepsTransparency ? raster : ScreenshotImageEncoding.flatten(raster, onto: background)
    }

    static func makePanel(parent:NSWindow?,format:ScreenshotSaveFormat)->NSSavePanel {
        let panel=NSSavePanel();panel.nameFieldStringValue=filename(format:format);panel.allowedContentTypes=[format.type]
        panel.level=NSWindow.Level(rawValue:(parent?.level.rawValue ?? 0)+2)
        if parent == nil { AppAlert.raiseAboveOwnOverlays(panel) }
        return panel
    }
    static func writeUnique(_ data:Data,directory:URL,name:String)throws->URL {
        let base=directory.appending(path: name, directoryHint: .checkFileSystem),ext=base.pathExtension,stem=base.deletingPathExtension().lastPathComponent
        var suffix=0
        while true {
            let url=suffix==0 ? base:directory.appending(path: "\(stem)_\(suffix).\(ext)", directoryHint: .checkFileSystem)
            do {try data.write(to:url,options:.withoutOverwriting);return url}
            catch let error as CocoaError where error.code == .fileWriteFileExists {suffix+=1}
        }
    }

    static func writePNG(_ image: NSImage, to url: URL) throws {
        if let bands = image.screenshotBands {
            try ScreenshotStreamingPNG.write(bands, to: url)
        } else {
            guard let bytes = data(image, format: .png) else { throw CocoaError(.fileWriteUnknown) }
            try bytes.write(to: url, options: .atomic)
        }
    }

    static func presentFailure(parent: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = L10n.text("screenshotSaveFailed")
        alert.informativeText = L10n.text("checkSavePermissionsAndFreeSpace")
        alert.addButton(withTitle: L10n.text("ok"))
        alert.window.level = NSWindow.Level(rawValue: (parent?.level.rawValue ?? 0) + 2)
        AppAlert.runModal(alert)
    }

    /// Resolves the destination, asking with a save panel only when neither `chosen` nor a fixed folder supplies one,
    /// then calls `willWrite` and encodes and writes, off the main actor whenever the image's pixels allow it.
    /// Cancelling the panel calls neither handler.
    static func save(_ image: NSImage, parent: NSWindow?, preferences: ScreenshotSavePreferences, chosen: URL?,
                     willWrite: @escaping () -> Void,
                     completed: @escaping (Result<ScreenshotSaveOutcome, Error>) -> Void) {
        let format = preferences.format
        func run(_ destination: ScreenshotSaveDestination) {
            willWrite()
            write(image, format: format, to: destination, completed: completed)
        }
        if let chosen { run(.file(chosen)); return }
        if let directory = preferences.directory { run(.folder(directory)); return }
        let panel = makePanel(parent: parent, format: format)
        let finish: (NSApplication.ModalResponse) -> Void = { result in
            guard result == .OK, let url = panel.url else { return }
            run(.file(url))
        }
        if let parent { panel.beginSheetModal(for: parent, completionHandler: finish) } else { panel.begin(completionHandler: finish) }
    }

    /// Saves without an editor to take the outcome, showing the standard failure alert itself.
    static func save(_ image: NSImage, parent: NSWindow?, preferences: ScreenshotSavePreferences, completed: @escaping (URL) -> Void) {
        save(image, parent: parent, preferences: preferences, chosen: nil, willWrite: {}) { result in
            switch result {
            case .success(let outcome): completed(outcome.url)
            case .failure: presentFailure(parent: parent)
            }
        }
    }

    /// Writes `image` to `destination`. A PNG shares one encode with the shelf through the returned backing; pixels that
    /// draw only on the main actor (annotated bands) are rendered here first, and everything else runs in the background.
    static func write(_ image: NSImage, format: ScreenshotSaveFormat, to destination: ScreenshotSaveDestination,
                      completed: @escaping (Result<ScreenshotSaveOutcome, Error>) -> Void) {
        let name = filename(format: format)
        if format == .png {
            let bands = image.screenshotBands
            let backing = bands.flatMap { ScreenshotClipboardBacking(bands: $0, compactionDelay: nil) }
                ?? (bands == nil ? cgImage(image).map { ScreenshotClipboardBacking(raster: $0, size: image.size, compactionDelay: nil) } : nil)
            if let backing {
                ScreenshotSaveQueue.run({
                    guard let png = backing.obtainPNGData() else { throw CocoaError(.fileWriteUnknown) }
                    return try ScreenshotSaveFile.place(destination, name: name) { try png.write(to: $0) }
                }) { completed($0.map { ScreenshotSaveOutcome(url: $0, backing: backing) }) }
                return
            }
            completed(Result {
                guard let bands else { throw CocoaError(.fileWriteUnknown) }
                let url = try ScreenshotSaveFile.place(destination, name: name) { try ScreenshotStreamingPNG.write(bands, to: $0) }
                return ScreenshotSaveOutcome(url: url, backing: nil)
            })
            return
        }
        let size = image.size
        let background = Design.ScreenshotSave.jpegBackground.cgColor
        let pixels: ScreenshotSavePixels
        if let bands = image.screenshotBands {
            if bands.rendersOffMainActor {
                pixels = .bands(bands)
            } else {
                guard let flat = rasterForEncoding(image, format: format) else { completed(.failure(CocoaError(.fileWriteUnknown))); return }
                pixels = .flattened(flat)
            }
        } else {
            guard let raster = bitmap(image)?.cgImage else { completed(.failure(CocoaError(.fileWriteUnknown))); return }
            pixels = .raster(raster)
        }
        ScreenshotSaveQueue.run({
            let fill = format.keepsTransparency ? nil : background
            let raster: CGImage?
            switch pixels {
            case .bands(let bands): raster = ScreenshotImageEncoding.flatten(bands, onto: fill)
            case .raster(let image): raster = fill.map { ScreenshotImageEncoding.flatten(image, onto: $0) } ?? image
            case .flattened(let image): raster = image
            }
            guard let raster, let bytes = ScreenshotImageEncoding.encode(raster, format: format, size: size)
            else { throw CocoaError(.fileWriteUnknown) }
            return try ScreenshotSaveFile.place(destination, name: name) { try bytes.write(to: $0) }
        }) { completed($0.map { ScreenshotSaveOutcome(url: $0, backing: nil) }) }
    }
}

/// Pixels handed to a background save; band sources here always render off the main actor.
private enum ScreenshotSavePixels: @unchecked Sendable {
    case raster(CGImage)
    case bands(ScreenshotBandImage)
    /// Already drawn onto the format's background on the main actor.
    case flattened(CGImage)
}

/// Runs saves one at a time off the main actor, in the order they were requested, and lets quitting wait for them.
enum ScreenshotSaveQueue {
    private static let queue = DispatchQueue(label: "Seven.screenshotSave", qos: .userInitiated)
    private static let group = DispatchGroup()

    static func run<T>(_ work: @escaping () throws -> T, completion: @escaping @MainActor (Result<T, Error>) -> Void) {
        let box = ScreenshotSaveWork(work)
        group.enter()
        queue.async {
            let result = box.run()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
                group.leave()
            }
        }
    }

    /// Resumes once every save requested so far has written its file and reported back.
    static func drain() async {
        await withCheckedContinuation { continuation in group.notify(queue: .main) { continuation.resume() } }
    }
}

private final class ScreenshotSaveWork<T>: @unchecked Sendable {
    private let work: () throws -> T
    init(_ work: @escaping () throws -> T) { self.work = work }
    func run() -> Result<T, Error> { Result { try autoreleasepool { try work() } } }
}

enum ScreenshotSaveFile {
    /// Writes through a hidden staging file in the destination folder, so a partial file never appears under the final
    /// name; a fixed folder links it to the first free numbered name, which never replaces another file.
    static func place(_ destination: ScreenshotSaveDestination, name: String, write: (URL) throws -> Void) throws -> URL {
        let target: URL
        switch destination {
        case .folder(let folder): target = folder.appending(path: name, directoryHint: .notDirectory)
        case .file(let url): target = url
        }
        let folder = target.deletingLastPathComponent()
        let staging = folder.appending(path: ".seven-\(UUID().uuidString).\(target.pathExtension)", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(staging)
        guard case .folder = destination else {
            guard rename(staging.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return target
        }
        let stem = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
        var candidate = target
        var suffix = 0
        var linking = true
        while true {
            if linking, link(staging.path, candidate.path) == 0 { return candidate }
            if linking, errno != EEXIST {
                // Volumes without hard links (exFAT, FAT32, some SMB shares) get an exclusive copy instead.
                guard [ENOTSUP, EOPNOTSUPP, EPERM, EMLINK, EXDEV].contains(errno) else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                linking = false
                continue
            }
            if !linking {
                if copyfile(staging.path, candidate.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) == 0 { return candidate }
                let failure = errno
                guard failure == EEXIST else {
                    unlink(candidate.path)
                    throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
                }
            }
            suffix += 1
            candidate = folder.appending(path: "\(stem)_\(suffix).\(ext)", directoryHint: .notDirectory)
        }
    }
}

/// Encoding helpers that touch only Core Graphics and ImageIO, so they run on any thread.
enum ScreenshotImageEncoding {
    /// Draws bands into one bitmap, filled with `background` first when given; without one the alpha is kept.
    static func flatten(_ bands: ScreenshotBandImage, onto background: CGColor?) -> CGImage? {
        guard let context = CGContext(data: nil, width: bands.width, height: bands.height, bitsPerComponent: 8,
                                      bytesPerRow: bands.width * 4, space: bands.colorSpace,
                                      bitmapInfo: background == nil ? CGImageAlphaInfo.premultipliedLast.rawValue
                                                                    : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        if let background {
            context.setFillColor(background)
            context.fill(bands.pixelBounds)
        }
        bands.draw(in: context, rect: bands.pixelBounds)
        return context.makeImage()
    }

    static func flatten(_ image: CGImage, onto background: CGColor) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: ScreenshotColorSpace.output(for: image),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(background)
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    static func encode(_ image: CGImage, format: ScreenshotSaveFormat, size: CGSize) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, format.type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if let quality = format.lossyQuality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            properties[kCGImagePropertyDPIWidth] = Double(image.width) / size.width * 72
            properties[kCGImagePropertyDPIHeight] = Double(image.height) / size.height * 72
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
