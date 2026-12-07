import AppKit
import QuartzCore

/// The shelf bar: the screenshot toolbar's material holding a row of cards, then the count, Keep Open and Clear.
@MainActor
final class ScreenshotShelfSurface: ThemedDrawingView {
    let scroll = ScreenshotShelfScrollView()
    let emptyLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let keepOpenButton = ScreenshotToolbarButton(symbol: "lock", title: "", target: nil, action: nil)
    let clearButton = ScreenshotToolbarButton(symbol: "trash", title: "", target: nil, action: nil)
    private let divider = NSView()
    private let backButton = ScreenshotShelfPageButton(symbol: "chevron.left")
    private let forwardButton = ScreenshotShelfPageButton(symbol: "chevron.right")
    private let fade = CAGradientLayer()
    /// Called whenever the card row moves.
    var onScroll: () -> Void = {}

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        emptyLabel.alignment = .center
        emptyLabel.font = Design.Text.body.nsFont
        emptyLabel.lineBreakMode = .byTruncatingTail
        countLabel.font = Design.Text.noteDigits.nsFont
        countLabel.alignment = .right
        divider.wantsLayer = true
        keepOpenButton.setButtonType(.pushOnPushOff)
        for button in [keepOpenButton, clearButton] { button.translatesAutoresizingMaskIntoConstraints = true }
        scroll.wantsLayer = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        scroll.layer?.mask = fade
        scroll.onScroll = { [weak self] in
            self?.updateScrollAffordances()
            self?.onScroll()
        }
        backButton.onPress = { [weak self] in self?.scroll.page(by: -1) }
        forwardButton.onPress = { [weak self] in self?.scroll.page(by: 1) }
        for view in [scroll, emptyLabel, divider, countLabel, keepOpenButton, clearButton, backButton, forwardButton] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    /// The bar's rectangle inside the window, excluding the shadow gutters.
    var barRect: CGRect {
        let gutter = Design.ScreenshotShelf.shadowGutter
        return CGRect(x: gutter.left, y: gutter.top, width: max(0, bounds.width - gutter.left - gutter.right),
                      height: max(0, bounds.height - gutter.top - gutter.bottom))
    }

    /// Width taken by the divider, count and the two bar buttons at the trailing end.
    var trailingWidth: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        let count = countLabel.isHidden ? 0 : ceil(countLabel.intrinsicContentSize.width) + shelf.barInset
        return shelf.barInset + 1 + shelf.barInset + count + 2 * Design.ScreenshotEditor.toolbarButtonSize
    }

    /// Window size for a row of `count` cards, or for the empty message when `count` is zero.
    func windowSize(cardCount count: Int) -> CGSize {
        let shelf = Design.ScreenshotShelf.self
        let visible = CGFloat(min(count, shelf.visibleCards))
        let row = count == 0 ? ceil(emptyLabel.intrinsicContentSize.width)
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
        clearButton.frame = CGRect(x: bar.maxX - shelf.barInset - button, y: bar.midY - button / 2, width: button, height: button)
        keepOpenButton.frame = clearButton.frame.offsetBy(dx: -button, dy: 0)
        let countWidth = countLabel.isHidden ? 0 : ceil(countLabel.intrinsicContentSize.width)
        let countHeight = ceil(countLabel.intrinsicContentSize.height)
        countLabel.frame = CGRect(x: keepOpenButton.frame.minX - shelf.barInset - countWidth, y: bar.midY - countHeight / 2,
                                  width: countWidth, height: countHeight)
        let dividerHeight = min(shelf.dividerHeight, bar.height - 2 * shelf.barInset)
        let dividerX = (countLabel.isHidden ? keepOpenButton.frame.minX : countLabel.frame.minX) - shelf.barInset - 1
        divider.frame = CGRect(x: dividerX, y: bar.midY - dividerHeight / 2,
                               width: 1 / (window?.backingScaleFactor ?? 2), height: dividerHeight)
        let inset = shelf.barInset - shelf.ringRoom
        let row = CGRect(x: bar.minX + inset, y: bar.minY + inset,
                         width: max(0, divider.frame.minX - shelf.barInset + shelf.ringRoom - bar.minX - inset),
                         height: max(0, bar.height - 2 * inset))
        scroll.frame = row
        let label = emptyLabel.intrinsicContentSize.height
        emptyLabel.frame = CGRect(x: row.minX, y: row.midY - label / 2, width: row.width, height: label)
        let page = backButton.fittingSize
        let wellMid = row.minY + shelf.ringRoom + shelf.wellInset
            + (shelf.cardSize.height - shelf.wellInset - shelf.captionHeight) / 2
        backButton.frame = CGRect(x: row.minX + shelf.pageButtonMargin, y: wellMid - page.height / 2, width: page.width, height: page.height)
        forwardButton.frame = CGRect(x: row.maxX - shelf.pageButtonMargin - page.width, y: backButton.frame.minY,
                                     width: page.width, height: page.height)
        updateScrollAffordances()
    }

    /// Fades the row's ends and shows a page button only toward content that is out of view.
    func updateScrollAffordances() {
        let back = scroll.canScroll(by: -1)
        let forward = scroll.canScroll(by: 1)
        backButton.isHidden = !back
        forwardButton.isHidden = !forward
        let width = max(1, scroll.bounds.width)
        let edge = min(0.45, Design.ScreenshotShelf.fadeLength / width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = scroll.bounds
        let opaque = NSColor.black.cgColor
        let clear = NSColor.clear.cgColor
        fade.colors = [back ? clear : opaque, opaque, opaque, forward ? clear : opaque]
        fade.locations = [0, NSNumber(value: Double(edge)), NSNumber(value: Double(1 - edge)), 1]
        CATransaction.commit()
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
        countLabel.textColor = theme.inkSecondary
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

/// The card row's scroller: a vertical wheel scrolls sideways, and page buttons move by whole cards.
@MainActor
final class ScreenshotShelfScrollView: NSScrollView {
    var onScroll: () -> Void = {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func boundsChanged() { onScroll() }

    // The fades and page arrows show where more cards are, so the row never shows a scroller. NSCollectionView turns the
    // enclosing scroller back on when it applies a horizontal layout, so the setters are ignored rather than set once.
    override var hasHorizontalScroller: Bool {
        get { false }
        set {}
    }

    override var hasVerticalScroller: Bool {
        get { false }
        set {}
    }

    private var maxOffset: CGFloat { max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width) }

    func canScroll(by direction: Int) -> Bool {
        let x = contentView.bounds.minX
        return direction < 0 ? x > 0.5 : x < maxOffset - 0.5
    }

    override func scrollWheel(with event: NSEvent) {
        // A mouse wheel only reports vertical movement; turn it into sideways movement along the single row.
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { super.scrollWheel(with: event); return }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * Design.ScreenshotShelf.wheelLineStep
        scroll(toOffset: contentView.bounds.minX - step, animated: false)
    }

    /// Moves by the cards that fit in view, keeping one card of overlap for context.
    func page(by direction: Int) {
        let shelf = Design.ScreenshotShelf.self
        let stride = shelf.cardSize.width + shelf.cardSpacing
        let cards = max(1, floor(contentView.bounds.width / stride) - 1)
        scroll(toOffset: contentView.bounds.minX + CGFloat(direction) * cards * stride, animated: true)
    }

    private func scroll(toOffset offset: CGFloat, animated: Bool) {
        let target = CGPoint(x: min(max(0, offset), maxOffset), y: contentView.bounds.minY)
        if animated, !Design.Motion.reduced {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.Motion.standard
                contentView.animator().setBoundsOrigin(target)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reflectScrolledClipView(self.contentView)
                    self.onScroll()
                }
            }
        } else {
            contentView.setBoundsOrigin(target)
            reflectScrolledClipView(contentView)
        }
    }
}

/// A small round button floating over the row's faded end.
@MainActor
private final class ScreenshotShelfPageButton: NSView {
    var onPress: () -> Void = {}
    private let button: ScreenshotToolbarButton

    init(symbol: String) {
        let shelf = Design.ScreenshotShelf.self
        button = ScreenshotToolbarButton(symbol: symbol, title: "", target: nil, action: nil, size: shelf.miniButtonSize,
                                         symbolSize: shelf.miniSymbolSize, cornerRadius: shelf.miniButtonSize / 2)
        super.init(frame: .zero)
        let backing = ScreenshotToolbarSurface(cornerRadius: shelf.miniButtonSize / 2 + shelf.miniBarInset)
        backing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backing)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(press)
        addSubview(button)
        NSLayoutConstraint.activate([
            backing.leadingAnchor.constraint(equalTo: leadingAnchor),
            backing.trailingAnchor.constraint(equalTo: trailingAnchor),
            backing.topAnchor.constraint(equalTo: topAnchor),
            backing.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: shelf.miniBarInset),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -shelf.miniBarInset),
            button.topAnchor.constraint(equalTo: topAnchor, constant: shelf.miniBarInset),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -shelf.miniBarInset)
        ])
        // Sideways scrolling is reachable by wheel, trackpad and arrow keys; the button is a pointer shortcut only.
        button.setAccessibilityElement(false)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func press() { onPress() }
}
