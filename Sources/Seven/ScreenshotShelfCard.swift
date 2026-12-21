import AppKit
import ImageIO

@MainActor
final class ScreenshotShelfCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ScreenshotShelfCard")
    var tile: ScreenshotShelfTile? { view as? ScreenshotShelfTile }
    private var url: URL?
    private var mediaTag: String?
    private var duration: String?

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
        mediaTag = Self.mediaTag(for: entry.kind)
        duration = Self.duration(for: entry.kind)
        tile?.refreshLanguage()
        tile?.mediaTagText = mediaTag
        tile?.offersImageActions = !entry.isRecording
        showDimensions(nil, date: entry.date)
        tile?.setAccessibilityHelp(L10n.text(entry.isRecording ? "screenshotShelf.recordingCopyHint" : "screenshotShelf.copyHint"))
        tile?.showCopied(copied)
        tile?.selectionOrder = selectionOrder
        updateFocus()
    }

    func showDimensions(_ size: CGSize?, date: Date) {
        let caption = Self.caption(mediaTag: mediaTag, duration: duration, pixels: size, date: date)
        tile?.setAccessibilityLabel(caption.spoken)
        tile?.setCaption(time: caption.age, size: caption.size)
    }

    /// What a card says about its entry: everything for VoiceOver, and its age and size or length for the eye.
    static func caption(mediaTag: String?, duration: String?, pixels: CGSize?, date: Date) -> (spoken: String, age: String, size: String?) {
        let time = date.formatted(.dateTime.year().month().day().hour().minute().locale(L10n.locale))
        let pixels = pixels.map { "\(Int($0.width))×\(Int($0.height))" }
        let spoken = [mediaTag, duration, time, pixels].compactMap { $0 }.joined(separator: ", ")
        let age = date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(L10n.locale))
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
