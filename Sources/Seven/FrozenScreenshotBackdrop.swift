import AppKit
import QuartzCore

/// Displays one frozen frame while exchanging the interactive selection and editing views.
@MainActor final class FrozenScreenshotBackdrop: NSView {
    private let layers: FrozenScreenshotLayers
    private(set) var interaction: NSView?

    init(frame: CGRect, image: CGImage?) {
        layers = FrozenScreenshotLayers(frame: CGRect(origin: .zero, size: frame.size), image: image)
        super.init(frame: frame)
        autoresizesSubviews = true
        addSubview(layers)
    }

    required init?(coder: NSCoder) { nil }

    func install(_ view: NSView) {
        interaction?.removeFromSuperview()
        interaction = view
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    func reveal(_ rects: [CGRect], cornerRadii: CGSize) {
        layers.reveal(rects, cornerRadii: cornerRadii)
    }

    func drawSelection(border: CGPath?, details: CGPath?, color: CGColor, dashPattern: [NSNumber]? = nil) {
        layers.drawSelection(border: border, details: details, color: color, dashPattern: dashPattern)
    }

    func releaseFrame() {
        interaction?.removeFromSuperview()
        interaction = nil
        layers.releaseFrame()
    }
}

@MainActor private final class FrozenScreenshotLayers: NSView {
    private let background = CALayer()
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let details = CAShapeLayer()

    init(frame: CGRect, image: CGImage?) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        let root = CALayer()
        root.masksToBounds = true
        root.addSublayer(background)
        root.addSublayer(shade)
        root.addSublayer(border)
        root.addSublayer(details)
        background.frame = bounds
        background.contents = image
        background.contentsGravity = .resize
        shade.frame = bounds
        shade.fillRule = .evenOdd
        shade.fillColor = Design.ScreenshotCapture.maskFill.cgColor
        border.frame = bounds
        border.fillColor = nil
        border.lineWidth = Design.ScreenshotCapture.borderWidth
        details.frame = bounds
        details.fillColor = nil
        details.lineWidth = Design.ScreenshotCapture.cornerWidth
        layer = root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func reveal(_ rects: [CGRect], cornerRadii: CGSize) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.path = FrozenCaptureMask.shadePath(in: bounds, revealing: rects, cornerRadii: cornerRadii)
        CATransaction.commit()
    }

    func drawSelection(border outline: CGPath?, details marks: CGPath?, color: CGColor, dashPattern: [NSNumber]? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.path = outline
        border.strokeColor = color
        border.lineDashPattern = dashPattern
        details.path = marks
        details.strokeColor = color
        CATransaction.commit()
    }

    func releaseFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.contents = nil
        shade.path = nil
        border.path = nil
        details.path = nil
        CATransaction.commit()
    }
}
