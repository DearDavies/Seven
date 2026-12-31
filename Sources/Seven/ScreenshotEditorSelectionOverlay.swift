import AppKit

/// Keeps the frozen screen after selection mouseUp; the annotation toolbar floats independently while the selection frame continues accepting moves and 8-way resize.
@MainActor final class ScreenshotEditorSelectionOverlay: NSView {
    let context: FrozenSelectionContext
    let canvas: ScreenshotEditorCanvas
    private(set) var selection: CGRect
    private(set) var aspectRatio: ScreenshotAspectRatio = .free
    var onSelectionChanged: (() -> Void)?
    var onSelectionDragEnded: (() -> Void)?
    var isDraggingSelection: Bool { handle != nil || moving || creating }
    var onInteraction: (() -> Void)?
    private var baseline = CGRect.zero
    private var anchor = CGPoint.zero
    private var previousPoint = CGPoint.zero
    private var chrome: ScreenshotEditorSelectionChrome?
    private var handle: FrozenSelectionHandle?
    private var moving = false
    private var creating = false
    private var pointerTracking: NSTrackingArea?

    var globalSelection: CGRect { selection.offsetBy(dx: context.screenFrame.minX, dy: context.screenFrame.minY) }

    init(context: FrozenSelectionContext, canvas: ScreenshotEditorCanvas) {
        self.context = context
        self.canvas = canvas
        self.selection = context.localSelection
        super.init(frame: CGRect(origin: .zero, size: context.screenFrame.size))
        canvas.showsBackdropDirectly = !context.isWindowComposition
        canvas.useFrozenEffects(NSImage(cgImage: context.image, size: context.screenFrame.size), origin: selection.origin)
        canvas.frame = selection
        addSubview(canvas)
        canvas.onRegionDragBegan = { [weak self] event in self?.beginMovingRegion(event) }
        canvas.onRegionDragged = { [weak self] event in self?.mouseDragged(with: event) }
        canvas.onRegionDragEnded = { [weak self] event in self?.mouseUp(with: event) }
        canvas.overlayCursor = { [weak self] point in
            guard let self else { return nil }
            return self.pointerCursor(at: self.convert(point, from: self.canvas))
        }
        let chrome = ScreenshotEditorSelectionChrome()
        chrome.frame = bounds; chrome.autoresizingMask = [.width, .height]
        chrome.selection = selection
        chrome.cornerRadii = canvas.outputCornerRadii
        addSubview(chrome)
        self.chrome = chrome
        setAccessibilityLabel(L10n.text("screenshotSelectionDragTheBorderOrAny"))
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let backdrop = superview as? FrozenScreenshotBackdrop {
            backdrop.drawSelection(border: nil, details: nil, color: NSColor.clear.cgColor)
        }
        refreshBackdropMask()
    }

    private func refreshBackdropMask() {
        (superview as? FrozenScreenshotBackdrop)?.reveal(
            context.isWindowComposition ? [] : [selection], cornerRadii: canvas.outputCornerRadii)
    }
    private func selectedHandle(at point: CGPoint) -> FrozenSelectionHandle? {
        FrozenSelectionHandle.allCases.first {
            let handle = $0.point(in: selection)
            return abs(point.x - handle.x) <= Design.ScreenshotEditor.handleSize && abs(point.y - handle.y) <= Design.ScreenshotEditor.handleSize
        }
    }
    private func onBorder(_ point: CGPoint) -> Bool {
        let tolerance = Design.ScreenshotEditor.handleSize / 2
        return selection.insetBy(dx: -tolerance, dy: -tolerance).contains(point) && !selection.insetBy(dx: tolerance, dy: tolerance).contains(point)
    }
    private func resizeCursor(_ handle: FrozenSelectionHandle) -> NSCursor {
        switch handle {
        case .left, .right: return ScreenshotEditCursor.horizontal.cursor
        case .top, .bottom: return ScreenshotEditCursor.vertical.cursor
        case .topRight, .bottomLeft: return ScreenshotEditCursor.diagonalUp.cursor
        case .topLeft, .bottomRight: return ScreenshotEditCursor.diagonalDown.cursor
        }
    }
    private func pointerCursor(at point: CGPoint) -> NSCursor? {
        if let handle = selectedHandle(at: point) { return resizeCursor(handle) }
        if onBorder(point) { return .openHand }
        return nil
    }
    private func updatePointerCursor(at point: CGPoint) {
        if let cursor = pointerCursor(at: point) {
            cursor.set()
        } else if !selection.contains(point) || canvas.isPlacingAnnotation {
            NSCursor.arrow.set()
        } else {
            canvas.setPointer(at: canvas.convert(point, from: self))
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(tracking); pointerTracking = tracking
    }
    override func mouseMoved(with event: NSEvent) {
        updatePointerCursor(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
    override func cursorUpdate(with event: NSEvent) {
        updatePointerCursor(at: convert(event.locationInWindow, from: nil))
    }
    override func resetCursorRects() {
        let t = Design.ScreenshotEditor.handleSize
        let border = t / 2
        // Register native arrow cursor rects for the surrounding backdrop rather than relying solely on mouseMoved to override the previous hand cursor.
        let outside = [
            CGRect(x: bounds.minX, y: bounds.minY, width: selection.minX - bounds.minX, height: bounds.height),
            CGRect(x: selection.maxX, y: bounds.minY, width: bounds.maxX - selection.maxX, height: bounds.height),
            CGRect(x: selection.minX, y: bounds.minY, width: selection.width, height: selection.minY - bounds.minY),
            CGRect(x: selection.minX, y: selection.maxY, width: selection.width, height: bounds.maxY - selection.maxY)
        ]
        for rect in outside where !rect.isEmpty { addCursorRect(rect.intersection(bounds), cursor: .arrow) }
        let outer = selection.insetBy(dx: -border, dy: -border)
        for strip in [
            CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: t),
            CGRect(x: outer.minX, y: outer.maxY - t, width: outer.width, height: t),
            CGRect(x: outer.minX, y: outer.minY, width: t, height: outer.height),
            CGRect(x: outer.maxX - t, y: outer.minY, width: t, height: outer.height)
        ] {
            let clipped = strip.intersection(bounds)
            if !clipped.isEmpty { addCursorRect(clipped, cursor: .openHand) }
        }
        for handle in FrozenSelectionHandle.allCases {
            let point = handle.point(in: selection)
            let rect = CGRect(x: point.x - t, y: point.y - t, width: t * 2, height: t * 2).intersection(bounds)
            if !rect.isEmpty { addCursorRect(rect, cursor: resizeCursor(handle)) }
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point) else { return nil }
        if selectedHandle(at: point) != nil || onBorder(point) { return self }
        return super.hitTest(point)
    }
    private func beginMovingRegion(_ event: NSEvent) {
        onInteraction?(); canvas.commitText()
        anchor = convert(event.locationInWindow, from: nil)
        baseline = selection; previousPoint = FrozenSelectionGeometry.movingAnchor(for: anchor)
        moving = true; creating = false; handle = nil
    }
    override func mouseDown(with event: NSEvent) {
        onInteraction?()
        canvas.commitText(); canvas.selected = nil
        anchor = convert(event.locationInWindow, from: nil)
        baseline = selection
        previousPoint = FrozenSelectionGeometry.movingAnchor(for: anchor)
        handle = selectedHandle(at: anchor)
        moving = handle == nil && onBorder(anchor)
        creating = handle == nil && !moving
        if let handle { resizeCursor(handle).set() } else if moving { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with event: NSEvent) {
        onInteraction?()
        let point = convert(event.locationInWindow, from: nil)
        let changed: CGRect
        if let handle {
            resizeCursor(handle).set()
            changed = ScreenshotSelectionSizing.dragged(baseline, handle: handle, to: point, ratio: aspectRatio, context: context)
        } else if moving {
            NSCursor.closedHand.set()
            changed = FrozenSelectionGeometry.moved(selection, from: previousPoint, to: point, within: bounds.size)
            previousPoint = FrozenSelectionGeometry.movingAnchor(for: point)
        } else if creating {
            let initial = CGRect(origin: anchor, size: .zero)
            changed = ScreenshotSelectionSizing.dragged(initial, handle: .topRight, to: point, ratio: aspectRatio, context: context)
        } else { return }
        replaceSelection(changed)
        if handle == nil, !moving, !selection.contains(point) { NSCursor.arrow.set() }
    }
    override func mouseUp(with event: NSEvent) {
        let endedDrag = isDraggingSelection
        handle = nil; moving = false; creating = false
        if endedDrag { onSelectionDragEnded?() }
        updatePointerCursor(at: convert(event.locationInWindow, from: nil))
    }
    func refreshCornerAppearance() { chrome?.cornerRadii = canvas.outputCornerRadii; refreshBackdropMask() }
    var pixelSize: CGSize { ScreenshotSelectionSizing.pixelSize(selection, context: context) }
    func setPixelSize(width: Int? = nil, height: Int? = nil) {
        replaceSelection(ScreenshotSelectionSizing.resized(selection, width: width, height: height, ratio: aspectRatio, context: context))
    }
    func setAspectRatio(_ ratio: ScreenshotAspectRatio) {
        aspectRatio = ratio
        if ratio != .free { replaceSelection(ScreenshotSelectionSizing.resized(selection, ratio: ratio, context: context)) }
    }
    func replaceSelection(_ rect: CGRect) {
        guard rect.width > 0, rect.height > 0, rect != selection,
              let image = context.croppedImage(in: rect) else { return }
        let delta = CGPoint(x: selection.minX - rect.minX, y: selection.minY - rect.minY)
        canvas.replaceImage(image, rebasing: delta)
        selection = rect
        chrome?.selection = rect
        chrome?.cornerRadii = canvas.outputCornerRadii
        canvas.frame = rect
        refreshBackdropMask()
        window?.invalidateCursorRects(for: self)
        onSelectionChanged?()
    }
    func releaseBackingResources() {
        chrome?.releaseLayers()
        chrome?.removeFromSuperview()
        chrome = nil
        canvas.removeFromSuperview()
    }
    override func rightMouseDown(with event: NSEvent) { canvas.onCancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { canvas.onCancel?() } else { super.keyDown(with: event) }
    }
}

final class ScreenshotEditorOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var frozenBackdrop: FrozenScreenshotBackdrop? { contentView as? FrozenScreenshotBackdrop }
    var frozenSelectionView: FrozenSelectionView? { frozenBackdrop?.interaction as? FrozenSelectionView }

    override func close() {
        let backdrop = frozenBackdrop
        super.close()
        if let backdrop, contentView === backdrop {
            makeFirstResponder(nil)
            backdrop.releaseFrame()
            contentView = nil
        }
    }
}

private final class ScreenshotEditorSelectionChrome: ThemedDrawingView {
    private let borderLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    var selection = CGRect.zero { didSet { updateChromeLayers() } }
    var cornerRadii = CGSize.zero { didSet { updateChromeLayers() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        borderLayer.fillColor = nil
        borderLayer.lineWidth = Design.ScreenshotCapture.borderWidth
        handlesLayer.strokeColor = nil
        root.addSublayer(borderLayer)
        root.addSublayer(handlesLayer)
        layer = root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); updateChromeLayers() }
    override func updateLayer() { updateChromeLayers() }
    override func applyTheme(_ palette: ThemePalette) { super.applyTheme(palette); updateChromeLayers() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateChromeLayers() }

    func releaseLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.path = nil
        handlesLayer.path = nil
        layer?.contents = nil
        CATransaction.commit()
    }

    private func updateChromeLayers() {
        var accent: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accent = theme.captureAccent.cgColor
        }
        let handles = CGMutablePath()
        let size = Design.ScreenshotEditor.handleSize
        for handle in FrozenSelectionHandle.allCases {
            let point = handle.point(in: selection)
            handles.addRect(CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.frame = bounds
        handlesLayer.frame = bounds
        borderLayer.strokeColor = accent
        handlesLayer.fillColor = accent
        borderLayer.path = selection.isEmpty
            ? nil
            : RoundedRectPath.make(selection, cornerRadii: cornerRadii)
        handlesLayer.path = selection.isEmpty ? nil : handles
        CATransaction.commit()
    }
}
