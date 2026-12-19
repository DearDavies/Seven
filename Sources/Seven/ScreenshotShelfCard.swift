import AppKit
import ImageIO

@MainActor
final class ScreenshotShelfCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ScreenshotShelfCard")
    var tile: ScreenshotShelfTile? { view as? ScreenshotShelfTile }
    private var url: URL?
    private var mediaTag: String?

    /// Format and length, such as "MP4 0:12"; the format name reads the same in every language.
    static func mediaTag(for kind: ScreenshotShelfStore.Kind) -> String? {
        guard case .recording(let format, let seconds) = kind else { return nil }
        return "\(format.rawValue.uppercased()) \(ScreenRecordingFormatting.previewDurationText(seconds: seconds))"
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
        let time = date.formatted(.dateTime.year().month().day().hour().minute().locale(L10n.locale))
        let pixels = size.map { "\(Int($0.width))×\(Int($0.height))" }
        let spoken = [mediaTag, time, pixels].compactMap { $0 }.joined(separator: ", ")
        tile?.setAccessibilityLabel(spoken)
        let age = date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(L10n.locale))
        tile?.setCaption(time: age, size: pixels)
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
