import AppKit
import QuartzCore

/// One entry pegged to the clothesline. The view's frame is the card itself, which is what the pointer hits; the peg and
/// the shadow draw outside it, and swinging only turns the layers.
@MainActor
final class ScreenshotClotheslinePeg: NSView, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.Clothesline

    let entry: ScreenshotShelfStore.Entry
    var image: NSImage? { didSet { canvas.image = image } }
    var onClick: (NSEvent.ModifierFlags) -> Void = { _ in }
    var onToggleSelection: () -> Void = {}
    /// How far the pointer has pulled the card, y down; nil once it lets go.
    var onPull: (CGVector?) -> Void = { _ in }
    var onTear: (NSEvent) -> Void = { _ in }
    /// Pull needed before the card comes off the line.
    var tearDistance = Token.tearDistance
    private(set) var pulled = CGVector.zero

    private let canvas: ScreenshotClotheslineCanvas
    private let badge = ScreenshotShelfBadge()
    private let mediaTag = ScreenshotShelfMediaTag()
    private let check = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotShelf.checkSize / 2)
    private let checkmark = CheckmarkView()
    private var palette = ThemePalette.system
    private var mouseDownPoint: CGPoint?
    private var isPulling = false

    var hovered = false { didSet { if hovered != oldValue { refreshState() } } }
    var hasKeyboardFocus = false { didSet { if hasKeyboardFocus != oldValue { refreshState() } } }
    /// Position in the multi-selection, starting at 1; nil when the card is not selected.
    var selectionOrder: Int? { didSet { if selectionOrder != oldValue { refreshState() } } }
    /// True while any card is selected, so every card shows its circle.
    var selectionActive = false { didSet { if selectionActive != oldValue { refreshState() } } }
    private(set) var isCopied = false
    /// A faded trace stays on the line while the card is being dragged elsewhere.
    var isHeld = false { didSet { canvas.isHeld = isHeld } }

    override var isFlipped: Bool { true }

    init(entry: ScreenshotShelfStore.Entry, size: CGSize) {
        self.entry = entry
        canvas = ScreenshotClotheslineCanvas(isRecording: entry.isRecording)
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        canvas.frame = bounds.insetBy(dx: -Token.cardBleed, dy: -Token.cardBleed)
        let shelf = Design.ScreenshotShelf.self
        let tag = ScreenshotShelfCard.mediaTag(for: entry.kind)
        mediaTag.text = tag ?? ""
        mediaTag.isHidden = tag == nil
        let tagSize = mediaTag.fittingSize
        mediaTag.frame = CGRect(x: Token.filmInset + shelf.miniBarMargin,
                                y: size.height - Token.cardInset - shelf.miniBarMargin - tagSize.height,
                                width: tagSize.width, height: tagSize.height)
        badge.frame = CGRect(x: -shelf.badgeSize / 3, y: -shelf.badgeSize / 4, width: shelf.badgeSize, height: shelf.badgeSize)
        check.frame = CGRect(x: (size.width - shelf.checkSize) / 2, y: (size.height - shelf.checkSize) / 2,
                             width: shelf.checkSize, height: shelf.checkSize)
        check.wantsLayer = true
        check.alphaValue = 0
        check.setAccessibilityElement(false)
        let glyph = shelf.checkGlyphSize
        checkmark.frame = CGRect(x: (shelf.checkSize - glyph) / 2, y: (shelf.checkSize - glyph) / 2, width: glyph, height: glyph)
        check.addSubview(checkmark)
        for view in [canvas, mediaTag, badge, check] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(L10n.text(entry.isRecording ? "screenshotShelf.recordingCopyHint" : "screenshotShelf.copyHint"))
        refreshState()
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    /// The picture inside the card, for the image that follows the pointer in a drag.
    var pictureFrame: CGRect {
        bounds.insetBy(dx: entry.isRecording ? Token.filmInset : Token.cardInset, dy: Token.cardInset)
    }

    /// Turns the whole card around the spot where its peg grips the line, and shifts it by `offset`.
    func swing(by degrees: CGFloat, offset: CGVector) {
        layer?.sublayerTransform = Self.turn(in: self, by: degrees, around: CGPoint(x: bounds.midX, y: -Token.cardOffset), offset: offset)
    }

    /// A turn around a point of a flipped view, in the space its layer applies a sublayer transform in.
    static func turn(in view: NSView, by degrees: CGFloat, around pivot: CGPoint, offset: CGVector) -> CATransform3D {
        guard let layer = view.layer else { return CATransform3DIdentity }
        let origin = CGPoint(x: layer.bounds.minX + layer.anchorPoint.x * layer.bounds.width,
                             y: layer.bounds.minY + layer.anchorPoint.y * layer.bounds.height)
        let x = pivot.x - origin.x, y = pivot.y - origin.y
        var transform = CATransform3DMakeTranslation(x + offset.dx, y + offset.dy, 0)
        transform = CATransform3DRotate(transform, degrees * .pi / 180, 0, 0, 1)
        return CATransform3DTranslate(transform, -x, -y, 0)
    }

    func showCopied(_ copied: Bool) {
        guard copied != isCopied else { return }
        isCopied = copied
        refreshState()
        guard copied else {
            check.alphaValue = 0
            checkmark.hide(fade: 0)
            return
        }
        let reduced = Design.Motion.reduced
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduced ? 0 : Design.Motion.fast
            check.animator().alphaValue = 1
        }
        checkmark.draw(color: palette.accent, lineWidth: Design.ScreenshotShelf.checkLineWidth,
                       duration: reduced ? 0 : AnimatedSymbolButton.checkmarkDrawDuration,
                       delay: reduced ? 0 : AnimatedSymbolButton.iconOutDuration * 0.6)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        badge.palette = palette
        checkmark.updateStrokeColor(palette.accent)
        refreshState()
    }

    private func refreshState() {
        badge.text = selectionOrder.map(String.init) ?? ""
        badge.isHidden = selectionOrder == nil && !selectionActive && !hovered
        // Hover and selection share the accent; keyboard focus alone uses the focus colour.
        canvas.highlight = selectionOrder != nil || hovered ? palette.accent : hasKeyboardFocus ? palette.focusStroke : nil
        canvas.pegTint = selectionOrder != nil || isCopied ? palette.accent : nil
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// True from the press until it is released or turns into a drag.
    var isPressed: Bool { mouseDownPoint != nil }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
        isPulling = false
        pulled = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let offset = CGVector(dx: event.locationInWindow.x - start.x, dy: start.y - event.locationInWindow.y)
        let distance = hypot(offset.dx, offset.dy)
        if distance >= Design.ScreenshotShelf.dragThreshold { isPulling = true }
        guard isPulling else { return }
        pulled = offset
        if distance >= tearDistance {
            mouseDownPoint = nil
            isPulling = false
            onPull(nil)
            onTear(event)
        } else {
            onPull(offset)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        mouseDownPoint = nil
        // A card pulled but not torn off springs back; that is not a click.
        if isPulling {
            isPulling = false
            onPull(nil)
            return
        }
        let slop = Design.ScreenshotShelf.badgeHitSlop
        if !badge.isHidden, badge.frame.insetBy(dx: -slop, dy: -slop).contains(convert(start, from: nil)) {
            onToggleSelection()
        } else {
            onClick(event.modifierFlags.intersection([.command, .shift, .option, .control]))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick([])
        return true
    }
}

/// Draws the card, the picture and the peg. Redrawn only when its look changes, never while it swings.
@MainActor
private final class ScreenshotClotheslineCanvas: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline

    private let isRecording: Bool
    var image: NSImage? { didSet { needsDisplay = true } }
    var highlight: NSColor? { didSet { if highlight != oldValue { needsDisplay = true } } }
    /// Replaces the metal while the card is selected or was just copied.
    var pegTint: NSColor? { didSet { if pegTint != oldValue { needsDisplay = true } } }
    var isHeld = false { didSet { if isHeld != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(isRecording: Bool) {
        self.isRecording = isRecording
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let card = bounds.insetBy(dx: Token.cardBleed, dy: Token.cardBleed)
        context.saveGState()
        if isHeld {
            context.setAlpha(Token.heldOpacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        drawCard(card, in: context)
        if isHeld { context.endTransparencyLayer() }
        context.restoreGState()
        drawPeg(above: card, in: context)
    }

    private func drawCard(_ card: CGRect, in context: CGContext) {
        let shelf = Design.ScreenshotShelf.self
        let body = RoundedRectPath.make(card, cornerRadius: Token.cardRadius)
        context.saveGState()
        // Shadow offsets are in base space, unaffected by the flipped view, so a negative height points down.
        context.setShadow(offset: CGSize(width: 0, height: -Token.cardShadowOffset), blur: Token.cardShadowBlur,
                          color: Token.shadowColor.withAlphaComponent(Token.cardShadowOpacity).cgColor)
        context.addPath(body)
        context.setFillColor((isRecording ? Token.filmColor : theme.surfaceRaised).cgColor)
        context.fillPath()
        context.restoreGState()

        let frame = card.insetBy(dx: isRecording ? Token.filmInset : Token.cardInset, dy: Token.cardInset)
        if isRecording { drawFilmHoles(beside: frame, in: card) }
        if let image, image.size.width > 0, image.size.height > 0 {
            // Very thin pictures get a wider card, so they are fitted rather than stretched.
            let scale = min(frame.width / image.size.width, frame.height / image.size.height)
            let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
            let picture = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
            let radius = min(Token.cardRadius - Token.cardInset, size.width / 2, size.height / 2)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: picture, xRadius: radius, yRadius: radius).addClip()
            image.draw(in: picture, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        }

        let line = highlight == nil ? shelf.hairline : shelf.ringWidth
        let edge = NSBezierPath(roundedRect: card.insetBy(dx: line / 2, dy: line / 2),
                                xRadius: Token.cardRadius - line / 2, yRadius: Token.cardRadius - line / 2)
        edge.lineWidth = line
        (highlight ?? theme.separator).setStroke()
        edge.stroke()
    }

    private func drawFilmHoles(beside picture: CGRect, in card: CGRect) {
        let hole = Token.filmHole
        Token.filmHoleColor.setFill()
        let count = max(1, Int((card.height - Token.cardRadius) / Token.filmHoleSpacing))
        let start = card.midY - CGFloat(count - 1) * Token.filmHoleSpacing / 2 - hole.height / 2
        for side in [card.minX + (Token.filmInset - hole.width) / 2, picture.maxX + (Token.filmInset - hole.width) / 2] {
            for index in 0..<count {
                let rect = CGRect(x: side, y: start + CGFloat(index) * Token.filmHoleSpacing, width: hole.width, height: hole.height)
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    private func drawPeg(above card: CGRect, in context: CGContext) {
        let size = Token.pegSize
        let peg = CGRect(x: card.midX - size.width / 2, y: card.minY - Token.cardOffset - Token.pegRise, width: size.width, height: size.height)
        let path = NSBezierPath(roundedRect: peg, xRadius: Token.pegRadius, yRadius: Token.pegRadius)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -Token.lineShadowOffset), blur: Design.Space.xs,
                          color: Token.shadowColor.cgColor)
        (pegTint ?? Token.pegColors[2]).setFill()
        path.fill()
        context.restoreGState()
        if pegTint == nil {
            NSGradient(colors: Token.pegColors, atLocations: Token.pegColorStops, colorSpace: .sRGB)?.draw(in: path, angle: 0)
        }
        let edge = NSBezierPath(roundedRect: peg.insetBy(dx: 0.25, dy: 0.25), xRadius: Token.pegRadius, yRadius: Token.pegRadius)
        edge.lineWidth = Design.ScreenshotShelf.hairline
        Token.pegEdgeColor.setStroke()
        edge.stroke()
        Token.pegSlotColor.setFill()
        NSBezierPath(rect: Token.pegSlot.offsetBy(dx: peg.minX, dy: peg.minY)).fill()
    }
}

/// Age, size and the hover buttons, hanging below the card in focus. One is shared by the whole line.
@MainActor
final class ScreenshotClotheslineDetail: NSView, ThemeApplying {
    var onEdit: () -> Void = {}
    var onPin: () -> Void = {}
    var onDelete: () -> Void = {}
    private let backing = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotShelf.Clothesline.detailRadius)
    private let label = NSTextField(labelWithString: "")
    private let editButton = ScreenshotShelfTile.miniButton("pencil")
    private let pinButton = ScreenshotShelfTile.miniButton("pin")
    private let deleteButton = ScreenshotShelfTile.miniButton("trash")

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = Design.ScreenshotShelf.Clothesline.shadowColor
        shadow.shadowBlurRadius = Design.ScreenshotEditor.toolbarShadowBlur
        shadow.shadowOffset = Design.ScreenshotEditor.toolbarShadowOffset
        self.shadow = shadow
        label.font = Design.Text.noteDigits.nsFont
        label.setAccessibilityElement(false)
        addSubview(backing)
        addSubview(label)
        for (button, action) in [(editButton, #selector(edit)), (pinButton, #selector(pin)), (deleteButton, #selector(remove))] {
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = true
            addSubview(button)
        }
        refreshLanguage()
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func refreshLanguage() {
        for (button, key) in [(editButton, "edit"), (pinButton, "screenshotShelf.pin"), (deleteButton, "delete")] {
            let title = L10n.text(key)
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
    }

    /// Editing and pinning apply to screenshots only.
    func show(_ text: String, offersImageActions: Bool) {
        label.stringValue = text
        editButton.isHidden = !offersImageActions
        pinButton.isHidden = !offersImageActions
        let shelf = Design.ScreenshotShelf.self
        // The cell keeps a little room beside the glyphs that its intrinsic size leaves out.
        let text = CGSize(width: label.attributedStringValue.size().width + Design.Space.xs, height: label.intrinsicContentSize.height)
        let height = shelf.miniButtonSize + 2 * shelf.miniBarInset
        label.frame = CGRect(x: Design.Space.s, y: (height - ceil(text.height)) / 2, width: ceil(text.width), height: ceil(text.height))
        var x = label.frame.maxX + Design.Space.xs
        for button in [editButton, pinButton, deleteButton] where !button.isHidden {
            button.frame = CGRect(x: x, y: shelf.miniBarInset, width: shelf.miniButtonSize, height: shelf.miniButtonSize)
            x += shelf.miniButtonSize
        }
        setFrameSize(CGSize(width: x + shelf.miniBarInset, height: height))
        backing.frame = bounds
    }

    func applyTheme(_ palette: ThemePalette) { label.textColor = palette.inkSecondary }

    @objc private func edit() { onEdit() }
    @objc private func pin() { onPin() }
    @objc private func remove() { onDelete() }
}
