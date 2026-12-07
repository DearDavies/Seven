import AppKit
import QuartzCore

@MainActor
final class ScreenshotShelfTile: NSView, ThemeApplying {
    let thumbnail = NSImageView()
    private let plate = NSView()
    private let timestamp = NSTextField(labelWithString: "")
    private let dimensions = NSTextField(labelWithString: "")
    private let pinButton = NSButton()
    private let deleteButton = NSButton()
    private let checkmark = NSImageView()
    private let focusLayer = CALayer()
    private var tracking: NSTrackingArea?
    private var mouseDownPoint: CGPoint?
    private var hovered = false
    private var palette = ThemePalette.system

    var onCopy: () -> Void = {}
    var onPin: () -> Void = {}
    var onDelete: () -> Void = {}
    var onDrag: (ScreenshotShelfTile, NSEvent) -> Void = { _, _ in }
    var onHover: (ScreenshotShelfTile, Bool) -> Void = { _, _ in }
    var hasKeyboardFocus = false { didSet { focusLayer.isHidden = !hasKeyboardFocus } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        plate.wantsLayer = true
        plate.layer?.cornerCurve = .continuous
        plate.layer?.cornerRadius = Design.ScreenshotShelf.cardRadius
        plate.layer?.borderWidth = Design.ScreenshotShelf.hairline
        plate.layer?.shadowColor = NSColor.black.cgColor
        plate.layer?.shadowOffset = CGSize(width: 0, height: -1)
        plate.layer?.shadowRadius = Design.ScreenshotShelf.lift
        addSubview(plate)
        layer?.addSublayer(focusLayer)
        focusLayer.cornerCurve = .continuous
        focusLayer.cornerRadius = Design.ScreenshotShelf.cardRadius + Design.ScreenshotShelf.focusWidth
        focusLayer.borderWidth = Design.ScreenshotShelf.focusWidth
        focusLayer.isHidden = true

        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = Design.ScreenshotShelf.cardRadius - Design.Space.xxs
        thumbnail.layer?.cornerCurve = .continuous
        thumbnail.layer?.masksToBounds = true
        plate.addSubview(thumbnail)
        timestamp.font = Design.ScreenshotShelf.metadataFont
        timestamp.lineBreakMode = .byTruncatingTail
        timestamp.setAccessibilityElement(false)
        plate.addSubview(timestamp)
        dimensions.font = Design.ScreenshotShelf.metadataFont
        dimensions.alignment = .right
        dimensions.lineBreakMode = .byTruncatingTail
        dimensions.setAccessibilityElement(false)
        plate.addSubview(dimensions)
        checkmark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Design.Icon.action, weight: .semibold))
        checkmark.imageScaling = .scaleNone
        checkmark.wantsLayer = true
        checkmark.layer?.cornerRadius = Design.Space.l
        checkmark.setAccessibilityElement(false)
        plate.addSubview(checkmark)
        configure(deleteButton, symbol: "xmark", action: #selector(remove))
        configure(pinButton, symbol: "pin", action: #selector(pin))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        showCopied(false)
        applyHover(false)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        plate.frame = bounds
        focusLayer.frame = bounds.insetBy(dx: -Design.ScreenshotShelf.focusWidth, dy: -Design.ScreenshotShelf.focusWidth)
        let inset = Design.ScreenshotShelf.buttonInset
        let footer = Design.ScreenshotShelf.metadataHeight
        let imageInset = Design.ScreenshotShelf.hairline * 2
        thumbnail.frame = CGRect(x: imageInset, y: footer, width: bounds.width - 2 * imageInset,
                                 height: bounds.height - footer - imageInset)
        let labelHeight = footer - Design.Space.xxs
        let margin = Design.Space.xs + Design.Space.xxs
        let availableWidth = bounds.width - 2 * margin
        let allowance = Design.ScreenshotShelf.metadataLabelAllowance
        let timeWidth = ceil(timestamp.attributedStringValue.size().width) + allowance
        let dimensionsWidth = ceil(dimensions.attributedStringValue.size().width) + allowance
        let hasRoomForDimensions = !dimensions.stringValue.isEmpty && timeWidth + dimensionsWidth + Design.Space.xs <= availableWidth
        let dimensionWidth = hasRoomForDimensions ? dimensionsWidth : 0
        dimensions.isHidden = !hasRoomForDimensions
        dimensions.frame = CGRect(x: bounds.width - margin - dimensionWidth, y: 0,
                                  width: dimensionWidth, height: labelHeight)
        timestamp.frame = CGRect(x: margin, y: 0,
                                 width: max(0, availableWidth - dimensionWidth - (hasRoomForDimensions ? Design.Space.xs : 0)), height: labelHeight)
        let size = Design.ScreenshotShelf.buttonSize
        deleteButton.frame = CGRect(x: bounds.maxX - size - inset, y: bounds.maxY - size - inset, width: size, height: size)
        pinButton.frame = CGRect(x: inset, y: footer + inset, width: size, height: size)
        let checkSize = Design.Space.l * 2
        checkmark.frame = CGRect(x: bounds.midX - checkSize / 2, y: thumbnail.frame.midY - checkSize / 2, width: checkSize, height: checkSize)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === deleteButton || hit === pinButton ? hit : self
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
        if mouseDownPoint != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { onCopy() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= Design.ScreenshotShelf.dragThreshold else { return }
        mouseDownPoint = nil
        onDrag(self, event)
    }

    override func accessibilityPerformPress() -> Bool {
        onCopy()
        return true
    }

    func showDate(_ date: Date) {
        let format: Date.FormatStyle = Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute()
            : .dateTime.month(.abbreviated).day()
        timestamp.stringValue = date.formatted(format.locale(L10n.locale))
        needsLayout = true
    }

    func showDimensions(_ text: String?) {
        dimensions.stringValue = text ?? ""
        needsLayout = true
    }

    func showCopied(_ copied: Bool) { checkmark.isHidden = !copied }

    func reset() {
        mouseDownPoint = nil
        setHovered(false)
        showCopied(false)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        refreshColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func refreshLanguage() {
        let pin = L10n.text("screenshotShelf.pin")
        let delete = L10n.text("delete")
        pinButton.toolTip = pin
        pinButton.setAccessibilityLabel(pin)
        deleteButton.toolTip = delete
        deleteButton.setAccessibilityLabel(delete)
    }

    private func configure(_ button: NSButton, symbol: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Design.Text.note.size, weight: .semibold))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = Design.ScreenshotShelf.buttonSize / 2
        button.target = self
        button.action = action
        plate.addSubview(button)
    }

    @objc private func remove() { onDelete() }
    @objc private func pin() { onPin() }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        applyHover(value)
        onHover(self, value)
    }

    private func applyHover(_ isHovered: Bool) {
        deleteButton.isHidden = !isHovered
        pinButton.isHidden = !isHovered
        CATransaction.begin()
        CATransaction.setDisableActions(Design.Motion.reduced)
        CATransaction.setAnimationDuration(Design.Motion.fast)
        let scale = isHovered && !Design.Motion.reduced ? Design.ScreenshotShelf.hoverScale : 1
        plate.layer?.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        plate.layer?.shadowOpacity = isHovered ? 0.16 : 0.05
        CATransaction.commit()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.layer?.backgroundColor = palette.surfaceRaised.cgColor
            plate.layer?.borderColor = palette.separator.cgColor
            timestamp.textColor = palette.inkSecondary
            dimensions.textColor = palette.inkMuted
            focusLayer.borderColor = palette.focusStroke.cgColor
            checkmark.layer?.backgroundColor = palette.accent.cgColor
            checkmark.contentTintColor = palette.onAccent
            for button in [pinButton, deleteButton] {
                button.layer?.backgroundColor = palette.surface.cgColor
                button.contentTintColor = palette.ink
            }
        }
    }
}
