import AppKit
import QuartzCore

/// One card: the screenshot itself, filled from the top-leading corner, with a hover mini toolbar.
@MainActor
final class ScreenshotShelfTile: NSView, ThemeApplying {
    var image: NSImage? { didSet { picture.image = image } }
    private let picture = ScreenshotShelfPicture()
    private let miniBar = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotEditor.toolbarButtonRadius + Design.ScreenshotShelf.miniBarInset)
    private let editButton = ScreenshotToolbarButton(symbol: "pencil", title: "", target: nil, action: nil)
    private let pinButton = ScreenshotToolbarButton(symbol: "pin", title: "", target: nil, action: nil)
    private let deleteButton = ScreenshotToolbarButton(symbol: "trash", title: "", target: nil, action: nil)
    private let badge = ScreenshotShelfBadge()
    private let check = NSImageView()
    private let ring = CALayer()
    private var tracking: NSTrackingArea?
    private var mouseDownPoint: CGPoint?
    private var hovered = false
    private var palette = ThemePalette.system

    var onClick: (NSEvent.ModifierFlags) -> Void = { _ in }
    var onEdit: () -> Void = {}
    var onPin: () -> Void = {}
    var onDelete: () -> Void = {}
    var onDrag: (ScreenshotShelfTile, NSEvent) -> Void = { _, _ in }
    var onHover: (ScreenshotShelfTile, Bool) -> Void = { _, _ in }
    var hasKeyboardFocus = false { didSet { updateRing() } }
    /// Position in the multi-selection, starting at 1; nil when the card is not selected.
    var selectionOrder: Int? { didSet { updateSelection() } }
    var isMiniBarVisible: Bool { miniBar.alphaValue > 0 && !miniBar.isHidden }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(ring)
        ring.cornerCurve = .continuous
        ring.cornerRadius = Design.ScreenshotShelf.cardRadius + Design.ScreenshotShelf.ringRoom
        ring.borderWidth = Design.ScreenshotShelf.ringWidth
        ring.isHidden = true
        addSubview(picture)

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

        addSubview(badge)

        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Design.Icon.action, weight: .bold))
        check.imageScaling = .scaleNone
        check.wantsLayer = true
        check.layer?.cornerRadius = Design.ScreenshotShelf.checkSize / 2
        check.setAccessibilityElement(false)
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
        let room = Design.ScreenshotShelf.ringRoom
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds.insetBy(dx: -room, dy: -room)
        CATransaction.commit()
        let bar = miniBar.fittingSize
        let margin = Design.ScreenshotShelf.miniBarMargin
        miniBar.frame = CGRect(x: (bounds.width - bar.width) / 2, y: bounds.maxY - margin - bar.height,
                               width: bar.width, height: bar.height)
        let size = Design.ScreenshotShelf.badgeSize
        badge.frame = CGRect(x: margin, y: margin, width: size, height: size)
        let check = Design.ScreenshotShelf.checkSize
        self.check.frame = CGRect(x: bounds.midX - check / 2, y: bounds.midY - check / 2, width: check, height: check)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isMiniBarVisible, hit === editButton || hit === pinButton || hit === deleteButton { return hit }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        if mouseDownPoint != nil, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick(event.modifierFlags.intersection([.command, .shift, .option, .control]))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= Design.ScreenshotShelf.dragThreshold else { return }
        mouseDownPoint = nil
        onDrag(self, event)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick([])
        return true
    }

    func showCopied(_ copied: Bool) { check.isHidden = !copied }

    func reset() {
        mouseDownPoint = nil
        hovered = false
        miniBar.alphaValue = 0
        selectionOrder = nil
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

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.reduced ? 0 : Design.Motion.fast
            miniBar.animator().alphaValue = value ? 1 : 0
        }
        onHover(self, value)
    }

    private func updateRing() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.isHidden = !hasKeyboardFocus && selectionOrder == nil
        ring.borderColor = (selectionOrder != nil ? palette.accent : palette.focusStroke).cgColor
        CATransaction.commit()
    }

    private func updateSelection() {
        badge.text = selectionOrder.map(String.init) ?? ""
        badge.isHidden = selectionOrder == nil
        updateRing()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            check.layer?.backgroundColor = palette.accent.cgColor
            check.contentTintColor = palette.onAccent
        }
        updateRing()
    }
}

/// Draws the thumbnail filling the card, cropped from the top-leading corner where screenshots carry their context.
@MainActor
private final class ScreenshotShelfPicture: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var palette = ThemePalette.system { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenshotShelf.cardRadius
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        palette.surfaceInset.setFill()
        bounds.fill()
        if let image, image.size.width > 0, image.size.height > 0 {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
        NSGraphicsContext.restoreGraphicsState()
        let hairline = Design.ScreenshotShelf.hairline
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: hairline / 2, dy: hairline / 2),
                                   xRadius: radius - hairline / 2, yRadius: radius - hairline / 2)
        palette.separator.setStroke()
        outline.lineWidth = hairline
        outline.stroke()
    }
}

/// The accent disc that numbers a card's place in the multi-selection.
@MainActor
private final class ScreenshotShelfBadge: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var palette = ThemePalette.system { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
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
