import AppKit

/// The shelf bar: the screenshot toolbar's material holding a row of cards, a divider and the More button.
@MainActor
final class ScreenshotShelfSurface: ThemedDrawingView {
    let scroll = NSScrollView()
    let emptyLabel = NSTextField(labelWithString: "")
    let moreButton = ScreenshotToolbarButton(symbol: "ellipsis", title: "", target: nil, action: nil)
    private let divider = NSView()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        emptyLabel.alignment = .center
        emptyLabel.font = Design.Text.body.nsFont
        emptyLabel.lineBreakMode = .byTruncatingTail
        divider.wantsLayer = true
        moreButton.translatesAutoresizingMaskIntoConstraints = true
        for view in [scroll, emptyLabel, divider, moreButton] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    /// The bar's rectangle inside the window, excluding the shadow gutters.
    var barRect: CGRect {
        let gutter = Design.ScreenshotShelf.shadowGutter
        return CGRect(x: gutter.left, y: gutter.top, width: max(0, bounds.width - gutter.left - gutter.right),
                      height: max(0, bounds.height - gutter.top - gutter.bottom))
    }

    /// Width taken by the divider and More button at the trailing end of the bar.
    static var trailingWidth: CGFloat {
        Design.ScreenshotShelf.barInset + 1 + Design.ScreenshotShelf.barInset + Design.ScreenshotEditor.toolbarButtonSize
    }

    /// Window size for a row of `count` cards, or for the empty message when `count` is zero.
    static func windowSize(cardCount count: Int, emptyWidth: CGFloat) -> CGSize {
        let shelf = Design.ScreenshotShelf.self
        let visible = CGFloat(min(count, shelf.visibleCards))
        let row = count == 0 ? emptyWidth
            : visible * shelf.cardSize.width + (visible - 1) * shelf.cardSpacing + 2 * shelf.ringRoom
        let inset = shelf.barInset - shelf.ringRoom
        let width = inset + row + trailingWidth + shelf.barInset
        let height = 2 * inset + shelf.cardSize.height + 2 * shelf.ringRoom
        let gutter = shelf.shadowGutter
        return CGSize(width: ceil(width + gutter.left + gutter.right), height: ceil(height + gutter.top + gutter.bottom))
    }

    override func layout() {
        super.layout()
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect
        let button = Design.ScreenshotEditor.toolbarButtonSize
        moreButton.frame = CGRect(x: bar.maxX - shelf.barInset - button, y: bar.midY - button / 2, width: button, height: button)
        let dividerHeight = min(shelf.dividerHeight, bar.height - 2 * shelf.barInset)
        divider.frame = CGRect(x: moreButton.frame.minX - shelf.barInset - 1, y: bar.midY - dividerHeight / 2,
                               width: 1 / (window?.backingScaleFactor ?? 2), height: dividerHeight)
        let inset = shelf.barInset - shelf.ringRoom
        let row = CGRect(x: bar.minX + inset, y: bar.minY + inset,
                         width: max(0, divider.frame.minX - shelf.barInset + shelf.ringRoom - bar.minX - inset),
                         height: max(0, bar.height - 2 * inset))
        scroll.frame = row
        let label = emptyLabel.intrinsicContentSize.height
        emptyLabel.frame = CGRect(x: row.minX, y: row.midY - label / 2, width: row.width, height: label)
    }

    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        emptyLabel.textColor = theme.inkSecondary
        effectiveAppearance.performAsCurrentDrawingAppearance {
            divider.layer?.backgroundColor = theme.separator.cgColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let radius = Design.ScreenshotShelf.barRadius
        let bar = barRect
        let body = CGPath(roundedRect: bar, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // The same lift as the screenshot toolbar, drawn inside the window so the gutters hold it.
        context.saveGState()
        let shadow = NSColor.black.withAlphaComponent(Design.ScreenshotEditor.toolbarShadowOpacity)
        // Shadow offsets are in base space, unaffected by the flipped view, so the toolbar value still points down.
        context.setShadow(offset: Design.ScreenshotEditor.toolbarShadowOffset,
                          blur: Design.ScreenshotEditor.toolbarShadowBlur, color: shadow.cgColor)
        context.addPath(body)
        context.setFillColor(theme.surfaceRaised.cgColor)
        context.fillPath()
        context.restoreGState()

        let width = 1 / (window?.backingScaleFactor ?? 2)
        let outline = CGPath(roundedRect: bar.insetBy(dx: width / 2, dy: width / 2),
                             cornerWidth: radius - width / 2, cornerHeight: radius - width / 2, transform: nil)
        context.addPath(outline)
        context.setStrokeColor(theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }
}
