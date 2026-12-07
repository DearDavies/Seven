import AppKit
import ImageIO

@MainActor
final class ScreenshotShelfCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ScreenshotShelfCard")
    var tile: ScreenshotShelfTile? { view as? ScreenshotShelfTile }
    private var url: URL?

    override func loadView() {
        let tile = ScreenshotShelfTile()
        view = tile
        imageView = tile.thumbnail
        ThemeManager.shared.register(tile)
    }

    override var isSelected: Bool {
        didSet { if isViewLoaded { tile?.hasKeyboardFocus = isSelected } }
    }

    func configure(url: URL, label: String, copied: Bool) {
        self.url = url
        tile?.refreshLanguage()
        tile?.setAccessibilityLabel(label)
        tile?.setAccessibilityHelp(L10n.text("screenshotShelf.copyHint"))
        tile?.showCopied(copied)
    }

    func loadThumbnail() {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raster = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        imageView?.image = NSImage(cgImage: raster, size: .zero)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView?.image = nil
        tile?.reset()
    }
}
