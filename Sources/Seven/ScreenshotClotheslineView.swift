import AppKit
import QuartzCore

/// Shows and animates the hanging cards. The shelf panel owns the entries, toolbar and actions.
@MainActor
final class ScreenshotClotheslineView: NSView, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.Clothesline

    let emptyLabel = NSTextField(labelWithString: "")
    var onClick: (UUID, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var onAction: (ScreenshotShelfPanel.Action, UUID) -> Void = { _, _ in }
    /// A card was slid to another place; gives every card in its new order.
    var onReorder: ([UUID]) -> Void = { _ in }
    var onDrag: (UUID, ScreenshotClotheslinePeg, NSEvent) -> Void = { _, _, _ in }
    /// The entry's cached thumbnail, or nil when it has to be drawn again.
    var thumbnail: (ScreenshotShelfStore.Entry) -> NSImage? = { _ in nil }
    var restoreThumbnail: (ScreenshotShelfStore.Entry) async -> NSImage? = { _ in nil }
    /// The pixel size of a copied picture's or video's thumbnail, once drawn.
    var coverSize: (ScreenshotShelfStore.Entry) -> CGSize? = { _ in nil }
    var pixelDimensions: (UUID) -> CGSize? = { _ in nil }

    var toolbarRect: CGRect = .zero { didSet { needsLayout = true } }
    private(set) var motion = ScreenshotClotheslineMotion()
    private(set) var pegs: [UUID: ScreenshotClotheslinePeg] = [:]
    private var entries: [ScreenshotShelfStore.Entry] = []
    private var falling: [(peg: ScreenshotClotheslinePeg, start: CFTimeInterval, frame: CGRect, angle: CGFloat, turn: CGFloat)] = []
    /// Pegs whose card was let go, still on the line for a moment.
    private var emptyClips: [(clip: ScreenshotClotheslineClip, start: CFTimeInterval)] = []
    private var unclippingID: UUID?
    private let line = ScreenshotClotheslineRope()
    /// Holds the cards, faded at both ends of the line.
    private let rail = ScreenshotClotheslineRail()
    private let emptyBacking = ScreenshotToolbarSurface(cornerRadius: Design.Space.s)
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var lastScroll: CFTimeInterval = -.infinity
    private var selection: [UUID] = []
    private var copiedIDs: Set<UUID> = []
    private var focusID: UUID?
    private var hoveredID: UUID?
    /// Where the pointer was last seen on the line and which way it was going, to tell how it swept off a card.
    private var lastPointerX: CGFloat?
    private var pointerDirection: CGFloat = 0
    private var heldIDs: Set<UUID> = []
    /// Where the sliding card started and the order before it.
    private var slide: (center: CGFloat, order: [UUID])?
    var animates = true { didSet { motion.isStill = !animates } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        emptyLabel.font = Design.Text.body.nsFont
        emptyLabel.lineBreakMode = .byTruncatingTail
        for view in [line, rail, emptyBacking, emptyLabel] { addSubview(view) }
        rail.setAccessibilityElement(true)
        rail.setAccessibilityRole(.list)
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) { emptyLabel.textColor = palette.inkSecondary }

    // MARK: Measures

    /// The toolbar, line and cards, with a little room to aim. Leaving this band closes the shelf.
    static func bandHeight(width: CGFloat) -> CGFloat {
        ceil(ScreenshotShelfSurface.floatingHeight + Token.lineTop + Token.sag(width: width) + Token.cardOffset + Token.tallPictureHeight + 2 * Token.glassInset + Design.Space.l)
    }

    /// The band plus the space cards fall through.
    static func windowHeight(width: CGFloat) -> CGFloat { bandHeight(width: width) + Token.fallDistance }

    // MARK: Content

    /// Shows `entries`, newest first. `opening` starts them swinging; otherwise new ones clip on and missing ones fall.
    func show(_ newEntries: [ScreenshotShelfStore.Entry], opening: Bool = false, switching: Bool = false, showsEmptyMessage: Bool = true) {
        let kept = Set(newEntries.map(\.id))
        motion.width = bounds.width
        if opening || switching { motion.scrollToStart() }
        let leaving = entries.filter { !kept.contains($0.id) }.compactMap { pegs.removeValue(forKey: $0.id) }
        if opening || switching || !animates {
            leaving.forEach { $0.removeFromSuperview() }
        } else {
            startFalling(leaving)
        }
        if let hoveredID, !kept.contains(hoveredID) { setHovered(nil) }
        entries = newEntries
        motion.hang(newEntries.map { ($0.id, cardSize(for: $0)) }, arriving: !opening && !switching)
        if switching { motion.settle() }
        if opening { motion.swingOnOpening() }
        let isEmpty = newEntries.isEmpty && showsEmptyMessage
        emptyLabel.isHidden = !isEmpty
        emptyBacking.isHidden = !isEmpty
        place()
        wake()
    }

    private func cardSize(for entry: ScreenshotShelfStore.Entry) -> CGSize {
        ScreenshotClotheslineMotion.cardSize(for: entry, cover: entry.fileLook?.isMedia == true ? coverSize(entry) : nil)
    }

    /// A copied picture's or video's card hangs in a wide stand-in until its cover is drawn, then takes the cover's shape.
    private func fitCover(of entry: ScreenshotShelfStore.Entry, peg: ScreenshotClotheslinePeg) {
        // Not while a card is in hand, which would lose its view under the pointer; the next showing fits it.
        guard entry.fileLook?.isMedia == true, pegs[entry.id] === peg, !isHandlingCard,
              let model = motion.pegs.first(where: { $0.id == entry.id }), cardSize(for: entry) != model.size else { return }
        // A card's size is fixed when it is made, so the next placing makes it again at the new size.
        pegs.removeValue(forKey: entry.id)?.removeFromSuperview()
        motion.hang(entries.map { ($0.id, cardSize(for: $0)) }, arriving: false)
        place()
        wake()
    }

    func refreshLanguage(title: String) {
        rail.setAccessibilityLabel(title)
        for peg in pegs.values { describe(peg) }
        needsLayout = true
    }

    func setSelection(_ ids: [UUID]) {
        selection = ids
        pegs.values.forEach(refresh)
    }

    func setCopied(_ ids: Set<UUID>) {
        copiedIDs = ids
        pegs.values.forEach(refresh)
        guard !ids.isEmpty else { return }
        ids.forEach { motion.nudge($0) }
        wake()
    }

    /// Shows the keyboard's card and brings it into view; nil hides the focus ring.
    func setFocus(_ id: UUID?, reveal: Bool) {
        focusID = id
        if let id, reveal { motion.reveal(id) }
        pegs.values.forEach(refresh)
        updateStraightened()
        place()
        wake()
    }

    /// Fades the dragged cards on the line while the line springs up without them.
    func hold(_ ids: [UUID]) {
        heldIDs = Set(ids)
        setHovered(nil)
        pegs.values.forEach(refresh)
        motion.release(ids)
        motion.unloaded = heldIDs
        wake()
    }

    /// Puts dragged cards back; after a drop somewhere else they were only copied and never left.
    func returnHeld(clipping: Bool) {
        let ids = Array(heldIDs)
        heldIDs = []
        motion.unloaded = []
        pegs.values.forEach(refresh)
        if clipping { motion.clipBack(ids) }
        wake()
    }

    private func refresh(_ peg: ScreenshotClotheslinePeg) {
        let id = peg.entry.id
        peg.selectionOrder = selection.firstIndex(of: id).map { $0 + 1 }
        peg.selectionActive = !selection.isEmpty
        peg.hasKeyboardFocus = focusID == id
        peg.hovered = hoveredID == id
        peg.isHeld = heldIDs.contains(id)
        peg.showCopied(copiedIDs.contains(id))
    }

    private func describe(_ peg: ScreenshotClotheslinePeg) {
        peg.setAccessibilityLabel(ScreenshotShelfCard.caption(for: peg.entry, pixels: pixelDimensions(peg.entry.id)).spoken)
        var actions: [ScreenshotShelfPanel.Action] = [.delete]
        if peg.entry.isImage { actions = [.edit, .pin, .delete] }
        let id = peg.entry.id
        peg.setAccessibilityCustomActions(actions.map { action in
            NSAccessibilityCustomAction(name: L10n.text(action.key)) { [weak self] in
                self?.onAction(action, id)
                return true
            }
        })
    }

    private func makePeg(for entry: ScreenshotShelfStore.Entry, size: CGSize) -> ScreenshotClotheslinePeg {
        let peg = ScreenshotClotheslinePeg(entry: entry, size: size)
        let id = entry.id
        if !animates { peg.tearDistance = Design.ScreenshotShelf.dragThreshold }
        peg.onClick = { [weak self] modifiers in self?.onClick(id, modifiers) }
        peg.onToggleSelection = { [weak self] in self?.onClick(id, .command) }
        peg.onUnclip = { [weak self] in
            guard let self else { return }
            unclippingID = id
            onAction(.delete, id)
            unclippingID = nil
        }
        peg.onPull = { [weak self] offset in
            guard let self else { return }
            motion.pull = offset.map { (id, $0) }
            wake()
        }
        peg.onSlide = { [weak self] distance in
            guard let self, let model = motion.pegs.first(where: { $0.id == id }) else { return }
            let start = slide ?? (motion.screenX(of: model), motion.pegs.map(\.id))
            slide = start
            motion.carry(id, to: start.center + distance)
            place()
            wake()
        }
        peg.onSlideEnd = { [weak self] kept in
            guard let self, let start = slide else { return }
            slide = nil
            if kept { motion.letGo() } else { motion.letGo(restoring: start.order) }
            let order = motion.pegs.map(\.id)
            if order != start.order { onReorder(order) }
            wake()
        }
        peg.onTear = { [weak self, weak peg] event in
            guard let self, let peg else { return }
            onDrag(id, peg, event)
        }
        if let image = thumbnail(entry) {
            peg.image = image
        } else {
            Task { [weak self, weak peg] in
                let image = await self?.restoreThumbnail(entry)
                guard let self, let peg else { return }
                peg.image = image
                if image != nil { fitCover(of: entry, peg: peg) }
            }
        }
        describe(peg)
        refresh(peg)
        rail.addSubview(peg)
        return peg
    }

    // MARK: Falling

    private func startFalling(_ leaving: [ScreenshotClotheslinePeg]) {
        let now = CACurrentMediaTime()
        for (index, peg) in leaving.enumerated() {
            guard let model = motion.pegs.first(where: { $0.id == peg.entry.id }) else { peg.removeFromSuperview(); continue }
            peg.hovered = false
            if peg.entry.id == unclippingID { leaveClip(of: peg, at: now) }
            peg.clipHovered = false
            peg.selectionOrder = nil
            peg.selectionActive = false
            peg.setAccessibilityElement(false)
            let wait = min(Double(index) * Token.fallStagger, Token.fallStaggerLimit)
            falling.append((peg, now + wait, peg.frame, model.rotation, model.lean < 0 ? -1 : 1))
        }
    }

    private func leaveClip(of peg: ScreenshotClotheslinePeg, at now: CFTimeInterval) {
        peg.loseClip()
        let clip = ScreenshotClotheslineClip()
        clip.hang(over: peg.frame.midX, y: peg.frame.minY)
        clip.setOpen(true, animated: false)
        rail.addSubview(clip)
        ThemeManager.shared.register(clip)
        emptyClips.append((clip, now + Token.pegLinger))
    }

    /// How long until every card taken off `count` at once has fallen.
    static func fallTime(count: Int) -> TimeInterval {
        Token.fallDuration + min(Double(max(0, count - 1)) * Token.fallStagger, Token.fallStaggerLimit)
    }

    private func advanceFalling(at now: CFTimeInterval) {
        falling.removeAll { item in
            let progress = (now - item.start) / Token.fallDuration
            guard progress < 1 else { item.peg.removeFromSuperview(); return true }
            guard progress > 0 else { return false }
            let eased = CGFloat(progress * progress * progress)
            item.peg.swing(by: item.angle + item.turn * Token.fallAngle * eased, offset: CGVector(dx: 0, dy: Token.fallDistance * eased))
            item.peg.alphaValue = 1 - eased
            return false
        }
        emptyClips.removeAll { item in
            let progress = (now - item.start) / Token.pegFade
            guard progress < 1 else { item.clip.removeFromSuperview(); return true }
            item.clip.alphaValue = 1 - max(0, progress)
            return false
        }
    }

    // MARK: Frames

    /// Lets the line move until everything is at rest again; at rest nothing runs.
    private func wake() {
        guard animates, window != nil else {
            motion.settle()
            place()
            return
        }
        guard displayLink == nil else { return }
        lastFrame = CACurrentMediaTime()
        let link = displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let moving = motion.advance(by: now - lastFrame)
        lastFrame = now
        place()
        advanceFalling(at: now)
        if !moving, falling.isEmpty, emptyClips.isEmpty { stopFrames() }
    }

    private func stopFrames() {
        displayLink?.invalidate()
        displayLink = nil
    }

    var isMoving: Bool { displayLink != nil }

    /// Ends all motion and lets go of every card, for a closed shelf.
    func tearDown() {
        stopFrames()
        falling.forEach { $0.peg.removeFromSuperview() }
        falling = []
        emptyClips.forEach { $0.clip.removeFromSuperview() }
        emptyClips = []
        pegs.values.forEach { $0.removeFromSuperview() }
        pegs = [:]
        entries = []
        motion = ScreenshotClotheslineMotion()
        motion.isStill = !animates
        slide = nil
        selection = []
        heldIDs = []
        copiedIDs = []
        focusID = nil
        setHovered(nil)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopFrames() }
    }

    override func layout() {
        super.layout()
        motion.width = bounds.width
        line.frame = bounds
        rail.frame = bounds
        place()
    }

    private func placeEmptyMessage(on shape: ScreenshotClotheslineMotion.LineShape) {
        let center = bounds.midX
        let inset = Design.Space.m
        let width = min(ceil(emptyLabel.intrinsicContentSize.width), max(0, bounds.width - 4 * inset))
        let frame = CGRect(x: (center - width / 2).rounded(), y: shape.y(at: center) + Token.cardOffset + Design.Space.s,
                           width: width, height: ceil(emptyLabel.intrinsicContentSize.height)).insetBy(dx: -inset, dy: -Design.Space.s)
        emptyBacking.frame = frame
        emptyLabel.frame = frame.insetBy(dx: Design.Space.m, dy: Design.Space.s)
    }

    /// Puts every view where the motion says it is. Only cards near the screen have views and decoded thumbnails.
    private func place() {
        guard bounds.width > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Worked out once for the whole frame: the line and every card on it read the same shape.
        let shape = motion.lineShape(below: toolbarRect)
        for model in motion.pegs {
            let center = motion.screenX(of: model)
            let reach = model.size.width / 2 + Token.cardBleed
            guard center + reach > 0, center - reach < bounds.width else {
                pegs.removeValue(forKey: model.id)?.removeFromSuperview()
                continue
            }
            let peg: ScreenshotClotheslinePeg
            if let existing = pegs[model.id] {
                peg = existing
            } else if let entry = entries.first(where: { $0.id == model.id }) {
                peg = makePeg(for: entry, size: model.size)
                pegs[model.id] = peg
            } else { continue }
            let x = center - model.size.width / 2
            let y = shape.y(at: center) + Token.cardOffset
            // Frames stay on whole pixels so a card at rest is sharp; the rest of the movement goes to the layer.
            let origin = CGPoint(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale)
            if peg.frame.origin != origin { peg.setFrameOrigin(origin) }
            peg.swing(by: model.rotation, offset: CGVector(dx: 0, dy: model.drop), lift: model.lift)
            peg.layer?.zPosition = model.id == motion.carried?.id ? 3 : model.drop != 0 ? 2 : model.id == hoveredID || model.id == focusID ? 1 : 0
        }
        line.update { shape.y(at: $0) }
        placeEmptyMessage(on: shape)
    }

    // MARK: Pointer

    /// The card under `point`; the one in focus wins where cards overlap.
    func entryID(at point: CGPoint) -> UUID? {
        guard !isOnEmptyClip(point) else { return nil }
        if let hoveredID, takes(point, hoveredID) { return hoveredID }
        return motion.pegs.last { takes(point, $0.id) }?.id
    }

    /// A second click right after a card dropped must neither drop the next one nor count as outside the shelf.
    private func isOnEmptyClip(_ point: CGPoint) -> Bool { emptyClips.contains { $0.clip.frame.contains(point) } }

    private func takes(_ point: CGPoint, _ id: UUID) -> Bool {
        guard let peg = pegs[id] else { return false }
        return peg.grabFrame.contains(point) || peg.clipFrame.contains(point)
    }

    /// Whether the shelf wants the pointer at `point`. Everywhere else belongs to the app behind.
    func isInteractive(at point: CGPoint) -> Bool {
        isOnEmptyClip(point) || entryID(at: point) != nil
    }

    /// A press or a scroll in progress keeps the pointer even while it passes over a gap.
    var holdsPointer: Bool {
        CACurrentMediaTime() - lastScroll < Token.scrollHold || pegs.values.contains { $0.isPressed }
    }

    /// A card is in the user's hand: pressed, slid along the line, tugged, or dragged out of the shelf. Whatever must not
    /// move a card's view from under the pointer asks this, so a new way of handling cards is added here once. Taking a
    /// card off its peg happens within one call and needs no entry.
    private var isHandlingCard: Bool {
        !heldIDs.isEmpty || slide != nil || motion.carried != nil || motion.pull != nil || pegs.values.contains(where: \.isPressed)
    }

    var isCardSliding: Bool { pegs.values.contains { $0.isSliding } }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return entryID(at: local).flatMap { pegs[$0] } ?? (bounds.contains(local) && (holdsPointer || isOnEmptyClip(local)) ? self : nil)
    }

    /// Follows the pointer; nil means it left the shelf.
    func trackPointer(_ point: CGPoint?) {
        guard !isHandlingCard, !motion.isScrolling else { return }
        let swept = hoveredID
        if let point {
            if let lastPointerX, point.x != lastPointerX { pointerDirection = point.x - lastPointerX }
            lastPointerX = point.x
            setHovered(entryID(at: point))
            if let hoveredID, let peg = pegs[hoveredID] { peg.clipHovered = peg.clipFrame.contains(point) }
        } else {
            // Off every card, into a gap or off the line: the pointer went on the way it was going.
            lastPointerX = nil
            setHovered(nil)
        }
        if let swept, swept != hoveredID { motion.brush(swept, direction: pointerDirection) }
    }

    private func setHovered(_ id: UUID?) {
        guard hoveredID != id else { return }
        if let hoveredID, let peg = pegs[hoveredID] {
            peg.hovered = false
            peg.clipHovered = false
        }
        hoveredID = id
        if let id, let peg = pegs[id] {
            peg.hovered = true
        }
        updateStraightened()
        wake()
    }

    var hoveredEntryID: UUID? { hoveredID }

    private func updateStraightened() { motion.straightened = hoveredID ?? focusID }

    override func scrollWheel(with event: NSEvent) {
        lastScroll = CACurrentMediaTime()
        let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = sideways ? event.scrollingDeltaX : event.scrollingDeltaY
        motion.scroll(by: -(event.hasPreciseScrollingDeltas ? delta : delta * Design.ScreenshotShelf.wheelLineStep))
        place()
        wake()
    }
}

/// The line itself, with a soft shadow below it.
@MainActor
private final class ScreenshotClotheslineRope: NSView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    private let rope = CAShapeLayer()
    private let shade = CAShapeLayer()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for (shape, color) in [(shade, Token.shadowColor), (rope, Token.lineColor)] {
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = Token.lineWidth
            layer?.addSublayer(shape)
        }
    }

    required init?(coder: NSCoder) { nil }

    func update(_ height: (CGFloat) -> CGFloat) {
        let path = CGMutablePath()
        let step: CGFloat = 8
        var x: CGFloat = -step
        path.move(to: CGPoint(x: x, y: height(x)))
        while x < bounds.width + step {
            x += step
            path.addLine(to: CGPoint(x: x, y: height(x)))
        }
        rope.path = path
        var down = CGAffineTransform(translationX: 0, y: Token.lineShadowOffset)
        shade.path = path.copy(using: &down)
    }
}

/// The cards' container. Its mask fades cards out toward both ends.
@MainActor
private final class ScreenshotClotheslineRail: NSView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    private let fade = CAGradientLayer()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.mask = fade
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        fade.colors = [clear, opaque, opaque, clear]
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let edge = min(0.5, Token.edgeFade / max(1, bounds.width))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.locations = [0, edge, 1 - edge, 1].map { NSNumber(value: Double($0)) }
        CATransaction.commit()
    }
}
