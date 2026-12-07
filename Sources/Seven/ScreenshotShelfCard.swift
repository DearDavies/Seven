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

    var showsKeyboardFocus = false { didSet { updateFocus() } }

    override var isSelected: Bool { didSet { updateFocus() } }

    private func updateFocus() {
        if isViewLoaded { tile?.hasKeyboardFocus = showsKeyboardFocus && isSelected }
    }

    func configure(url: URL, date: Date, copied: Bool) {
        self.url = url
        tile?.refreshLanguage()
        tile?.showDate(date)
        showDimensions(nil, date: date)
        tile?.setAccessibilityHelp(L10n.text("screenshotShelf.copyHint"))
        tile?.showCopied(copied)
    }

    func showDimensions(_ size: CGSize?, date: Date) {
        let time = date.formatted(.dateTime.year().month().day().hour().minute().locale(L10n.locale))
        let pixels = size.map { "\(Int($0.width))×\(Int($0.height))" }
        tile?.showDimensions(pixels)
        tile?.setAccessibilityLabel(pixels.map { "\(time), \($0)" } ?? time)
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
