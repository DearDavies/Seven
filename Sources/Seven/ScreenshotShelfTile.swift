import AppKit
import QuartzCore

/// One card: the whole screenshot in a well, a caption with its age and pixel size, and a hover mini toolbar.
@MainActor
final class ScreenshotShelfTile: NSView, ThemeApplying {
    var image: NSImage? { didSet { picture.image = image } }
    private let picture = ScreenshotShelfPicture()
    private let miniBar = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotShelf.miniButtonRadius + Design.ScreenshotShelf.miniBarInset)
    private let editButton = ScreenshotShelfTile.miniButton("pencil")
    private let pinButton = ScreenshotShelfTile.miniButton("pin")
    private let deleteButton = ScreenshotShelfTile.miniButton("trash")
    private let badge = ScreenshotShelfBadge()
    private let mediaTag = ScreenshotShelfMediaTag()
    private let timeLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let sourceIcon = NSImageView()
    private let check = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotShelf.checkSize / 2)
    private let checkmark = CheckmarkView()
    private var tracking: NSTrackingArea?
    private var mouseDownPoint: CGPoint?
    private(set) var hovered = false
    private var palette = ThemePalette.system

    var onClick: (NSEvent.ModifierFlags) -> Void = { _ in }
    var onEdit: () -> Void = {}
    var onPin: () -> Void = {}
    var onDelete: () -> Void = {}
    var onDrag: (ScreenshotShelfTile, NSEvent) -> Void = { _, _ in }
    /// Dragged along the row, which moves the card to another place in it.
    var onSlide: (ScreenshotShelfTile, NSEvent) -> Void = { _, _ in }
    /// True in a column, where cards slide up and down.
    var slidesVertically = false
    /// Keeps the card's place free while its picture follows the pointer. A mask, since the row's layout sets the opacity.
    var isPlaceholder = false { didSet { if isPlaceholder != oldValue { layer?.mask = isPlaceholder ? CALayer() : nil } } }
    /// Clicking the selection circle adds or removes the card, like a Command-click.
    var onToggleSelection: () -> Void = {}
    /// True while any card is selected, so every card shows its circle.
    var selectionActive = false { didSet { updateSelection() } }
    var hasKeyboardFocus = false { didSet { updateRing() } }
    /// Position in the multi-selection, starting at 1; nil when the card is not selected.
    var selectionOrder: Int? { didSet { updateSelection() } }
    /// A video or GIF mark on the cover; nil where the cover shows what it is.
    var mediaMark: ScreenshotShelfMediaTag.Mark? {
        didSet {
            mediaTag.mark = mediaMark
            mediaTag.isHidden = mediaMark == nil
            needsLayout = true
        }
    }
    /// Editing and pinning apply to screenshots only, so a recording's card leaves those buttons out.
    var offersImageActions = true {
        didSet {
            editButton.isHidden = !offersImageActions
            pinButton.isHidden = !offersImageActions
            needsLayout = true
        }
    }
    /// Caption text: how long ago the screenshot was taken, and its pixel size when known; or, at the trailing end, the
    /// icon of the app a text came from, named in its tooltip.
    func setCaption(time: String, size: String?, icon: NSImage? = nil, iconName: String? = nil) {
        timeLabel.stringValue = time
        sizeLabel.stringValue = size ?? ""
        sourceIcon.image = icon
        sourceIcon.isHidden = icon == nil
        sourceIcon.toolTip = iconName
        needsLayout = true
    }

    /// Copied files no longer where they were: the picture fades.
    var isGone = false { didSet { picture.alphaValue = isGone ? Design.ScreenshotShelf.goneOpacity : 1 } }
    /// Copied files show an icon, which stands on its own without a page's frame.
    var showsIcon: Bool {
        get { picture.showsIcon }
        set { picture.showsIcon = newValue }
    }

    var isMiniBarVisible: Bool { miniBar.alphaValue > 0 && !miniBar.isHidden }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(picture)
        timeLabel.font = Design.Text.note.nsFont
        timeLabel.lineBreakMode = .byTruncatingTail
        sizeLabel.font = Design.Text.noteDigits.nsFont
        sizeLabel.alignment = .right
        for label in [timeLabel, sizeLabel] {
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        sourceIcon.imageScaling = .scaleProportionallyUpOrDown
        sourceIcon.setAccessibilityElement(false)
        sourceIcon.isHidden = true
        addSubview(sourceIcon)

        let stack = NSStackView(views: [editButton, pinButton, deleteButton])
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: Design.ScreenshotShelf.miniBarInset, left: Design.ScreenshotShelf.miniBarInset,
                                        bottom: Design.ScreenshotShelf.miniBarInset, right: Design.ScreenshotShelf.miniBarInset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        miniBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: miniBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: miniBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: miniBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: miniBar.bottomAnchor)
        ])
        miniBar.wantsLayer = true
        miniBar.alphaValue = 0
        addSubview(miniBar)
        for (button, action) in [(editButton, #selector(edit)), (pinButton, #selector(pin)), (deleteButton, #selector(remove))] {
            button.target = self
            button.action = action
        }

        addSubview(mediaTag)
        mediaTag.isHidden = true
        addSubview(badge)

        check.wantsLayer = true
        check.alphaValue = 0
        check.setAccessibilityElement(false)
        check.addSubview(checkmark)
        addSubview(check)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refreshLanguage()
        reset()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        picture.frame = bounds
        let well = ScreenshotShelfPicture.wellRect(in: bounds)
        let bar = miniBar.fittingSize
        let margin = Design.ScreenshotShelf.miniBarMargin
        miniBar.frame = CGRect(x: well.maxX - margin - bar.width, y: well.minY + margin,
                               width: bar.width, height: bar.height)
        let size = Design.ScreenshotShelf.badgeSize
        badge.frame = CGRect(x: well.minX + margin, y: well.minY + margin, width: size, height: size)
        let tag = mediaTag.fittingSize
        mediaTag.frame = CGRect(x: well.minX + margin, y: well.maxY - margin - tag.height, width: tag.width, height: tag.height)
        let check = Design.ScreenshotShelf.checkSize
        self.check.frame = CGRect(x: well.midX - check / 2, y: well.midY - check / 2, width: check, height: check)
        let glyph = Design.ScreenshotShelf.checkGlyphSize
        checkmark.frame = CGRect(x: (check - glyph) / 2, y: (check - glyph) / 2, width: glyph, height: glyph)
        layoutCaption(below: well)
    }

    /// The thumbnail's frame in a card of `bounds`; the caption fills the space below it.
    static func wellRect(in bounds: CGRect) -> CGRect { ScreenshotShelfPicture.wellRect(in: bounds) }

    /// Room the text field cell keeps on each side of its glyphs.
    private static let labelPadding: CGFloat = 4

    /// Time on the leading side, pixel size on the trailing side; the size gives way when both do not fit.
    private func layoutCaption(below well: CGRect) {
        let inset = Design.ScreenshotShelf.captionInset
        let line = ceil(timeLabel.intrinsicContentSize.height)
        let row = CGRect(x: inset - Self.labelPadding / 2, y: well.maxY + (bounds.maxY - well.maxY - line) / 2,
                         width: max(0, bounds.width - 2 * inset + Self.labelPadding), height: line)
        let time = ceil(timeLabel.attributedStringValue.size().width) + Self.labelPadding
        let icon = Design.ScreenshotShelf.sourceIconSize
        sourceIcon.frame = CGRect(x: row.maxX - Self.labelPadding / 2 - icon, y: row.midY - icon / 2, width: icon, height: icon)
        if !sourceIcon.isHidden {
            sizeLabel.isHidden = true
            timeLabel.frame = CGRect(x: row.minX, y: row.minY, width: max(0, sourceIcon.frame.minX - Design.Space.s - row.minX), height: line)
            return
        }
        let size = sizeLabel.stringValue.isEmpty ? 0 : ceil(sizeLabel.attributedStringValue.size().width) + Self.labelPadding
        let fits = size > 0 && time + Design.Space.s + size <= row.width
        sizeLabel.isHidden = !fits
        sizeLabel.frame = fits ? CGRect(x: row.maxX - size, y: row.minY, width: size, height: line) : .zero
        timeLabel.frame = CGRect(x: row.minX, y: row.minY, width: fits ? row.width - size - Design.Space.s : row.width, height: line)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isMiniBarVisible, hit === editButton && offersImageActions || hit === pinButton && offersImageActions
            || hit === deleteButton { return hit }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        if !hoverSuppressed, isOwnTracking(event) { setHovered(true) }
    }

    override func mouseExited(with event: NSEvent) {
        if isOwnTracking(event) { setHovered(false) }
    }

    /// The hover buttons pass their own enter and exit up the responder chain; leaving a button is not leaving the card.
    private func isOwnTracking(_ event: NSEvent) -> Bool {
        guard let owner = event.trackingArea?.owner else { return true }
        return owner === self
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard let start = mouseDownPoint, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        let slop = Design.ScreenshotShelf.badgeHitSlop
        if !badge.isHidden, badge.frame.insetBy(dx: -slop, dy: -slop).contains(start) {
            onToggleSelection()
        } else {
            onClick(event.modifierFlags.intersection([.command, .shift, .option, .control]))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= Design.ScreenshotShelf.dragThreshold else { return }
        mouseDownPoint = nil
        let isSideways = abs(point.x - start.x) > abs(point.y - start.y)
        if isSideways != slidesVertically { onSlide(self, event) } else { onDrag(self, event) }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick([])
        return true
    }

    /// Copy confirmation in Seven's shared style: a disc fades in and an accent checkmark draws itself.
    func showCopied(_ copied: Bool) {
        let reduced = Design.Motion.reduced
        guard copied else {
            check.alphaValue = 0
            checkmark.hide(fade: 0)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduced ? 0 : Design.Motion.fast
            check.animator().alphaValue = 1
        }
        checkmark.draw(color: palette.accent, lineWidth: Design.ScreenshotShelf.checkLineWidth,
                       duration: reduced ? 0 : AnimatedSymbolButton.checkmarkDrawDuration,
                       delay: reduced ? 0 : AnimatedSymbolButton.iconOutDuration * 0.6)
    }


    func reset() {
        mouseDownPoint = nil
        isPlaceholder = false
        hovered = false
        miniBar.alphaValue = 0
        selectionOrder = nil
        selectionActive = false
        hasKeyboardFocus = false
        showCopied(false)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        picture.palette = palette
        badge.palette = palette
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func refreshLanguage() {
        for (button, key) in [(editButton, "edit"), (pinButton, "screenshotShelf.pin"), (deleteButton, "delete")] {
            let title = L10n.text(key)
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
    }

    @objc private func edit() { onEdit() }
    @objc private func pin() { onPin() }
    @objc private func remove() { onDelete() }

    /// While the row scrolls, cards sliding under the pointer must not light up; the panel restores hover afterwards.
    var hoverSuppressed = false { didSet { if hoverSuppressed { setHovered(false) } } }

    /// Sets hover from the real pointer position, for when tracking events were skipped during a scroll.
    func updateHover(pointerInWindow point: CGPoint) {
        setHovered(!hoverSuppressed && !isHiddenOrHasHiddenAncestor && bounds.contains(convert(point, from: nil)))
    }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.reduced ? 0 : Design.Motion.fast
            miniBar.animator().alphaValue = value ? 1 : 0
        }
        updateSelection()
    }

    private static func miniButton(_ symbol: String) -> ScreenshotToolbarButton {
        let shelf = Design.ScreenshotShelf.self
        return ScreenshotToolbarButton(symbol: symbol, title: "", target: nil, action: nil, size: shelf.miniButtonSize,
                                       symbolSize: shelf.miniSymbolSize, cornerRadius: shelf.miniButtonRadius)
    }

    private func updateRing() {
        // Hover and selection share the accent; keyboard focus alone uses the focus colour.
        picture.highlight = selectionOrder != nil || hovered ? palette.accent : hasKeyboardFocus ? palette.focusStroke : nil
    }

    private func updateSelection() {
        badge.text = selectionOrder.map(String.init) ?? ""
        badge.isHidden = selectionOrder == nil && !selectionActive && !hovered
        updateRing()
    }

    private func refreshColors() {
        timeLabel.textColor = palette.inkSecondary
        sizeLabel.textColor = palette.inkMuted
        checkmark.updateStrokeColor(palette.accent)
        updateRing()
    }
}

/// Draws the card body and the whole screenshot fitted inside its well, so its shape stays recognisable.
@MainActor
private final class ScreenshotShelfPicture: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var palette = ThemePalette.system { didSet { needsDisplay = true } }
    /// Border colour for hover, selection or keyboard focus; nil leaves the card borderless.
    var highlight: NSColor? { didSet { if highlight != oldValue { needsDisplay = true } } }
    var showsIcon = false { didSet { if showsIcon != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The area above the caption that holds the screenshot.
    static func wellRect(in bounds: CGRect) -> CGRect {
        let shelf = Design.ScreenshotShelf.self
        return CGRect(x: shelf.wellInset, y: shelf.wellInset, width: max(0, bounds.width - 2 * shelf.wellInset),
                      height: max(0, bounds.height - shelf.wellInset - shelf.captionHeight))
    }

    override func draw(_ dirtyRect: NSRect) {
        let shelf = Design.ScreenshotShelf.self
        let hairline = shelf.hairline
        let card = NSBezierPath(roundedRect: bounds, xRadius: shelf.cardRadius, yRadius: shelf.cardRadius)
        // A faint wash of the ink colour reads one step off the bar in light and dark themes alike.
        palette.ink.withAlphaComponent(shelf.cardFillOpacity).setFill()
        card.fill()
        // At rest the card is told apart by its fill alone; a border appears only for hover, selection or focus.
        if let highlight {
            let line = shelf.ringWidth
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: line / 2, dy: line / 2),
                                    xRadius: shelf.cardRadius - line / 2, yRadius: shelf.cardRadius - line / 2)
            highlight.setStroke()
            edge.lineWidth = line
            edge.stroke()
        }
        palette.separator.setStroke()

        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        var well = Self.wellRect(in: bounds)
        if showsIcon {
            // An icon is drawn whole and unframed, a little in from the well's edges.
            well = well.insetBy(dx: shelf.iconInset, dy: shelf.iconInset)
            let scale = min(well.width / image.size.width, well.height / image.size.height)
            let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            image.draw(in: CGRect(x: (well.midX - size.width / 2).rounded(), y: (well.midY - size.height / 2).rounded(),
                                  width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high.rawValue])
            return
        }
        let scale = min(well.width / image.size.width, well.height / image.size.height)
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        let frame = CGRect(x: (well.midX - size.width / 2).rounded(), y: (well.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        let radius = min(shelf.cardRadius - shelf.wellInset, size.width / 2, size.height / 2)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).addClip()
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        let outline = NSBezierPath(roundedRect: frame.insetBy(dx: hairline / 2, dy: hairline / 2),
                                   xRadius: max(0, radius - hairline / 2), yRadius: max(0, radius - hairline / 2))
        outline.lineWidth = hairline
        outline.stroke()
    }
}

/// The format in the corner of a cover, legible on bright and dark frames alike.
@MainActor
final class ScreenshotShelfMediaTag: NSView {
    enum Mark { case video, gif }

    var text = "" { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// Shows a camera symbol for a video and the letters GIF for a GIF, in place of the text.
    var mark: Mark? {
        didSet { text = mark == .gif ? "GIF" : "" }
    }

    private var symbol: NSImage? {
        guard mark == .video else { return nil }
        let shelf = Design.ScreenshotShelf.self
        let configuration = NSImage.SymbolConfiguration(pointSize: shelf.mediaTagFont.pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var label: NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: Design.ScreenshotShelf.mediaTagFont, .foregroundColor: NSColor.white])
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override var intrinsicContentSize: NSSize {
        let shelf = Design.ScreenshotShelf.self
        let width = symbol?.size.width ?? label.size().width
        return NSSize(width: ceil(width) + 2 * shelf.mediaTagPadding, height: shelf.mediaTagHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenshotShelf.mediaTagRadius
        NSColor.black.withAlphaComponent(Design.ScreenshotShelf.mediaTagScrimOpacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        if let symbol {
            let size = symbol.size
            symbol.draw(in: CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        let size = label.size()
        label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// The accent disc that numbers a card's place in the multi-selection.
@MainActor
final class ScreenshotShelfBadge: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var palette = ThemePalette.system { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let rim = Design.ScreenshotShelf.badgeRim
        guard !text.isEmpty else {
            // A white ring over a light scrim reads on both bright and dark screenshots, whatever the theme.
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: rim, dy: rim))
            NSColor.black.withAlphaComponent(0.18).setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = rim
            circle.stroke()
            let edge = NSBezierPath(ovalIn: bounds.insetBy(dx: Design.ScreenshotShelf.hairline / 2, dy: Design.ScreenshotShelf.hairline / 2))
            NSColor.black.withAlphaComponent(0.25).setStroke()
            edge.lineWidth = Design.ScreenshotShelf.hairline
            edge.stroke()
            return
        }
        // A rim of the bar colour keeps the disc legible on thumbnails that share the accent hue.
        palette.surfaceRaised.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        palette.accent.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: Design.ScreenshotShelf.badgeRim, dy: Design.ScreenshotShelf.badgeRim)).fill()
        let label = NSAttributedString(string: text, attributes: [
            .font: Design.ScreenshotShelf.badgeFont, .foregroundColor: palette.onAccent
        ])
        let size = label.size()
        label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
