import AppKit
import UniformTypeIdentifiers

enum ScreenshotSaveLocation: String, CaseIterable, Identifiable {
    case ask, desktop, folder
    var id: Self {self}
    var title:String {switch self {case .ask:return L10n.text("askEveryTime");case .desktop:return L10n.text("desktop");case .folder:return L10n.text("specifiedFolder")}}
}
enum ScreenshotSaveFormat: String, CaseIterable, Identifiable {
    case png, jpeg
    var id:Self {self}
    var title:String {self == .png ? "PNG":"JPG (JPEG)"}
    var fileExtension:String {self == .png ? "png":"jpg"}
    var type:UTType {self == .png ? .png:.jpeg}
}
final class ScreenshotSavePreferences {
    static let locationKey="screenshotSave.location.v1",folderKey="screenshotSave.folder.v1",formatKey="screenshotSave.format.v1"
    private let defaults:UserDefaults?
    private let alwaysAsk: Bool
    init(defaults: UserDefaults? = nil, alwaysAsk: Bool = false) {
        self.defaults = defaults
        self.alwaysAsk = alwaysAsk
    }
    var location:ScreenshotSaveLocation {alwaysAsk ? .ask : defaults?.string(forKey:Self.locationKey).flatMap(ScreenshotSaveLocation.init(rawValue:)) ?? .ask}
    var format:ScreenshotSaveFormat {defaults?.string(forKey:Self.formatKey).flatMap(ScreenshotSaveFormat.init(rawValue:)) ?? .png}
    var folder:URL? {defaults?.string(forKey:Self.folderKey).map {URL(filePath: $0, directoryHint: .isDirectory)}}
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
        let bitmap=bitmap(image)
        guard let bitmap else{return nil}
        if format == .png {return bitmap.representation(using:.png,properties:[:])}
        guard let source=bitmap.cgImage,
              let context=CGContext(data:nil,width:source.width,height:source.height,bitsPerComponent:8,bytesPerRow:source.width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo: .init(alpha: .noneSkipLast)) else{return nil}
        context.setFillColor(Design.ScreenshotSave.jpegBackground.cgColor);context.fill(CGRect(x:0,y:0,width:source.width,height:source.height))
        context.draw(source,in:CGRect(x:0,y:0,width:source.width,height:source.height))
        guard let flattened=context.makeImage() else{return nil}
        return NSBitmapImageRep(cgImage:flattened).representation(using:.jpeg,properties:[.compressionFactor:0.9])
    }
    static func makePanel(parent:NSWindow?,format:ScreenshotSaveFormat)->NSSavePanel {
        let panel=NSSavePanel();panel.nameFieldStringValue=filename(format:format);panel.allowedContentTypes=[format.type]
        panel.level=NSWindow.Level(rawValue:(parent?.level.rawValue ?? 0)+2);return panel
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

    private static func write(_ image: NSImage, to url: URL, unique: Bool) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let staging = folder.appending(path: ".seven-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: staging) }
        try writePNG(image, to: staging)
        if unique {
            let stem = url.deletingPathExtension().lastPathComponent
            var destination = url
            var suffix = 0
            while link(staging.path, destination.path) != 0 {
                guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                suffix += 1
                destination = folder.appending(path: "\(stem)_\(suffix).png")
            }
            return destination
        } else if rename(staging.path, url.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return url
    }

    /// `completed` receives the file that was written, which may carry a numbered suffix in a fixed folder.
    static func save(_ image:NSImage,parent:NSWindow?,preferences:ScreenshotSavePreferences,completed:@escaping(URL)->Void) {
        let format=preferences.format
        func persist(to url: URL, unique: Bool) throws -> URL {
            if format == .png, image.screenshotBands != nil {
                return try write(image, to: url, unique: unique)
            }
            guard let bytes = data(image, format: format) else { throw CocoaError(.fileWriteUnknown) }
            if unique {
                return try writeUnique(bytes, directory: url.deletingLastPathComponent(), name: url.lastPathComponent)
            }
            try bytes.write(to: url, options: .atomic)
            return url
        }
        func failure() {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = L10n.text("screenshotSaveFailed")
            alert.informativeText = L10n.text("checkSavePermissionsAndFreeSpace")
            alert.addButton(withTitle: L10n.text("ok"))
            alert.window.level = NSWindow.Level(rawValue: (parent?.level.rawValue ?? 0) + 2)
            AppAlert.runModal(alert)
        }
        if let directory=preferences.directory {
            do {completed(try persist(to: directory.appending(path: filename(format: format)), unique: true))} catch {failure()}
            return
        }
        let panel=makePanel(parent:parent,format:format)
        let finish:(NSApplication.ModalResponse)->Void={result in
            guard result == .OK,let url=panel.url else{return}
            do {completed(try persist(to: url, unique: false))} catch {failure()}
        }
        if let parent {panel.beginSheetModal(for:parent,completionHandler:finish)}else{panel.begin(completionHandler:finish)}
    }
}
