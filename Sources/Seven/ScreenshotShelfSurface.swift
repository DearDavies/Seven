import AppKit
import QuartzCore

/// The shelf bar: the screenshot toolbar's material holding a row of cards, then the count, Keep Open and Clear.
/// Along a side edge the same parts stack into a column, with the count and buttons along the bottom.
@MainActor
final class ScreenshotShelfSurface: ThemedDrawingView {
    let scroll = ScreenshotShelfScrollView()
    let emptyLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    /// Seven's window pin: an outline pin that fills, turns accent and wiggles when the shelf is kept open.
    let keepOpenButton = AnimatedSymbolButton(symbol: "pin", label: L10n.text("screenshotShelf.keepOpen"))
    /// Same plain symbol button as Keep Open: hover only deepens the glyph, with no background.
    let clearButton = SymbolButton(symbol: "trash", label: L10n.text("screenshotShelf.clearContext"))
    let tray = ScreenshotShelfTray()
    /// A column's way to search, beside Keep Open; a row has its magnifier in the tray.
    let searchButton = SymbolButton(symbol: "magnifyingglass", label: L10n.text("screenshotShelf.search"))
    /// While searching, a column shows the field in place of the count, and a row hands it to the tray.
    var searchField: NSView? {
        didSet {
            guard searchField !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if isVertical, let searchField { addSubview(searchField) }
            tray.searchField = isVertical ? nil : searchField
            needsLayout = true
        }
    }
    private let divider = NSView()
    private let backButton = ScreenshotShelfPageButton(symbol: "chevron.left")
    private let forwardButton = ScreenshotShelfPageButton(symbol: "chevron.right")
    private let upButton = ScreenshotShelfPageButton(symbol: "chevron.up")
    private let downButton = ScreenshotShelfPageButton(symbol: "chevron.down")
    private let fade = CAGradientLayer()
    /// Called whenever the card row moves.
    var onScroll: () -> Void = {}
    /// Lays the cards out top to bottom for a side edge.
    var isVertical: Bool { edge.isVertical }
    /// The screen edge the bar belongs to; its tray grows out of the opposite side.
    var edge = ScreenshotShelfPosition.top {
        didSet {
            guard edge != oldValue else { return }
            scroll.isVertical = isVertical
            tray.isVertical = isVertical
            tray.opensLeftward = edge == .right
            let field = searchField
            searchField = nil
            searchField = field
            countLabel.lineBreakMode = isVertical ? .byTruncatingMiddle : .byClipping
            needsLayout = true
        }
    }
    /// Space the view has beyond the bar for the tray.
    var trayRoom: CGFloat = 0 { didSet { if trayRoom != oldValue { needsLayout = true } } }
    private(set) var isTrayOpen = false
    /// Holds the tray and its outline so they come and go as one; hidden while the tray is in.
    private let trayHost = ScreenshotShelfTrayHost()
    private let trayBackdrop = ScreenshotShelfTrayBackdrop()
    private var pageButtons: (back: ScreenshotShelfPageButton, forward: ScreenshotShelfPageButton) {
        isVertical ? (upButton, downButton) : (backButton, forwardButton)
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        emptyLabel.alignment = .center
        emptyLabel.font = Design.Text.body.nsFont
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        countLabel.font = Design.Text.noteDigits.nsFont
        countLabel.alignment = .right
        divider.wantsLayer = true
        for button in [keepOpenButton, clearButton, searchButton] { button.translatesAutoresizingMaskIntoConstraints = true }
        scroll.wantsLayer = true
        scroll.layer?.mask = fade
        scroll.onScroll = { [weak self] in
            self?.updateScrollAffordances()
            self?.onScroll()
        }
        for button in [backButton, upButton] { button.onPress = { [weak self] in self?.scroll.page(by: -1) } }
        for button in [forwardButton, downButton] { button.onPress = { [weak self] in self?.scroll.page(by: 1) } }
        for view in [scroll, emptyLabel, divider, countLabel, keepOpenButton, clearButton, searchButton, backButton, forwardButton, upButton,
                     downButton, trayHost] {
            addSubview(view)
        }
        trayHost.wantsLayer = true
        trayHost.isHidden = true
        trayHost.addSubview(trayBackdrop)
        trayHost.addSubview(tray)
    }

    required init?(coder: NSCoder) { nil }

    /// The bar's rectangle inside the window, excluding the shadow gutters.
    var barRect: CGRect {
        let gutter = Design.ScreenshotShelf.shadowGutter
        let across = isVertical ? trayRoom : 0
        return CGRect(x: gutter.left + (edge == .right ? across : 0), y: gutter.top,
                      width: max(0, bounds.width - gutter.left - gutter.right - across),
                      height: max(0, bounds.height - gutter.top - gutter.bottom - trayRoom + across))
    }

    // MARK: Tray

    static func trayRoom(for edge: ScreenshotShelfPosition) -> CGFloat {
        edge.isVertical ? ScreenshotShelfTray.Token.columnDepth : ScreenshotShelfTray.Token.rowDepth
    }

    /// What the tray may not reach at each end of the bar: the bar's own corner and the hollow one beside the tray.
    private static let trayEndRoom = 2 * (Design.ScreenshotShelf.barRadius + ScreenshotShelfTray.Token.radius)

    /// The bar length that shows every group at once.
    var fullTrayLength: CGFloat {
        let gutter = Design.ScreenshotShelf.shadowGutter
        return tray.fullLength + Self.trayEndRoom + (isVertical ? gutter.top + gutter.bottom : gutter.left + gutter.right)
    }

    /// Where the tray is while it is out, in the view's coordinates; empty while it is in, so the pointer meets nothing there.
    var trayRect: CGRect { isTrayOpen ? openTrayRect : .zero }

    /// Where the tray sits once out.
    private var openTrayRect: CGRect {
        let token = ScreenshotShelfTray.Token.self
        let bar = barRect
        let open = max(0, min(tray.fullLength, (isVertical ? bar.height : bar.width) - Self.trayEndRoom))
        // On whole points, so the groups' names do not land between pixels and shift as the tabs are rebuilt.
        guard isVertical else { return CGRect(x: (bar.midX - open / 2).rounded(), y: bar.maxY, width: open, height: token.rowDepth) }
        let depth = token.columnDepth
        return CGRect(x: edge == .right ? bar.minX - depth : bar.maxX, y: (bar.midY - open / 2).rounded(), width: depth, height: open)
    }

    /// Brings the tray out whole, or takes it in. Coming out it swells from the bar like something thick: a narrow bulge
    /// pushes out on a slightly overshooting spring, widens a moment later through a wide neck, and its groups then pop in
    /// one after another. Going in, the groups fade at once and the shape draws back. Only the small outline is drawn
    /// again as it moves; the groups move on their layers.
    func setTrayOpen(_ open: Bool, animated: Bool) {
        guard open != isTrayOpen else {
            if !animated { settleTray() }
            return
        }
        isTrayOpen = open
        tray.isOpen = open
        placeTray()
        guard animated, window != nil else { settleTray(); return }
        trayHost.isHidden = false
        trayFrom = trayShape
        trayStartTime = CACurrentMediaTime()
        if trayLink == nil {
            let link = displayLink(target: self, selector: #selector(stepTray))
            link.add(to: .main, forMode: .common)
            trayLink = link
        }
        if open { popTrayParts() } else { fadeTrayParts() }
        stepTray()
    }

    /// How far out the tray is now: across the edge it grows from, and along it.
    private var trayShape: (depth: CGFloat, length: CGFloat) = (0, 0)
    private var trayFrom: (depth: CGFloat, length: CGFloat) = (0, 0)
    private var trayStartTime: CFTimeInterval = 0
    private var trayLink: CADisplayLink?

    @objc private func stepTray() {
        let token = ScreenshotShelfTray.Token.self
        let time = CACurrentMediaTime() - trayStartTime
        let done: Bool
        if isTrayOpen {
            let depth = Self.spring(time, response: token.showResponse, damping: token.showDamping)
            let length = Self.spring(max(0, time - token.lengthLag), response: token.lengthResponse, damping: token.showDamping)
            trayShape = (trayFrom.depth + (1 - trayFrom.depth) * depth, trayFrom.length + (1 - trayFrom.length) * length)
            done = time >= token.showSettle
        } else {
            // Accelerating away, the length a little ahead of the depth so it ends as a small bead.
            let progress = min(1, time / token.hideDuration)
            let eased = progress * progress
            let length = min(1, eased * 1.25)
            trayShape = (trayFrom.depth * (1 - eased), trayFrom.length * (1 - length))
            done = progress >= 1
        }
        if done { settleTray() } else { drawTrayShape() }
    }

    /// A damped spring from 0 to 1 at `time` seconds; below critical damping it passes 1 a little and comes back.
    private static func spring(_ time: CFTimeInterval, response: Double, damping: Double) -> CGFloat {
        guard time > 0 else { return 0 }
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let ringing = omega * (1 - damping * damping).squareRoot()
        return CGFloat(1 - exp(-decay * time) * (cos(ringing * time) + decay / ringing * sin(ringing * time)))
    }

    /// The groups pop in one after another, once the shape is mostly out.
    private func popTrayParts() {
        let token = ScreenshotShelfTray.Token.self
        tray.layer?.removeAllAnimations()
        tray.layer?.opacity = 1
        let now = CACurrentMediaTime()
        // From the middle outward, following the shape as it widens.
        let middle = CGPoint(x: tray.bounds.midX, y: tray.bounds.midY)
        let parts = tray.visibleParts.sorted {
            let first = $0.convert($0.bounds, to: tray), second = $1.convert($1.bounds, to: tray)
            return isVertical ? abs(first.midY - middle.y) < abs(second.midY - middle.y)
                : abs(first.midX - middle.x) < abs(second.midX - middle.x)
        }
        for (index, part) in parts.enumerated() {
            guard let layer = part.layer else { continue }
            let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
            var small = CATransform3DMakeTranslation(center.x, center.y, 0)
            small = CATransform3DScale(small, token.partScale, token.partScale, 1)
            small = CATransform3DTranslate(small, -center.x, -center.y, 0)
            let grow = CASpringAnimation(perceptualDuration: token.partDuration, bounce: token.partBounce)
            grow.keyPath = "transform"
            grow.fromValue = NSValue(caTransform3D: small)
            grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            grow.duration = grow.settlingDuration
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = token.partFade
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for animation in [grow, fade] as [CAAnimation] {
                animation.beginTime = now + token.partDelay + Double(index) * token.partStagger
                animation.fillMode = .backwards
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAllAnimations()
            layer.opacity = 1
            layer.transform = CATransform3DIdentity
            layer.add(grow, forKey: "pop")
            layer.add(fade, forKey: "popFade")
            CATransaction.commit()
        }
    }

    private func fadeTrayParts() {
        guard let layer = tray.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = ScreenshotShelfTray.Token.partHideFade
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    /// Ends any motion and leaves the tray out in full, or hidden.
    private func settleTray() {
        trayLink?.invalidate()
        trayLink = nil
        trayShape = isTrayOpen ? (1, 1) : (0, 0)
        trayHost.isHidden = !isTrayOpen
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tray.layer?.removeAllAnimations()
        tray.layer?.opacity = 1
        if !isTrayOpen {
            for part in tray.visibleParts { part.layer?.removeAllAnimations() }
        }
        CATransaction.commit()
        drawTrayShape()
    }

    func placeTray() {
        tray.arrange(length: max(0, (isVertical ? barRect.height : barRect.width) - Self.trayEndRoom))
        trayHost.frame = bounds
        tray.frame = openTrayRect
        drawTrayShape()
    }

    /// Draws the outline at its present size, in a backdrop just big enough for it and its lift.
    private func drawTrayShape() {
        let token = ScreenshotShelfTray.Token.self
        let open = openTrayRect, bar = barRect, hairline = self.hairline
        let shape = trayShape
        let along = token.startLength + (1 - token.startLength) * shape.length
        let rect: CGRect
        if isVertical {
            let depth = open.width * shape.depth, length = open.height * along
            rect = CGRect(x: edge == .right ? open.maxX - depth : open.minX, y: open.midY - length / 2, width: depth, height: length)
        } else {
            let depth = open.height * shape.depth, length = open.width * along
            rect = CGRect(x: open.midX - length / 2, y: open.minY, width: length, height: depth)
        }
        let radius = token.radius
        let hollow = radius * (1 + token.neckSwell * (1 - min(1, shape.length)))
        // Room for the widest neck and the lift around the full tray.
        let room = radius * (1 + token.neckSwell) + Design.ScreenshotEditor.toolbarShadowBlur
        let frame = open.insetBy(dx: -room, dy: -room).intersection(bounds).integral
        trayBackdrop.frame = frame
        var shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        let outline = ScreenshotShelfGeometry.trayOutline(rect, edge: edge, radius: radius, hollow: hollow)
        trayBackdrop.outline = outline.copy(using: &shift)
        // Only past the bar's own edge line, which the tray's fill covers where the two meet.
        let reach: CGRect = switch edge {
        case .top, .manual: CGRect(x: frame.minX, y: bar.maxY - hairline, width: frame.width, height: frame.maxY - bar.maxY + hairline)
        case .left: CGRect(x: bar.maxX - hairline, y: frame.minY, width: frame.maxX - bar.maxX + hairline, height: frame.height)
        case .right: CGRect(x: frame.minX, y: frame.minY, width: bar.minX + hairline - frame.minX, height: frame.height)
        }
        trayBackdrop.reach = reach.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { setTrayOpen(false, animated: false) }
    }

    /// Width taken by the divider and the narrow control column at the trailing end of a row.
    var trailingWidth: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        return shelf.barInset + 1 + shelf.barInset + controlColumnWidth
    }

    /// The two buttons stacked over the count; as wide as the wider of a button and the count.
    private var controlColumnWidth: CGFloat {
        let count = countLabel.isHidden ? 0 : ceil(countLabel.intrinsicContentSize.width)
        return max(Design.ScreenshotEditor.toolbarButtonSize, count)
    }

    /// Height taken by the divider and the count and button line at the bottom of a column.
    private var trailingHeight: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        return shelf.barInset + 1 + shelf.barInset + Design.ScreenshotEditor.toolbarButtonSize
    }

    /// The most whole cards a column of `length` points holds, including the bar's own insets and controls.
    func cardsFitting(columnLength length: CGFloat) -> Int {
        let shelf = Design.ScreenshotShelf.self
        let gutter = shelf.shadowGutter
        let fixed = gutter.top + gutter.bottom + 2 * shelf.barInset + trailingHeight
        let stride = shelf.cardSize.height + shelf.cardSpacing
        return max(1, Int(floor((length - fixed + shelf.cardSpacing) / stride)))
    }

    /// Window size for `count` cards, at most `limit` of them in view, or for the empty message when `count` is zero.
    /// Cards sit one inset from the bar's edges and from the divider, the same as their spacing.
    func windowSize(cardCount count: Int, limit: Int = Design.ScreenshotShelf.visibleCards) -> CGSize {
        let shelf = Design.ScreenshotShelf.self
        let visible = CGFloat(min(count, limit))
        let gutter = shelf.shadowGutter
        let width: CGFloat
        let height: CGFloat
        if isVertical {
            let cards = count == 0 ? shelf.cardSize.height : visible * shelf.cardSize.height + (visible - 1) * shelf.cardSpacing
            width = 2 * shelf.barInset + shelf.cardSize.width
            height = shelf.barInset + cards + trailingHeight + shelf.barInset
        } else {
            let cards = count == 0 ? ceil(emptyLabel.intrinsicContentSize.width)
                : visible * shelf.cardSize.width + (visible - 1) * shelf.cardSpacing
            width = shelf.barInset + cards + trailingWidth + shelf.barInset
            height = 2 * shelf.barInset + shelf.cardSize.height
        }
        return CGSize(width: ceil(width + gutter.left + gutter.right), height: ceil(height + gutter.top + gutter.bottom))
    }

    override func layout() {
        super.layout()
        searchButton.isHidden = !isVertical
        if isVertical { layoutColumn() } else { layoutRow() }
        for button in [backButton, forwardButton, upButton, downButton] { button.isHidden = true }
        placeTray()
        needsDisplay = true
        updateScrollAffordances()
    }

    /// Cards leading; after a card-high divider, Keep Open and Clear stack down from the thumbnails' top edge
    /// and the count sits on the cards' caption line.
    private func layoutRow() {
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect
        let button = Design.ScreenshotEditor.toolbarButtonSize
        let card = CGRect(x: bar.minX + shelf.barInset, y: bar.minY + shelf.barInset,
                          width: shelf.cardSize.width, height: shelf.cardSize.height)
        let well = ScreenshotShelfTile.wellRect(in: CGRect(origin: .zero, size: shelf.cardSize))
        let column = CGRect(x: bar.maxX - shelf.barInset - controlColumnWidth, y: card.minY,
                            width: controlColumnWidth, height: card.height)
        // The glyph, not the button's hit area, lines up with the top of the thumbnails.
        let glyphInset = (button - Design.Icon.action) / 2
        keepOpenButton.frame = CGRect(x: column.midX - button / 2, y: card.minY + well.minY - glyphInset,
                                      width: button, height: button)
        clearButton.frame = keepOpenButton.frame.offsetBy(dx: 0, dy: button)
        let countHeight = ceil(countLabel.intrinsicContentSize.height)
        countLabel.alignment = .center
        countLabel.frame = CGRect(x: column.minX, y: card.minY + well.maxY + (card.height - well.maxY - countHeight) / 2,
                                  width: column.width, height: countHeight)
        divider.frame = CGRect(x: column.minX - shelf.barInset - hairline, y: card.minY, width: hairline, height: card.height)
        let inset = shelf.barInset - shelf.ringRoom
        let row = CGRect(x: bar.minX + inset, y: bar.minY + inset,
                         width: max(0, divider.frame.minX - shelf.barInset + shelf.ringRoom - bar.minX - inset),
                         height: max(0, bar.height - 2 * inset))
        scroll.frame = row
        let label = emptyLabel.sizeThatFits(CGSize(width: row.width, height: .greatestFiniteMagnitude)).height
        emptyLabel.frame = CGRect(x: row.minX, y: row.midY - label / 2, width: row.width, height: label)
        let page = backButton.fittingSize
        let wellMid = row.minY + shelf.ringRoom + shelf.wellInset
            + (shelf.cardSize.height - shelf.wellInset - shelf.captionHeight) / 2
        backButton.frame = CGRect(x: row.minX + shelf.pageButtonMargin, y: wellMid - page.height / 2, width: page.width, height: page.height)
        forwardButton.frame = CGRect(x: row.maxX - shelf.pageButtonMargin - page.width, y: backButton.frame.minY,
                                     width: page.width, height: page.height)
    }

    /// Cards top to bottom; a full-width divider, then the count leading and the two buttons trailing.
    private func layoutColumn() {
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect
        let button = Design.ScreenshotEditor.toolbarButtonSize
        clearButton.frame = CGRect(x: bar.maxX - shelf.barInset - button, y: bar.maxY - shelf.barInset - button,
                                   width: button, height: button)
        keepOpenButton.frame = clearButton.frame.offsetBy(dx: -button, dy: 0)
        searchButton.frame = keepOpenButton.frame.offsetBy(dx: -button, dy: 0)
        let countHeight = ceil(countLabel.intrinsicContentSize.height)
        countLabel.alignment = .left
        let line = CGRect(x: bar.minX + shelf.barInset, y: clearButton.frame.minY,
                          width: max(0, searchButton.frame.minX - shelf.barInset - bar.minX - shelf.barInset), height: button)
        countLabel.frame = CGRect(x: line.minX, y: line.midY - countHeight / 2, width: line.width, height: countHeight)
        // Searching, the field takes the line up to Keep Open, and the count and magnifier give way.
        countLabel.isHidden = searchField != nil || countLabel.stringValue.isEmpty
        searchButton.isHidden = searchField != nil
        if let searchField {
            let height = ScreenshotShelfTray.Token.tabHeight
            searchField.frame = CGRect(x: line.minX, y: line.midY - height / 2,
                                       width: max(0, keepOpenButton.frame.minX - Design.Space.xs - line.minX), height: height)
        }
        divider.frame = CGRect(x: bar.minX + shelf.barInset, y: clearButton.frame.minY - shelf.barInset - 1,
                               width: max(0, bar.width - 2 * shelf.barInset), height: hairline)
        let inset = shelf.barInset - shelf.ringRoom
        let column = CGRect(x: bar.minX + inset, y: bar.minY + inset, width: max(0, bar.width - 2 * inset),
                            height: max(0, divider.frame.minY - shelf.barInset + shelf.ringRoom - bar.minY - inset))
        scroll.frame = column
        let labelWidth = column.width - 2 * shelf.barInset
        let label = emptyLabel.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height
        emptyLabel.frame = CGRect(x: column.minX + shelf.barInset, y: column.midY - label / 2, width: labelWidth, height: label)
        let page = upButton.fittingSize
        upButton.frame = CGRect(x: column.midX - page.width / 2, y: column.minY + shelf.pageButtonMargin,
                                width: page.width, height: page.height)
        downButton.frame = CGRect(x: upButton.frame.minX, y: column.maxY - shelf.pageButtonMargin - page.height,
                                  width: page.width, height: page.height)
    }

    private var hairline: CGFloat { 1 / (window?.backingScaleFactor ?? 2) }

    /// Shows Keep Open the way Seven's other windows show pinning.
    func setKeepOpen(_ on: Bool, animated: Bool) {
        keepOpenButton.setSymbol(on ? "pin.fill" : "pin", animated: animated)
        if animated, on { keepOpenButton.wiggle() }
        keepOpenButton.setThemeTint(on ? .accent : .inkSecondary)
        keepOpenButton.setAccessibilityValue(L10n.text(on ? "pinned" : "unpinned"))
    }

    /// Fades the row's ends and shows a page button only toward content that is out of view.
    func updateScrollAffordances() {
        let back = scroll.canScroll(by: -1)
        let forward = scroll.canScroll(by: 1)
        let buttons = pageButtons
        buttons.back.isHidden = !back
        buttons.forward.isHidden = !forward
        let length = max(1, isVertical ? scroll.bounds.height : scroll.bounds.width)
        let edge = min(0.45, Design.ScreenshotShelf.fadeLength / length)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = scroll.bounds
        if isVertical {
            // Unit coordinates follow the layer's geometry, so the start sits on the column's visual top either way.
            let flipped = scroll.layer?.contentsAreFlipped() == true
            fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
            fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        } else {
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
        }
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
        let barBody = RoundedRectPath.make(bar, cornerRadius: radius)
        let body = barBody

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
        // The inner half of a line twice as wide stays inside the outline.
        context.addPath(body)
        context.clip()
        context.addPath(body)
        context.setStrokeColor(theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).cgColor)
        context.setLineWidth(2 * width)
        context.strokePath()
    }
}

/// The card row's scroller: a vertical wheel scrolls a row sideways, and page buttons move by whole cards.
@MainActor
final class ScreenshotShelfScrollView: NSScrollView {
    var onScroll: () -> Void = {}
    /// A side-edge column scrolls up and down; a row scrolls sideways.
    var isVertical = false {
        didSet {
            horizontalScrollElasticity = isVertical ? .none : .allowed
            verticalScrollElasticity = isVertical ? .allowed : .none
        }
    }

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
    // enclosing scroller back on when it applies a layout, so the setters are ignored rather than set once.
    override var hasHorizontalScroller: Bool {
        get { false }
        set {}
    }

    override var hasVerticalScroller: Bool {
        get { false }
        set {}
    }

    private var offset: CGFloat { isVertical ? contentView.bounds.minY : contentView.bounds.minX }

    private var maxOffset: CGFloat {
        guard let document = documentView?.frame else { return 0 }
        return max(0, isVertical ? document.height - contentView.bounds.height : document.width - contentView.bounds.width)
    }

    func canScroll(by direction: Int) -> Bool {
        direction < 0 ? offset > 0.5 : offset < maxOffset - 0.5
    }

    override func scrollWheel(with event: NSEvent) {
        // A mouse wheel only reports vertical movement; turn it into sideways movement along a single row.
        guard !isVertical, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { super.scrollWheel(with: event); return }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * Design.ScreenshotShelf.wheelLineStep
        scroll(toOffset: contentView.bounds.minX - step, animated: false)
    }

    /// Moves by the cards that fit in view, keeping one card of overlap for context.
    func page(by direction: Int) {
        let shelf = Design.ScreenshotShelf.self
        let card = isVertical ? shelf.cardSize.height : shelf.cardSize.width
        let stride = card + shelf.cardSpacing
        let length = isVertical ? contentView.bounds.height : contentView.bounds.width
        let cards = max(1, floor(length / stride) - 1)
        scroll(toOffset: offset + CGFloat(direction) * cards * stride, animated: true)
    }

    func nudge(by distance: CGFloat) { scroll(toOffset: offset + distance, animated: false) }

    private func scroll(toOffset value: CGFloat, animated: Bool) {
        let clamped = min(max(0, value), maxOffset)
        let target = isVertical ? CGPoint(x: contentView.bounds.minX, y: clamped) : CGPoint(x: clamped, y: contentView.bounds.minY)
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

/// Holds the tray and its outline; only the tray's own parts take the pointer.
@MainActor
final class ScreenshotShelfTrayHost: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit is ScreenshotShelfTrayBackdrop ? nil : hit
    }
}

/// The tray's outline with the bar's lift and edge, in a view only as big as the tray, so drawing it as it moves stays cheap.
@MainActor
final class ScreenshotShelfTrayBackdrop: ThemedDrawingView {
    var outline: CGPath? { didSet { needsDisplay = true } }
    /// The part of the view the outline may show in: past the bar, so neither the lift nor the edge falls on it.
    var reach = CGRect.zero { didSet { if reach != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let outline, !outline.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.clip(to: reach)
        context.saveGState()
        let shadow = NSColor.black.withAlphaComponent(Design.ScreenshotEditor.toolbarShadowOpacity)
        context.setShadow(offset: Design.ScreenshotEditor.toolbarShadowOffset,
                          blur: Design.ScreenshotEditor.toolbarShadowBlur, color: shadow.cgColor)
        context.addPath(outline)
        context.setFillColor(theme.surfaceRaised.cgColor)
        context.fillPath()
        context.restoreGState()
        let width = 1 / (window?.backingScaleFactor ?? 2)
        // The inner half of a line twice as wide stays inside the outline, as on the bar.
        context.addPath(outline)
        context.clip()
        context.addPath(outline)
        context.setStrokeColor(theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).cgColor)
        context.setLineWidth(2 * width)
        context.strokePath()
    }
}
