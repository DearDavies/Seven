import AppKit

/// The primary bar holds only tools and actions; the secondary floating bar shows options for the active tool.
final class ScreenshotEditorToolbar: NSStackView {
    let primary = NSStackView()
    let options = NSStackView()
    private(set) var optionsSurface: NSView?
    var hasOptions = true { didSet { optionsSurface?.isHidden = !hasOptions } }
    let deliveryButtons = ScreenshotDeliveryButtons()
    private let deliverySlot = NSStackView()
    private let deliveryDivide = ScreenshotToolbarDivider()
    private let deliveryOverflow = NSStackView()
    private var deliverySurface: NSView?

    private var primaryWidth: NSLayoutConstraint?
    private var optionsWidth: NSLayoutConstraint?

    init(compactStatus: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        orientation = .vertical
        alignment = .leading
        spacing = Design.Space.s
        primary.orientation = .horizontal
        primary.alignment = .centerY
        primary.spacing = Design.ScreenshotEditor.toolbarItemSpacing
        options.orientation = .horizontal
        options.alignment = .centerY
        options.spacing = Design.ScreenshotEditor.toolbarOptionsSpacing
        let primaryBar = Self.bar(containing: primary), optionsBar = Self.bar(containing: options, compact: compactStatus)
        optionsSurface = optionsBar
        addArrangedSubview(primaryBar); addArrangedSubview(optionsBar)
        optionsBar.heightAnchor.constraint(equalToConstant: compactStatus ? Design.ScreenshotEditor.sizeToolbarHeight : Design.ScreenshotEditor.toolbarOptionsHeight).isActive = true
        primaryWidth = primaryBar.widthAnchor.constraint(equalToConstant: 1)
        optionsWidth = optionsBar.widthAnchor.constraint(equalToConstant: 1)
        primaryWidth?.isActive = true; optionsWidth?.isActive = true
    }
    required init?(coder: NSCoder) { nil }

    func updateShadow() {
        guard let panel = window as? ScreenshotEditorToolsPanel else { return }
        let bars = arrangedSubviews.filter { !$0.isHidden }.map {
            ScreenshotToolbarShadowBar(frame: convert($0.frame, to: nil),
                                       cornerRadius: ($0 as? ScreenshotToolbarSurface)?.cornerRadius ?? Design.ScreenshotEditor.toolbarRadius)
        }
        panel.updateToolbarShadow(bars: bars)
    }

    private static func bar(containing content: NSStackView, compact: Bool = false) -> NSView {
        let bar = ScreenshotToolbarSurface(cornerRadius: compact ? Design.ScreenshotEditor.sizeToolbarRadius : Design.ScreenshotEditor.toolbarRadius)
        bar.wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(content)
        let inset = Design.ScreenshotEditor.toolbarBarInset
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -inset),
            content.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        if !compact {
            content.topAnchor.constraint(equalTo: bar.topAnchor, constant: inset).isActive = true
            content.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -inset).isActive = true
        }
        return bar
    }

    func addDeliverySlot() {
        deliverySlot.orientation = .horizontal
        deliverySlot.alignment = .centerY
        deliverySlot.spacing = Design.Space.s
        deliveryDivide.boxType = .separator
        deliveryDivide.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerWidth).isActive = true
        deliveryDivide.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerHeight).isActive = true
        deliverySlot.addArrangedSubview(deliveryDivide)
        deliverySlot.addArrangedSubview(deliveryButtons)
        deliverySlot.isHidden = true
        primary.addArrangedSubview(deliverySlot)

        deliveryOverflow.orientation = .horizontal
        deliveryOverflow.alignment = .centerY
        let surface = Self.bar(containing: deliveryOverflow)
        insertArrangedSubview(surface, at: 1)
        surface.isHidden = true
        deliverySurface = surface
    }

    func fitVisibleContent(maximumOptionsWidth: CGFloat? = nil, maximumPrimaryWidth: CGFloat? = nil) {
        var seen=false,pending:NSBox?
        for view in primary.arrangedSubviews {
            if let box=view as? NSBox {box.isHidden=true;pending=box}
            else if !view.isHidden && view !== deliverySlot {if seen {pending?.isHidden=false};pending=nil;seen=true}
        }
        if let deliverySurface {
            let hasTargets = !deliveryButtons.arrangedSubviews.isEmpty
            deliverySlot.isHidden = true
            let insets = Design.ScreenshotEditor.toolbarBarInset * 2
            let groupWidth = deliveryButtons.fittingSize.width + deliveryDivide.fittingSize.width
                + deliverySlot.spacing + primary.spacing
            let fits = primary.fittingSize.width + insets + groupWidth <= (maximumPrimaryWidth ?? .infinity)
            let destination = fits ? deliverySlot : deliveryOverflow
            if deliveryButtons.superview !== destination {
                (deliveryButtons.superview as? NSStackView)?.removeArrangedSubview(deliveryButtons)
                deliveryButtons.removeFromSuperview()
                destination.addArrangedSubview(deliveryButtons)
            }
            deliverySlot.isHidden = !hasTargets || !fits
            deliverySurface.isHidden = !hasTargets || fits
        }
        primaryWidth?.constant = primary.fittingSize.width + Design.ScreenshotEditor.toolbarBarInset * 2
        let target = options.fittingSize.width + Design.ScreenshotEditor.toolbarBarInset * 2
        optionsWidth?.constant = min(target, maximumOptionsWidth ?? target)
        layoutSubtreeIfNeeded()
        needsLayout = true
    }

    func addDivider() {
        let divider = ScreenshotToolbarDivider()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerWidth).isActive = true
        divider.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerHeight).isActive = true
        primary.addArrangedSubview(divider)
        primary.setCustomSpacing(Design.Space.s, after: divider)
    }
}

class ScreenshotToolbarButton: NSButton, ThemeApplying {
    private var palette = ThemePalette.system
    private var hoverTrackingArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    var isDragHandle = false { didSet { updateTint() } }
    private let cornerRadius: CGFloat

    override var state: NSControl.StateValue { didSet { updateTint() } }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        updateTint()
    }

    private func updateTint() {
        contentTintColor = isDragHandle ? palette.inkSecondary : (state == .on ? palette.accent : palette.ink)
        needsDisplay = true
    }

    // Tool icons have no system button bezel; prevent native alignment insets from stretching the square frame.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    init(symbol: String, title: String, target: AnyObject?, action: Selector?,
         size: CGFloat = Design.ScreenshotEditor.toolbarButtonSize,
         symbolSize: CGFloat = Design.ScreenshotEditor.toolbarSymbolSize,
         cornerRadius: CGFloat = Design.ScreenshotEditor.toolbarButtonRadius) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        cell = ScreenshotToolbarButtonCell(textCell: "")
        self.title = title
        image = Design.Icon.symbol(symbol, description: title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .regular))
        imagePosition = .imageOnly
        setButtonType(.momentaryPushIn)
        isBordered = false
        ThemeManager.shared.register(self)
        self.target = target
        self.action = action
        toolTip = title
        setAccessibilityLabel(title)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
    }
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                      owner: self)
        addTrackingArea(tracking)
        hoverTrackingArea = tracking
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { isHovering = false }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovering = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovering = false
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled {
            let fill: NSColor?
            if isHighlighted { fill = palette.toolbarPressedFill }
            else if state == .on { fill = palette.toolbarSelectionFill }
            else { fill = isHovering ? palette.toolbarHoverFill : nil }
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

/// A spinner drawn inside a button whose click target remains the button itself.
final class ScreenshotToolbarProgressIndicator: NSProgressIndicator {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ScreenshotToolbarButtonCell: NSButtonCell {
    private var retainsSelection = false

    override func setButtonType(_ type: NSButton.ButtonType) {
        super.setButtonType(type)
        retainsSelection = type == .pushOnPushOff
    }

    // AppKit advances the cell state even for momentary buttons.
    override var nextState: Int { retainsSelection ? super.nextState : NSControl.StateValue.off.rawValue }
}

final class ScreenshotToolbarDragButton: ScreenshotToolbarButton {
    var onDragBegan: (() -> Void)?
    var onDrag: ((CGSize) -> Void)?
    var onDragEnded: (() -> Void)?
    private var origin = CGPoint.zero
    init() {
        // Bundled app builds use SVG template assets; CLI and test builds fall back to native placeholder icons.
        super.init(symbol: "circle.grid.3x3.fill", title: L10n.text("dragToolbar"), target: nil, action: nil)
        if let asset = NSImage(named: NSImage.Name(Design.Icon.screenshotDrag)), let icon = asset.copy() as? NSImage {
            let scale = Design.ScreenshotEditor.toolbarSymbolSize / max(icon.size.width, icon.size.height)
            icon.size = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
            icon.isTemplate = true
            image = icon
        }
        isDragHandle = true
    }
    required init?(coder: NSCoder) { nil }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        origin = window.convertPoint(toScreen: event.locationInWindow)
        highlight(true)
        onDragBegan?(); NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        NSCursor.closedHand.set()
        onDrag?(CGSize(width: point.x - origin.x, height: point.y - origin.y))
    }
    override func mouseUp(with event: NSEvent) {
        highlight(false)
        onDragEnded?(); NSCursor.arrow.set()
    }
}

final class ScreenshotToolbarSurface: ThemedDrawingView {
    let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        theme.surfaceRaised.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()

        let width = 1 / (window?.backingScaleFactor ?? 1)
        let outlineBounds = bounds.insetBy(dx: width / 2, dy: width / 2)
        let outlineRadius = max(0, cornerRadius - width / 2)
        let outline = NSBezierPath(roundedRect: outlineBounds, xRadius: outlineRadius, yRadius: outlineRadius)
        theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).setStroke()
        outline.lineWidth = width
        outline.stroke()
    }
}

final class ScreenshotValueSlider: NSSlider, ThemeApplying {
    private var palette = ThemePalette.system
    var onEditingBegan: (() -> Void)?
    var onEditingEnded: (() -> Void)?
    var formatValue: (Double) -> String = { String(Int($0)) }
    private var valuePopover: NSPopover?
    private var valueLabel: NSTextField?
    init(value: Double, min: Double, max: Double) {
        super.init(frame: .zero)
        cell = ScreenshotSliderCell()
        minValue = min; maxValue = max; doubleValue = value
        isContinuous = true
        ThemeManager.shared.register(self)
    }
    required init?(coder: NSCoder) { nil }
    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        (cell as? ScreenshotSliderCell)?.palette = palette
        (valuePopover?.contentViewController?.view as? ScreenshotValueBubble)?.applyTheme(palette)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onEditingBegan?()
        defer { onEditingEnded?() }
        let content = ScreenshotValueBubble(text: formatValue(doubleValue))
        content.applyTheme(palette)
        let label = content.label
        let controller = NSViewController(); controller.view = content
        let popover = NSPopover(); popover.animates = false
        popover.contentViewController = controller
        popover.contentSize = content.fittingSize
        valuePopover = popover; valueLabel = label
        popover.show(relativeTo: (cell as? NSSliderCell)?.knobRect(flipped: isFlipped) ?? bounds, of: self, preferredEdge: .maxY)
        defer { popover.close(); valuePopover = nil; valueLabel = nil }
        super.mouseDown(with: event)
    }
    func updateValueCaption() {
        valueLabel?.stringValue = formatValue(doubleValue)
        if let content = valuePopover?.contentViewController?.view { valuePopover?.contentSize = content.fittingSize }
        if let rect = (cell as? NSSliderCell)?.knobRect(flipped: isFlipped) { valuePopover?.positioningRect = rect }
    }
}

final class ScreenshotValueBubble: NSView {
    let label: NSTextField
    private var palette = ThemePalette.system

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        label.textColor = palette.isSystem ? nil : palette.ink
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if !palette.isSystem {
            palette.surfaceRaised.setFill()
            bounds.fill()
        }
        super.draw(dirtyRect)
    }

    init(text: String) {
        label = NSTextField(labelWithString: text)
        label.font = Design.Text.settingsRow.nsFont
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Design.ScreenshotEditor.valueBubbleHorizontalInset),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Design.ScreenshotEditor.valueBubbleHorizontalInset),
            label.topAnchor.constraint(equalTo: topAnchor, constant: Design.ScreenshotEditor.valueBubbleVerticalInset),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Design.ScreenshotEditor.valueBubbleVerticalInset)
        ])
    }
    required init?(coder: NSCoder) { nil }
}

@MainActor enum ScreenshotToolbarSymbols {
    static func arrow(_ style: ScreenshotArrowStyle) -> NSImage? {
        if style == .filledHead { return filledHeadArrow(description: style.title) }
        let symbol = Design.Icon.symbol(style == .openHead ? "arrow.up.right" : "arrowshape.up.fill", description: style.title)?
            .withSymbolConfiguration(.init(pointSize: Design.Segmented.iconSize, weight: style == .solid ? .bold : .regular))
        guard style == .solid, let symbol else { return symbol }
        // Rotate the standard upward arrow while keeping the glyph from SF Symbols.
        return NSImage(size: symbol.size, flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: rect.midX, yBy: rect.midY); transform.rotate(byDegrees: -45)
            transform.translateX(by: -rect.midX, yBy: -rect.midY); transform.concat()
            symbol.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }
    /// SF Symbols has no even-shaft arrow with a filled head, so the icon uses the annotation's own outline.
    private static func filledHeadArrow(description: String) -> NSImage {
        let side = Design.Segmented.iconSize
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            let box = rect.insetBy(dx: side / 12, dy: side / 12)
            NSColor.black.setFill()
            ScreenshotEditorGeometry.filledHeadArrow(start: CGPoint(x: box.minX, y: box.minY),
                                                     end: CGPoint(x: box.maxX, y: box.maxY), width: side / 7).fill()
            return true
        }
        image.accessibilityDescription = description
        return image
    }
    static func text(_ style: ScreenshotEditorTextStyle) -> NSImage {
        // Pin the Latin "Aa" glyph via withLocale so Chinese macOS locales do not substitute a localized character.
        NSImage(systemSymbolName: "textformat", accessibilityDescription: style.title)?
            .withLocale(Locale(identifier: "en")) ?? NSImage()
    }
    static func shape(_ mode: ScreenshotShapeMode, ellipse: Bool = false) -> NSImage {
        let symbols = ellipse ? ["circle", "circle.lefthalf.filled", "circle.fill"] : ["rectangle", "rectangle.lefthalf.filled", "rectangle.fill"]
        return NSImage(systemSymbolName: symbols[mode.rawValue], accessibilityDescription: mode.title) ?? NSImage()
    }
    static func line(dashed: Bool) -> NSImage {
        NSImage(systemSymbolName: dashed ? "ellipsis" : "minus", accessibilityDescription: dashed ? L10n.text("dashed") : L10n.text("solid")) ?? NSImage()
    }

}

final class ScreenshotEditorToolsPanel: NSPanel {
    private(set) var toolbarShadow: NSPanel?
    override var canBecomeKey: Bool { true }

    func installToolbarShadow() {
        let shadow = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        shadow.isReleasedWhenClosed = false
        shadow.isOpaque = false
        shadow.backgroundColor = ThemePalette.clear
        shadow.hasShadow = false
        shadow.ignoresMouseEvents = true
        shadow.hidesOnDeactivate = false
        shadow.animationBehavior = .none
        shadow.collectionBehavior = collectionBehavior
        shadow.level = level
        shadow.contentView = ScreenshotToolbarShadowView()
        toolbarShadow = shadow
        addChildWindow(shadow, ordered: .below)
    }

    /// Each bar casts a shadow with its own corner radius, so a compact status bar is not shadowed as a full toolbar.
    func updateToolbarShadow(bars: [ScreenshotToolbarShadowBar]) {
        guard let toolbarShadow, let shadowView = toolbarShadow.contentView as? ScreenshotToolbarShadowView else { return }
        let inset = Design.ScreenshotEditor.toolbarShadowInset
        let shadowFrame = frame.insetBy(dx: -inset, dy: -inset)
        if toolbarShadow.frame != shadowFrame { toolbarShadow.setFrame(shadowFrame, display: false) }
        shadowView.bars = bars.map {
            ScreenshotToolbarShadowBar(frame: convertToScreen($0.frame).offsetBy(dx: -shadowFrame.minX, dy: -shadowFrame.minY),
                                       cornerRadius: $0.cornerRadius)
        }
    }

    override func close() {
        if let toolbarShadow {
            removeChildWindow(toolbarShadow)
            toolbarShadow.close()
            self.toolbarShadow = nil
        }
        super.close()
    }
}

struct ScreenshotToolbarShadowBar: Equatable {
    var frame: CGRect
    var cornerRadius: CGFloat
}

private final class ScreenshotToolbarShadowView: NSView {
    var bars: [ScreenshotToolbarShadowBar] = [] {
        didSet { if bars != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        ThemePalette.clear.setFill()
        dirtyRect.fill(using: .copy)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let body = CGMutablePath()
        for bar in bars {
            body.addPath(RoundedRectPath.make(bar.frame, cornerRadius: bar.cornerRadius))
        }
        let outside = CGMutablePath()
        outside.addRect(bounds)
        outside.addPath(body)

        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(outside)
        context.clip(using: .evenOdd)
        let color = NSColor.black.withAlphaComponent(Design.ScreenshotEditor.toolbarShadowOpacity)
        context.setShadow(offset: Design.ScreenshotEditor.toolbarShadowOffset,
                          blur: Design.ScreenshotEditor.toolbarShadowBlur, color: color.cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.addPath(body)
        context.fillPath()
    }
}

private final class ScreenshotSliderCell: NSSliderCell {
    var palette = ThemePalette.system

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let height = Design.ScreenshotEditor.toolbarTrackHeight
        let track = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        palette.separator.setFill()
        NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2).fill()
        let end = min(track.maxX, max(track.minX, knobRect(flipped: flipped).midX))
        palette.sliderAccent.setFill()
        NSBezierPath(roundedRect: CGRect(x: track.minX, y: track.minY, width: end - track.minX, height: height), xRadius: height / 2, yRadius: height / 2).fill()
    }
}


final class ScreenshotToolbarDivider: NSBox, ThemeApplying {
    private var palette = ThemePalette.system

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { ThemeManager.shared.register(self) }
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if palette.isSystem {
            super.draw(dirtyRect)
        } else {
            let thickness = Design.ScreenshotEditor.toolbarDividerWidth
            let line = bounds.width < bounds.height
                ? NSRect(x: bounds.midX - thickness / 2, y: bounds.minY, width: thickness, height: bounds.height)
                : NSRect(x: bounds.minX, y: bounds.midY - thickness / 2, width: bounds.width, height: thickness)
            palette.separator.setFill()
            line.fill()
        }
    }
}
