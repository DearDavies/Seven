import AppKit
import QuartzCore

/// The shelf bar: the screenshot toolbar's material holding a row of cards over a line with the search field and the
/// groups leading and the count, Settings, Keep Open and Clear trailing. Along a side edge the cards stack into a column
/// between a top line with the current group and the search field and a bottom line with the count and the buttons.
@MainActor
final class ScreenshotShelfSurface: ThemedDrawingView {
    let scroll = ScreenshotShelfScrollView()
    let emptyLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    /// Seven's window pin: an outline pin that fills, turns accent and wiggles when the shelf is kept open.
    let keepOpenButton = AnimatedSymbolButton(symbol: "pin", label: L10n.text("screenshotShelf.keepOpen"))
    /// Same plain symbol button as Keep Open: hover only deepens the glyph, with no background.
    let clearButton = SymbolButton(symbol: "trash", label: L10n.text("screenshotShelf.clearContext"))
    /// Opens the shelf's own page in Settings.
    let settingsButton = SymbolButton(symbol: "switch.2", label: L10n.text("screenshotShelf.openSettings"))
    let tray = ScreenshotShelfTray()
    /// The cards' search field, which the tray keeps on its line.
    var searchField: NSView? {
        didSet {
            guard searchField !== oldValue else { return }
            tray.searchField = searchField
            needsLayout = true
        }
    }
    /// On the clothesline the same horizontal controls float alone above the rope.
    var floatsAboveLine = false {
        didSet {
            guard floatsAboveLine != oldValue else { return }
            for view in [scroll, emptyLabel, divider] { view.isHidden = floatsAboveLine }
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Widest count text the floating bar reserves space for, so switching groups or searching never shifts it.
    var reservedCountText: String? {
        didSet {
            guard reservedCountText != oldValue else { return }
            countSizingLabel.stringValue = reservedCountText ?? ""
            needsLayout = true
        }
    }

    private let countSizingLabel = NSTextField(labelWithString: "")
    private var fullCountText = ""
    private var compactCountText = ""

    /// Sets the localized count text and a digits-only fallback for narrow side columns where the full text clips.
    func setCountText(_ full: String, compact: String) {
        fullCountText = full
        compactCountText = compact
        countLabel.stringValue = full
        needsLayout = true
    }

    static var floatingHeight: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        return shelf.shadowGutter.top + 2 * shelf.lineEdgeInset + Design.ScreenshotEditor.toolbarButtonSize + shelf.shadowGutter.bottom
    }

    /// Above the bottom line; a column has a second one under its top line.
    private let divider = NSView()
    private let topDivider = NSView()
    private let backButton = ScreenshotShelfPageButton(symbol: "chevron.left")
    private let forwardButton = ScreenshotShelfPageButton(symbol: "chevron.right")
    private let upButton = ScreenshotShelfPageButton(symbol: "chevron.up")
    private let downButton = ScreenshotShelfPageButton(symbol: "chevron.down")
    private let fade = CAGradientLayer()
    /// Called whenever the card row moves.
    var onScroll: () -> Void = {}
    /// Current standard card size; defaults to `Design.ScreenshotShelf.cardSize` and scales when dragged.
    var cardSize = Design.ScreenshotShelf.cardSize {
        didSet {
            guard cardSize != oldValue else { return }
            scroll.cardSize = cardSize
            needsLayout = true
        }
    }
    /// Whether the main-axis edges can be dragged to show more or fewer cards.
    var allowsCountResizing = false {
        didSet {
            guard allowsCountResizing != oldValue else { return }
            updateTrackingAreas()
            if !allowsCountResizing && !allowsCardResizing { clearResizeCursor() }
        }
    }
    /// Whether the inward cross-axis edge can be dragged to scale the cards themselves.
    var allowsCardResizing = false {
        didSet {
            guard allowsCardResizing != oldValue else { return }
            updateTrackingAreas()
            if !allowsCountResizing && !allowsCardResizing { clearResizeCursor() }
        }
    }
    /// Active edge while a resize drag is underway, so leaving the narrow edge strip keeps the resize cursor.
    var activeResizeEdge: ScreenshotShelfGeometry.ResizeEdge?
    var isResizing: Bool { activeResizeEdge != nil }
    private var pointerTrackingArea: NSTrackingArea?
    private var hoveredResizeEdge: ScreenshotShelfGeometry.ResizeEdge?
    /// Lays the cards out top to bottom for a side edge.
    var isVertical: Bool { edge.isVertical }
    /// The screen edge the bar belongs to.
    var edge = ScreenshotShelfPosition.top {
        didSet {
            guard edge != oldValue else { return }
            scroll.isVertical = isVertical
            tray.isVertical = isVertical
            topDivider.isHidden = !hasTopLine
            updateTrackingAreas()
            needsLayout = true
        }
    }
    /// False for the compact bar: no groups or search, and a column loses its top line.
    var showsTray = true {
        didSet {
            tray.isHidden = !showsTray
            topDivider.isHidden = !hasTopLine
            needsLayout = true
        }
    }
    private var hasTopLine: Bool { isVertical && showsTray }
    /// Where a column's cards start when it has no top line, as a row's do.
    private static var plainTop: CGFloat { Design.ScreenshotShelf.barInset }
    private var topHeight: CGFloat { hasTopLine ? Self.lineHeight : Self.plainTop }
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
        countLabel.lineBreakMode = .byClipping
        countSizingLabel.font = Design.Text.noteDigits.nsFont
        countSizingLabel.lineBreakMode = .byClipping
        for line in [divider, topDivider] { line.wantsLayer = true }
        topDivider.isHidden = true
        for button in [settingsButton, keepOpenButton, clearButton] { button.translatesAutoresizingMaskIntoConstraints = true }
        scroll.wantsLayer = true
        scroll.layer?.mask = fade
        scroll.onScroll = { [weak self] in
            self?.updateScrollAffordances()
            self?.onScroll()
        }
        for button in [backButton, upButton] { button.onPress = { [weak self] in self?.scroll.page(by: -1) } }
        for button in [forwardButton, downButton] { button.onPress = { [weak self] in self?.scroll.page(by: 1) } }
        for view in [scroll, emptyLabel, divider, topDivider, countLabel, settingsButton, keepOpenButton, clearButton, tray, backButton, forwardButton,
                     upButton, downButton] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { nil }

    /// The bar's rectangle inside the window, excluding the shadow gutters.
    var barRect: CGRect {
        let gutter = Design.ScreenshotShelf.shadowGutter
        return CGRect(x: gutter.left, y: gutter.top, width: max(0, bounds.width - gutter.left - gutter.right),
                      height: max(0, bounds.height - gutter.top - gutter.bottom))
    }

    /// The floating shadow can overlap a peg. Only the visible bar takes clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if floatsAboveLine, !barRect.contains(convert(point, from: superview)) { return nil }
        return super.hitTest(point)
    }

    func resizeTargets() -> [ScreenshotShelfGeometry.ResizeTarget] {
        guard (allowsCountResizing || allowsCardResizing), !floatsAboveLine else { return [] }
        let shelf = Design.ScreenshotShelf.self
        return ScreenshotShelfGeometry.resizeTargets(
            barRect: barRect,
            position: edge,
            allowsCountResize: allowsCountResizing,
            allowsCardResize: allowsCardResizing,
            outerInset: shelf.resizeOuterInset,
            horizontalInnerInset: shelf.resizeInnerInset,
            verticalInnerInset: shelf.resizeVerticalInnerInset
        )
    }

    func resizeTarget(at point: CGPoint) -> ScreenshotShelfGeometry.ResizeTarget? {
        resizeTargets().first { $0.rect.contains(point) }
    }

    func resizeCursor(for edge: ScreenshotShelfGeometry.ResizeEdge) -> NSCursor {
        edge.isHorizontal ? ScreenshotEditCursor.horizontal.cursor : ScreenshotEditCursor.vertical.cursor
    }

    func clearResizeCursor() {
        guard hoveredResizeEdge != nil || activeResizeEdge != nil else { return }
        hoveredResizeEdge = nil
        activeResizeEdge = nil
        NSCursor.arrow.set()
    }

    /// Updates the pointer cursor across the whole bar so leaving an edge strip immediately restores the arrow over buttons and cards.
    func updatePointerCursor(atWindowPoint windowPoint: CGPoint) {
        if let active = activeResizeEdge {
            resizeCursor(for: active).set()
            return
        }
        let local = convert(windowPoint, from: nil)
        if let target = resizeTarget(at: local) {
            hoveredResizeEdge = target.edge
            resizeCursor(for: target.edge).set()
            return
        }
        let wasHoveringEdge = hoveredResizeEdge != nil
        hoveredResizeEdge = nil
        if isOverTextInput(at: local) {
            if wasHoveringEdge { NSCursor.arrow.set() }
            return
        }
        NSCursor.arrow.set()
    }

    private func isOverTextInput(at localPoint: CGPoint) -> Bool {
        if let searchField, !searchField.isHidden, convert(searchField.bounds, from: searchField).contains(localPoint) {
            return true
        }
        guard let hit = hitTest(convert(localPoint, to: superview)) else { return false }
        return hit is NSTextView || hit is ScreenshotShelfNameField || hit is NSSearchField
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
        pointerTrackingArea = nil
        guard !floatsAboveLine, allowsCountResizing || allowsCardResizing else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === pointerTrackingArea {
            updatePointerCursor(atWindowPoint: event.locationInWindow)
            return
        }
        super.mouseEntered(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if allowsCountResizing || allowsCardResizing {
            updatePointerCursor(atWindowPoint: event.locationInWindow)
            return
        }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === pointerTrackingArea {
            hoveredResizeEdge = nil
            if !isResizing { NSCursor.arrow.set() }
            return
        }
        super.mouseExited(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if event.trackingArea === pointerTrackingArea {
            updatePointerCursor(atWindowPoint: event.locationInWindow)
            return
        }
        super.cursorUpdate(with: event)
    }

    // MARK: Lines

    /// Where the groups are, in the view's coordinates.
    var trayRect: CGRect { convert(tray.bounds, from: tray) }

    /// The row length that shows every group along with the count and the three buttons.
    var fullLineLength: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        let gutter = shelf.shadowGutter
        // The compact row keeps its controls in a column at the end, so it needs no room along a line.
        guard showsTray else { return 0 }
        let groups = tray.fullLength + Design.Space.s
        return gutter.left + gutter.right + 2 * shelf.lineInset + groups + controlsWidth
    }

    /// The count and the three buttons at the end of a row's line.
    private var controlsWidth: CGFloat {
        let intrinsic = countLabel.isHidden ? 0 : ceil(countLabel.intrinsicContentSize.width)
        let reserved = floatsAboveLine && !(reservedCountText ?? "").isEmpty ? ceil(countSizingLabel.intrinsicContentSize.width) : 0
        let label = max(intrinsic, reserved)
        let count = label > 0 ? label + 2 * Design.Space.xxs + Design.Space.xs : 0
        return count + 3 * Design.ScreenshotEditor.toolbarButtonSize
    }

    /// Height of a line of buttons and its divider, from the bar's edge to where the cards begin.
    static var lineHeight: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        return shelf.lineEdgeInset + Design.ScreenshotEditor.toolbarButtonSize + shelf.lineGap + 1 + shelf.lineGap
    }

    /// The most whole cards a column of `length` points holds, including the bar's own insets and controls.
    func cardsFitting(columnLength length: CGFloat) -> Int {
        let shelf = Design.ScreenshotShelf.self
        let gutter = shelf.shadowGutter
        let fixed = gutter.top + gutter.bottom + topHeight + Self.lineHeight
        let stride = cardSize.height + shelf.cardSpacing
        return max(1, Int(floor((length - fixed + shelf.cardSpacing) / stride)))
    }

    /// Fixed width along a horizontal bar outside the cards themselves, including shadow gutters and controls.
    private var horizontalFixedWidth: CGFloat {
        let shelf = Design.ScreenshotShelf.self
        let gutter = shelf.shadowGutter
        let controls = showsTray ? 0 : controlColumnLength
        return gutter.left + gutter.right + 2 * shelf.barInset + controls
    }

    /// The most whole cards a horizontal bar of `length` points holds, including its insets, controls and shadow gutters.
    func cardsFitting(rowLength length: CGFloat) -> Int {
        let shelf = Design.ScreenshotShelf.self
        let stride = cardSize.width + shelf.cardSpacing
        return max(1, Int(floor((length - horizontalFixedWidth + shelf.cardSpacing) / stride)))
    }

    /// The fewest whole cards whose horizontal bar is at least `length` points wide.
    func cardsCovering(rowLength length: CGFloat) -> Int {
        let shelf = Design.ScreenshotShelf.self
        let stride = cardSize.width + shelf.cardSpacing
        return max(1, Int(ceil((length - horizontalFixedWidth + shelf.cardSpacing) / stride)))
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
            let cards = count == 0 ? cardSize.height : visible * cardSize.height + (visible - 1) * shelf.cardSpacing
            width = 2 * shelf.barInset + cardSize.width
            height = topHeight + cards + Self.lineHeight
        } else {
            let cards = count == 0 ? ceil(emptyLabel.intrinsicContentSize.width)
                : visible * cardSize.width + (visible - 1) * shelf.cardSpacing
            if showsTray {
                width = shelf.barInset + cards + shelf.barInset
                height = shelf.barInset + cardSize.height + Self.lineHeight
            } else {
                width = shelf.barInset + cards + controlColumnLength + shelf.barInset
                height = 2 * shelf.barInset + cardSize.height
            }
        }
        return CGSize(width: ceil(width + gutter.left + gutter.right), height: ceil(height + gutter.top + gutter.bottom))
    }

    override func layout() {
        super.layout()
        if isVertical { layoutColumn() } else if showsTray { layoutRow() } else { layoutCompactRow() }
        for button in [backButton, forwardButton, upButton, downButton] { button.isHidden = true }
        needsDisplay = true
        if !floatsAboveLine {
            scroll.clampOffset()
            updateScrollAffordances()
        }
    }

    /// The line of buttons along the bar's bottom edge: Clear at the trailing end, then Keep Open and Settings.
    private func bottomLine() -> CGRect {
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect
        let defaultButton = Design.ScreenshotEditor.toolbarButtonSize
        let lineWidth = max(0, bar.width - 2 * shelf.lineInset)
        let button = isVertical && lineWidth < 130 ? max(Design.Icon.action + 8, defaultButton - 4) : defaultButton
        let line = CGRect(x: bar.minX + shelf.lineInset, y: bar.maxY - shelf.lineEdgeInset - defaultButton,
                          width: lineWidth, height: defaultButton)
        let buttonY = line.minY + ((defaultButton - button) / 2).rounded()
        clearButton.frame = CGRect(x: line.maxX - button, y: buttonY, width: button, height: button)
        keepOpenButton.frame = clearButton.frame.offsetBy(dx: -button, dy: 0)
        settingsButton.frame = keepOpenButton.frame.offsetBy(dx: -button, dy: 0)
        divider.frame = CGRect(x: bar.minX + shelf.barInset, y: line.minY - shelf.lineGap - hairline,
                               width: max(0, bar.width - 2 * shelf.barInset), height: hairline)
        return line
    }

    /// Cards across the top; along the bottom line the groups lead and the count, Keep Open and Clear trail.
    private func layoutRow() {
        if !fullCountText.isEmpty, countLabel.stringValue != fullCountText { countLabel.stringValue = fullCountText }
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect
        let line = bottomLine()
        // A little over its own width, so the last digit is not clipped.
        let countWidth = countLabel.isHidden ? 0 : ceil(countLabel.intrinsicContentSize.width) + 2 * Design.Space.xxs
        let reservedWidth = floatsAboveLine && !(reservedCountText ?? "").isEmpty
            ? max(countWidth, ceil(countSizingLabel.intrinsicContentSize.width) + 2 * Design.Space.xxs) : countWidth
        let countHeight = ceil(countLabel.intrinsicContentSize.height)
        countLabel.alignment = .right
        countLabel.frame = CGRect(x: settingsButton.frame.minX - Design.Space.xs - countWidth, y: (line.midY - countHeight / 2).rounded(),
                                  width: countWidth, height: countHeight)
        let trayEnd = (reservedWidth == 0 ? settingsButton.frame.minX : settingsButton.frame.minX - Design.Space.xs - reservedWidth) - Design.Space.s
        tray.frame = showsTray ? CGRect(x: line.minX, y: line.minY, width: max(0, trayEnd - line.minX), height: line.height) : .zero
        guard !floatsAboveLine else { return }
        let inset = shelf.barInset - shelf.ringRoom
        let row = CGRect(x: bar.minX + inset, y: bar.minY + inset, width: max(0, bar.width - 2 * inset),
                         height: max(0, divider.frame.minY - shelf.lineGap + shelf.ringRoom - bar.minY - inset))
        scroll.frame = row
        let label = emptyLabel.sizeThatFits(CGSize(width: row.width, height: .greatestFiniteMagnitude)).height
        emptyLabel.frame = CGRect(x: row.minX, y: row.midY - label / 2, width: row.width, height: label)
        let page = backButton.fittingSize
        let wellMid = row.minY + shelf.ringRoom + shelf.wellInset
            + (cardSize.height - shelf.wellInset - shelf.captionHeight) / 2
        backButton.frame = CGRect(x: row.minX + shelf.pageButtonMargin, y: wellMid - page.height / 2, width: page.width, height: page.height)
        forwardButton.frame = CGRect(x: row.maxX - shelf.pageButtonMargin - page.width, y: backButton.frame.minY,
                                     width: page.width, height: page.height)
    }

    /// The compact row's controls: a card-high divider, then one column as wide as a button or the count.
    private var controlColumnLength: CGFloat {
        let count = countLabel.isHidden ? 0 : ceil(countLabel.intrinsicContentSize.width) + 2 * Design.Space.xxs
        return Design.ScreenshotShelf.barInset + 1 + Design.ScreenshotShelf.barInset
            + max(Design.ScreenshotEditor.toolbarButtonSize, count)
    }

    /// Cards leading; after a card-high divider, Keep Open, Clear and Settings stack down from the thumbnails' top edge,
    /// and the count sits on the cards' caption line.
    private func layoutCompactRow() {
        if !fullCountText.isEmpty, countLabel.stringValue != fullCountText { countLabel.stringValue = fullCountText }
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect, defaultButton = Design.ScreenshotEditor.toolbarButtonSize
        let card = CGRect(x: bar.minX + shelf.barInset, y: bar.minY + shelf.barInset,
                          width: cardSize.width, height: cardSize.height)
        let well = ScreenshotShelfTile.wellRect(in: CGRect(origin: .zero, size: cardSize))
        let width = controlColumnLength - 2 * shelf.barInset - 1
        let column = CGRect(x: bar.maxX - shelf.barInset - width, y: card.minY, width: width, height: card.height)
        // Tighten the stacked buttons slightly on very short cards so they stay clear of the caption count.
        let defaultGlyphInset = (defaultButton - Design.Icon.action) / 2
        let button = min(defaultButton, max(Design.Icon.action + 2, floor((well.height + defaultGlyphInset) / 3)))
        let glyphInset = (button - Design.Icon.action) / 2
        let topY = card.minY + max(0, well.minY - glyphInset)
        keepOpenButton.frame = CGRect(x: column.midX - button / 2, y: topY, width: button, height: button)
        clearButton.frame = keepOpenButton.frame.offsetBy(dx: 0, dy: button)
        settingsButton.frame = clearButton.frame.offsetBy(dx: 0, dy: button)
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
            + (cardSize.height - shelf.wellInset - shelf.captionHeight) / 2
        backButton.frame = CGRect(x: row.minX + shelf.pageButtonMargin, y: wellMid - page.height / 2, width: page.width, height: page.height)
        forwardButton.frame = CGRect(x: row.maxX - shelf.pageButtonMargin - page.width, y: backButton.frame.minY,
                                     width: page.width, height: page.height)
    }

    /// The current group and the magnifier along the top line, cards top to bottom, then the count leading and the two
    /// buttons trailing along the bottom line.
    private func layoutColumn() {
        let shelf = Design.ScreenshotShelf.self
        let bar = barRect, button = Design.ScreenshotEditor.toolbarButtonSize
        let line = bottomLine()
        let top = CGRect(x: line.minX, y: bar.minY + shelf.lineEdgeInset, width: line.width, height: button)
        tray.frame = showsTray ? top : .zero
        topDivider.frame = CGRect(x: divider.frame.minX, y: top.maxY + shelf.lineGap, width: divider.frame.width, height: hairline)
        let countHeight = ceil(countLabel.intrinsicContentSize.height)
        countLabel.alignment = .left
        // The count lines up with the groups' names above, falling back to digits alone when a narrow column would clip.
        let available = max(0, settingsButton.frame.minX - Design.Space.xs - line.minX)
        if !fullCountText.isEmpty {
            let fullWidth = ceil(NSAttributedString(string: fullCountText, attributes: [.font: Design.Text.noteDigits.nsFont]).size().width)
                + 2 * Design.Space.xxs
            let displayed = !compactCountText.isEmpty && fullWidth > available ? compactCountText : fullCountText
            if countLabel.stringValue != displayed { countLabel.stringValue = displayed }
        }
        let displayedWidth = ceil(countLabel.intrinsicContentSize.width) + 2 * Design.Space.xxs
        let lead = min(ScreenshotShelfTray.Token.tabPadding, max(0, available - displayedWidth))
        countLabel.frame = CGRect(x: line.minX + lead, y: (line.midY - countHeight / 2).rounded(),
                                  width: max(0, available - lead), height: countHeight)
        let inset = shelf.barInset - shelf.ringRoom
        let cardsTop = hasTopLine ? topDivider.frame.maxY + shelf.lineGap - shelf.ringRoom : bar.minY + inset
        let column = CGRect(x: bar.minX + inset, y: cardsTop, width: max(0, bar.width - 2 * inset),
                            height: max(0, divider.frame.minY - shelf.lineGap + shelf.ringRoom - cardsTop))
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
            for line in [divider, topDivider] { line.layer?.backgroundColor = theme.separator.cgColor }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let bar = barRect
        let radius = floatsAboveLine ? bar.height / 2 : Design.ScreenshotShelf.barRadius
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
    var cardSize = Design.ScreenshotShelf.cardSize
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
        let card = isVertical ? cardSize.height : cardSize.width
        let stride = card + shelf.cardSpacing
        let length = isVertical ? contentView.bounds.height : contentView.bounds.width
        let cards = max(1, floor(length / stride) - 1)
        scroll(toOffset: offset + CGFloat(direction) * cards * stride, animated: true)
    }

    func nudge(by distance: CGFloat) { scroll(toOffset: offset + distance, animated: false) }

    /// Pulls the scrolled viewport back inside `0...maxOffset` after the bar widens or lengthens.
    func clampOffset() {
        let clamped = min(max(0, offset), maxOffset)
        guard abs(clamped - offset) > 0.5 else { return }
        let target = isVertical ? CGPoint(x: contentView.bounds.minX, y: clamped) : CGPoint(x: clamped, y: contentView.bounds.minY)
        contentView.setBoundsOrigin(target)
        reflectScrolledClipView(contentView)
    }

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
