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

    /// The length, which VoiceOver still reads even though the card no longer shows it.
    static func duration(for kind: ScreenshotShelfStore.Kind) -> String? {
        guard case .recording(_, let seconds) = kind else { return nil }
        return ScreenRecordingFormatting.previewDurationText(seconds: seconds)
    }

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
        tile?.mediaTagText = Self.mediaTag(for: entry.kind)
        tile?.offersImageActions = entry.isImage
        showDimensions(nil)
        tile?.setAccessibilityHelp(Self.hint(for: entry))
        tile?.showCopied(copied)
        tile?.selectionOrder = selectionOrder
        updateFocus()
    }

    func showDimensions(_ size: CGSize?) {
        guard let entry else { return }
        let caption = Self.caption(for: entry, pixels: size)
        tile?.setAccessibilityLabel(caption.spoken)
        tile?.setCaption(time: caption.age, size: caption.detail)
    }

    static func hint(for entry: ScreenshotShelfStore.Entry) -> String {
        L10n.text(entry.isRecording ? "screenshotShelf.recordingCopyHint" : entry.isText ? "screenshotShelf.textCopyHint" : "screenshotShelf.copyHint")
    }

    static func age(of date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(L10n.locale))
    }

    /// VoiceOver reads this much of a text.
    private static let spokenLength = 200

    /// What a card says about its entry: everything for VoiceOver, and for the eye its age and its size, its length, or the
    /// app a text came from.
    static func caption(for entry: ScreenshotShelfStore.Entry, pixels: CGSize?) -> (spoken: String, age: String, detail: String?) {
        let time = entry.date.formatted(.dateTime.year().month().day().hour().minute().locale(L10n.locale))
        let pixels = pixels.map { "\(Int($0.width))×\(Int($0.height))" }
        let age = age(of: entry.date)
        if entry.isText {
            let excerpt = entry.excerpt.map { String($0.prefix(spokenLength)) }
            let kind = L10n.text(entry.kind == .link ? "screenshotShelf.link" : "screenshotShelf.filter.text")
            return ([kind, entry.title, excerpt, entry.source, time].compactMap { $0 }.joined(separator: ", "), age, entry.source)
        }
        let duration = duration(for: entry.kind)
        let spoken = [mediaTag(for: entry.kind), duration, entry.source, time, pixels].compactMap { $0 }.joined(separator: ", ")
        return (spoken, age, duration ?? pixels)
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
