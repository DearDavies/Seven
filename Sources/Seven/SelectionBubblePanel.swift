import AppKit
import QuartzCore

/// Non-activating borderless floating badge rendered purely with AppKit layers (zero SwiftUI hosting overhead).
@MainActor
final class SelectionBubblePanel: NSObject, ThemeApplying {
    struct Actions {
        let onTrigger: () -> Void
        let onOpenSettings: () -> Void
        let onDisableInApp: () -> Void
        let onDisableFeature: () -> Void
    }

    private var panel: NonActivatingSelectionBubblePanel?
    private var badgeView: SelectionBubbleView?
    private var tileScreenFrame: NSRect = .zero
    private var palette = ThemePalette.system
    private var actions: Actions?
    private var sourceAppName: String?
    private var canDisableSourceApp = false
    private(set) var isContextMenuOpen = false

    var isVisible: Bool { panel?.isVisible == true }
    var windowNumber: Int? { panel?.windowNumber }

    func containsWindow(_ window: NSWindow?) -> Bool {
        guard let window, let panel else { return false }
        return window === panel
    }

    func containsTilePoint(_ screenPoint: NSPoint) -> Bool {
        guard isVisible else { return false }
        return tileScreenFrame.contains(screenPoint)
    }

    func show(
        near pointer: NSPoint,
        triggerMode: SelectionBubbleTriggerMode,
        sourceAppName: String?,
        canDisableSourceApp: Bool,
        actions: Actions
    ) {
        hide()
        self.actions = actions
        self.sourceAppName = sourceAppName
        self.canDisableSourceApp = canDisableSourceApp

        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: Design.SelectionBubble.size, height: Design.SelectionBubble.size)
        let tileFrame = SelectionBubblePolicy.placementFrame(near: pointer, within: visibleFrame, bubbleSize: size)
        let gutter = Design.SelectionBubble.shadowGutter
        let panelFrame = tileFrame.insetBy(dx: -gutter, dy: -gutter)
        tileScreenFrame = tileFrame

        let panel = NonActivatingSelectionBubblePanel(contentRect: panelFrame)
        let view = SelectionBubbleView(frame: NSRect(x: gutter, y: gutter, width: size.width, height: size.height))
        view.triggerMode = triggerMode
        view.onTrigger = { [weak self] in self?.actions?.onTrigger() }
        view.onContextMenu = { [weak self, weak view] event in
            guard let self, let view else { return }
            self.presentContextMenu(for: view, event: event)
        }
        let container = SelectionBubbleContainerView(
            frame: NSRect(origin: .zero, size: panelFrame.size),
            badgeView: view
        )
        panel.contentView = container
        self.panel = panel
        self.badgeView = view
        ThemeManager.shared.register(self)
        view.refreshInterfaceLanguage()

        if Design.Motion.reduced {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            if let layer = view.layer {
                let cx = view.bounds.midX
                let cy = view.bounds.midY
                let scale = Design.SelectionBubble.appearScale
                var startTransform = CATransform3DMakeTranslation(cx, cy, 0)
                startTransform = CATransform3DScale(startTransform, scale, scale, 1)
                startTransform = CATransform3DTranslate(startTransform, -cx, -cy, 0)
                let animation = CABasicAnimation(keyPath: "transform")
                animation.fromValue = NSValue(caTransform3D: startTransform)
                animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                animation.duration = Design.Motion.fast
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(animation, forKey: "selectionBubbleAppear")
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.Motion.fast
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        badgeView?.cancelPendingHover()
        if let panel {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        badgeView = nil
        tileScreenFrame = .zero
        actions = nil
        sourceAppName = nil
        canDisableSourceApp = false
        isContextMenuOpen = false
    }

    func refreshInterfaceLanguage() {
        badgeView?.refreshInterfaceLanguage()
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        badgeView?.applyTheme(palette)
    }

    private func presentContextMenu(for view: NSView, event: NSEvent) {
        badgeView?.cancelPendingHover()
        isContextMenuOpen = true
        let menu = NSMenu()

        let translateItem = NSMenuItem(
            title: L10n.text("selectionBubble.menu.translate"),
            action: #selector(handleMenuTranslate),
            keyEquivalent: ""
        )
        translateItem.target = self
        menu.addItem(translateItem)

        let settingsItem = NSMenuItem(
            title: L10n.text("selectionBubble.menu.settings"),
            action: #selector(handleMenuSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        if canDisableSourceApp, let appName = sourceAppName, !appName.isEmpty {
            let excludeItem = NSMenuItem(
                title: L10n.format("selectionBubble.menu.disableInApp", appName),
                action: #selector(handleMenuDisableInApp),
                keyEquivalent: ""
            )
            excludeItem.target = self
            menu.addItem(excludeItem)
        }

        menu.addItem(.separator())

        let disableItem = NSMenuItem(
            title: L10n.text("selectionBubble.menu.disable"),
            action: #selector(handleMenuDisableFeature),
            keyEquivalent: ""
        )
        disableItem.target = self
        menu.addItem(disableItem)

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
    }

    @objc private func handleMenuTranslate() { actions?.onTrigger() }
    @objc private func handleMenuSettings() { actions?.onOpenSettings() }
    @objc private func handleMenuDisableInApp() { actions?.onDisableInApp() }
    @objc private func handleMenuDisableFeature() { actions?.onDisableFeature() }
}

@MainActor
private final class NonActivatingSelectionBubblePanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = ThemePalette.clear
        // Disable the system window shadow so macOS does not draw a dark-mode window bezel; SelectionBubbleView renders its own CALayer drop shadow in the transparent gutter.
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Transparent shadow-gutter host that confines hit-testing to the visible tile bounds while keeping the tile's AXButton exposed.
@MainActor
private final class SelectionBubbleContainerView: NSView {
    private let badgeView: SelectionBubbleView

    init(frame frameRect: NSRect, badgeView: SelectionBubbleView) {
        self.badgeView = badgeView
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(badgeView)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard badgeView.frame.contains(point) else { return nil }
        return badgeView
    }
}

@MainActor
private final class SelectionBubbleView: ThemedDrawingView {
    var triggerMode: SelectionBubbleTriggerMode = .click
    var onTrigger: (() -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?

    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var hoverTask: Task<Void, Never>?
    private var isHovered = false { didSet { updateLayerAppearance(animated: true) } }
    private var isPressed = false { didSet { updateLayerAppearance(animated: true) } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        iconView.wantsLayer = true
        iconView.imageScaling = .scaleNone
        iconView.imageAlignment = .alignCenter
        iconView.frame = bounds
        iconView.autoresizingMask = [.width, .height]
        addSubview(iconView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func updateLayer() {
        updateLayerAppearance(animated: false)
    }

    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        updateLayerAppearance(animated: false)
    }

    func refreshInterfaceLanguage() {
        let label = L10n.text("selectionBubble.accessibilityLabel")
        setAccessibilityLabel(label)
        toolTip = L10n.text("selectionBubble.tooltip")
        let config = NSImage.SymbolConfiguration(pointSize: Design.SelectionBubble.symbolPointSize, weight: .medium)
        let symbol = Design.Icon.symbol("translate", description: label)?.withSymbolConfiguration(config)
        symbol?.isTemplate = true
        iconView.image = symbol
        updateLayerAppearance(animated: false)
    }

    func cancelPendingHover() {
        hoverTask?.cancel()
        hoverTask = nil
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        guard triggerMode == .hover else { return }
        cancelPendingHover()
        hoverTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Design.SelectionBubble.hoverTriggerDelay)
            } catch {
                return
            }
            guard let self, self.isHovered, self.window?.isVisible == true else { return }
            self.onTrigger?()
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        cancelPendingHover()
    }

    override func mouseDown(with event: NSEvent) {
        cancelPendingHover()
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onTrigger?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        cancelPendingHover()
        onContextMenu?(event)
    }

    override func accessibilityPerformPress() -> Bool {
        onTrigger?()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            isHovered = false
            isPressed = false
            cancelPendingHover()
        }
    }

    private func updateLayerAppearance(animated: Bool) {
        let highlighted = isHovered || isPressed
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (highlighted ? theme.accent : theme.accentFill).cgColor
            iconView.contentTintColor = theme.onAccent
        }
        layer?.borderWidth = 0
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Design.SelectionBubble.cornerRadius
        layer?.masksToBounds = false
        layer?.shadowColor = Design.SelectionBubble.shadowColor.cgColor
        layer?.shadowOpacity = Design.SelectionBubble.shadowOpacity
        layer?.shadowRadius = Design.SelectionBubble.shadowRadius
        layer?.shadowOffset = Design.SelectionBubble.shadowOffset
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: Design.SelectionBubble.cornerRadius,
            cornerHeight: Design.SelectionBubble.cornerRadius,
            transform: nil
        )

        guard let layer else { return }
        let tileScale: CGFloat = (!Design.Motion.reduced && isPressed) ? Design.SelectionBubble.pressedScale : 1
        let glyphScale: CGFloat = (!Design.Motion.reduced && isHovered && !isPressed) ? Design.SelectionBubble.hoverScale : 1
        let tileTransform = centeredScaleTransform(tileScale, in: bounds)
        let glyphTransform = centeredScaleTransform(glyphScale, in: iconView.bounds)
        if animated && !Design.Motion.reduced {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Design.Motion.fast)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            layer.transform = tileTransform
            iconView.layer?.transform = glyphTransform
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = tileTransform
            iconView.layer?.transform = glyphTransform
            CATransaction.commit()
        }
    }

    private func centeredScaleTransform(_ scale: CGFloat, in rect: CGRect) -> CATransform3D {
        guard scale != 1 else { return CATransform3DIdentity }
        let cx = rect.midX
        let cy = rect.midY
        var transform = CATransform3DMakeTranslation(cx, cy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)
        return transform
    }
}
