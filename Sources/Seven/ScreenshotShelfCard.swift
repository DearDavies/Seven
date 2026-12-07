import AppKit
import ImageIO

@MainActor
final class ScreenshotShelfCard: NSCollectionViewItem, ThemeApplying {
    static let identifier = NSUserInterfaceItemIdentifier("ScreenshotShelfCard")
    private var url: URL?
    private var accent = NSColor.controlAccentColor

    override func loadView() {
        let view = NSBox()
        view.boxType = .custom
        view.titlePosition = .noTitle
        view.borderWidth = 2
        view.cornerRadius = 6
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(image)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            image.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            image.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            image.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4)
        ])
        self.view = view
        self.imageView = image
        ThemeManager.shared.register(self)
    }

    override var isSelected: Bool { didSet { updateSelection() } }

    func setImageURL(_ url: URL, label: String) {
        self.url = url
        view.setAccessibilityLabel(label)
    }

    func loadThumbnail() {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raster = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        imageView?.image = NSImage(cgImage: raster, size: .zero)
    }

    func applyTheme(_ palette: ThemePalette) {
        accent = palette.accent
        updateSelection()
    }

    private func updateSelection() {
        guard isViewLoaded, let view = view as? NSBox else { return }
        view.borderColor = isSelected ? accent : .clear
        view.fillColor = isSelected ? accent.withAlphaComponent(0.12) : .clear
    }
}
