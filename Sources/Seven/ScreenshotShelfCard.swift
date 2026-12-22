import AppKit
import ImageIO

@MainActor
final class ScreenshotShelfCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ScreenshotShelfCard")
    var tile: ScreenshotShelfTile? { view as? ScreenshotShelfTile }
    private var url: URL?
    private var entry: ScreenshotShelfStore.Entry?

    /// The format alone, such as "MP4"; the format name reads the same in every language. Screenshots carry no tag.
    static func mediaTag(for kind: ScreenshotShelfStore.Kind) -> String? {
        guard case .recording(let format, _) = kind else { return nil }
        return format.rawValue.uppercased()
    }

    /// A recording's format, or one copied file's own extension, such as "PDF"; a folder or several files carry none.
    static func mediaTag(for entry: ScreenshotShelfStore.Entry) -> String? {
        switch entry.fileLook {
        case nil: mediaTag(for: entry.kind)
        case .folder, .several: nil
        case .document, .image, .video:
            entry.files.first.map { $0.pathExtension.uppercased() }.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// The length, which VoiceOver still reads even though the card no longer shows it.
    static func duration(for kind: ScreenshotShelfStore.Kind) -> String? {
        switch kind {
        case .recording(_, let seconds), .file(.video(let seconds)): ScreenRecordingFormatting.previewDurationText(seconds: seconds)
        default: nil
        }
    }

    /// What copied files are called on their card: the one file's name, or how many there are.
    static func fileName(for entry: ScreenshotShelfStore.Entry) -> String {
        guard entry.fileLook != .several else { return L10n.format("screenshotShelf.fileCount", Int64(entry.files.count)) }
        return entry.files.first.map { FileManager.default.displayName(atPath: $0.fileSystemPath) } ?? ""
    }

    /// The icon of the app an entry was copied in, kept once looked up.
    static func sourceIcon(for entry: ScreenshotShelfStore.Entry) -> NSImage? {
        guard let bundle = entry.sourceBundle else { return nil }
        if let icon = icons[bundle] { return icon }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: app.fileSystemPath)
        icons[bundle] = icon
        return icon
    }

    private static var icons: [String: NSImage] = [:]

    override func loadView() {
        let tile = ScreenshotShelfTile()
        view = tile
        ThemeManager.shared.register(tile)
    }

    var showsKeyboardFocus = false { didSet { updateFocus() } }

    override var isSelected: Bool { didSet { updateFocus() } }

    private func updateFocus() {
        if isViewLoaded { tile?.hasKeyboardFocus = showsKeyboardFocus && isSelected }
    }

    func configure(url: URL, entry: ScreenshotShelfStore.Entry, copied: Bool, selectionOrder: Int?) {
        self.url = url
        self.entry = entry
        tile?.refreshLanguage()
        tile?.mediaTagText = Self.mediaTag(for: entry)
        tile?.isGone = false
        tile?.offersImageActions = entry.isImage
        showDimensions(nil)
        tile?.setAccessibilityHelp(Self.hint(for: entry))
        tile?.showCopied(copied)
        tile?.selectionOrder = selectionOrder
        updateFocus()
    }

    /// `isGone` marks copied files no longer where they were.
    func showDimensions(_ size: CGSize?, isGone: Bool = false) {
        guard let entry else { return }
        let caption = Self.caption(for: entry, pixels: size, isGone: isGone)
        tile?.isGone = isGone
        tile?.setAccessibilityLabel(caption.spoken)
        // A text shows the app it came from by its icon, and names it only when the icon is unknown.
        let icon = entry.isText ? Self.sourceIcon(for: entry) : nil
        tile?.setCaption(time: caption.age, size: icon == nil ? caption.detail : nil, icon: icon, iconName: entry.source)
    }

    static func hint(for entry: ScreenshotShelfStore.Entry) -> String {
        L10n.text(entry.isRecording ? "screenshotShelf.recordingCopyHint" : entry.isText || entry.isFile ? "screenshotShelf.textCopyHint"
            : "screenshotShelf.copyHint")
    }

    static func age(of date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(L10n.locale))
    }

    /// VoiceOver reads this much of a text.
    private static let spokenLength = 200

    /// What a card says about its entry: everything for VoiceOver, and for the eye its age and its size, its length, or the
    /// app a text came from. Files show their name, then their size, length or kind, or that they are gone.
    static func caption(for entry: ScreenshotShelfStore.Entry, pixels: CGSize?, isGone: Bool = false) -> (spoken: String, age: String, detail: String?) {
        let time = entry.date.formatted(.dateTime.year().month().day().hour().minute().locale(L10n.locale))
        let pixels = pixels.map { "\(Int($0.width))×\(Int($0.height))" }
        let age = age(of: entry.date)
        if let look = entry.fileLook {
            let name = fileName(for: entry)
            let detail: String? = switch look {
            case _ where isGone: L10n.text("screenshotShelf.fileGone")
            case .video: duration(for: entry.kind)
            case .image: pixels
            case .folder: L10n.text("screenshotShelf.folder")
            case .document: entry.files.first.flatMap(fileSize)
            case .several: nil
            }
            return ([name, detail, entry.source, time].compactMap { $0 }.joined(separator: ", "), name, detail)
        }
        if entry.isText {
            let excerpt = entry.excerpt.map { String($0.prefix(spokenLength)) }
            let kind = L10n.text(entry.kind == .link ? "screenshotShelf.link" : "screenshotShelf.filter.text")
            return ([kind, entry.title, excerpt, entry.source, time].compactMap { $0 }.joined(separator: ", "), age, entry.source)
        }
        let duration = duration(for: entry.kind)
        let spoken = [mediaTag(for: entry.kind), duration, entry.source, time, pixels].compactMap { $0 }.joined(separator: ", ")
        return (spoken, age, duration ?? pixels)
    }

    private static func fileSize(_ url: URL) -> String? {
        guard let bytes = try? FileManager.default.attributesOfItem(atPath: url.fileSystemPath)[.size] as? Int64 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// False when the cached thumbnail is missing, so the caller can draw it again.
    @discardableResult
    func loadThumbnail() -> Bool {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raster = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
        tile?.image = NSImage(cgImage: raster, size: .zero)
        return true
    }

    /// Loads a thumbnail drawn after the card was configured, unless the card has since moved to another entry.
    func loadRestoredThumbnail(_ restored: URL) {
        guard restored == url else { return }
        loadThumbnail()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tile?.image = nil
        tile?.reset()
    }
}
