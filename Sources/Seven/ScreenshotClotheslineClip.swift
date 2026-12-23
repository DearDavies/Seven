import AppKit

/// The metal peg holding a card to the line. It parts a little under the pointer, since pressing it lets the card drop.
@MainActor
final class ScreenshotClotheslineClip: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline

    /// Replaces the metal while the card is selected or was just copied.
    var tint: NSColor? { didSet { if tint != oldValue { needsDisplay = true } } }
    /// How far the peg is parted, from 0 to 1.
    @objc private dynamic var openness: CGFloat = 0 { didSet { if openness != oldValue { needsDisplay = true } } }
    private(set) var isOpen = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: CGRect(origin: .zero, size: Token.pegSize).insetBy(dx: -Token.pegBleed, dy: -Token.pegBleed))
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "openness" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    /// Places the peg on a card whose top edge is at `y`, centered at `x`.
    func hang(over x: CGFloat, y: CGFloat) {
        setFrameOrigin(CGPoint(x: x - bounds.width / 2, y: y - Token.cardOffset - Token.pegRise - Token.pegBleed))
    }

    func setOpen(_ open: Bool, animated: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated && !Design.Motion.reduced ? Design.Motion.fast : 0
            animator().openness = open ? 1 : 0
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let peg = bounds.insetBy(dx: Token.pegBleed, dy: Token.pegBleed)
        guard openness > 0 else { drawPeg(peg, in: context); return }
        // Each half turns about the spring, so the jaws part below it while the handles close above.
        let spring = CGPoint(x: peg.midX, y: peg.minY + Token.pegSlot.midY)
        for side: CGFloat in [-1, 1] {
            context.saveGState()
            context.translateBy(x: spring.x, y: spring.y)
            context.rotate(by: -side * Token.pegOpenAngle * openness * .pi / 180)
            context.translateBy(x: -spring.x, y: -spring.y)
            context.clip(to: CGRect(x: side < 0 ? bounds.minX : peg.midX, y: bounds.minY, width: bounds.width / 2, height: bounds.height))
            drawPeg(peg, in: context)
            context.restoreGState()
        }
    }

    private func drawPeg(_ peg: CGRect, in context: CGContext) {
        let path = NSBezierPath(roundedRect: peg, xRadius: Token.pegRadius, yRadius: Token.pegRadius)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -Token.lineShadowOffset), blur: Design.Space.xs,
                          color: Token.shadowColor.cgColor)
        (tint ?? Token.pegColors[2]).setFill()
        path.fill()
        context.restoreGState()
        if tint == nil {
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
