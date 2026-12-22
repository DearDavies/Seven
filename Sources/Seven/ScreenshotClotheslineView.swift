import AppKit
import QuartzCore

/// The clothesline: a line across the top of the screen with every entry pegged to it, and a tag holding the count,
/// Keep Open and Clear. It only shows and animates; the shelf panel owns the entries and every action.
@MainActor
final class ScreenshotClotheslineView: NSView, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.Clothesline

    let emptyLabel = NSTextField(labelWithString: "")
    var countLabel: NSTextField { tagView.countLabel }
    var keepOpenButton: AnimatedSymbolButton { tagView.keepOpenButton }
    var clearButton: SymbolButton { tagView.clearButton }

    var onClick: (UUID, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var onAction: (ScreenshotShelfPanel.Action, UUID) -> Void = { _, _ in }
    /// The tag was let go at a new place; nil is its usual one at the trailing end.
    var onTagMove: (CGFloat?) -> Void = { _ in }
    /// A card was slid to another place; gives every card in its new order.
    var onReorder: ([UUID]) -> Void = { _ in }
    /// The current group's name on the tag was pressed.
    var onPickGroup: (NSView) -> Void = { _ in }
    /// The name typed on the tag; see `ScreenshotShelfTray.onName`.
    var onName: (_ name: String?, _ isFinal: Bool) -> Bool = { _, _ in true }
    var onDrag: (UUID, ScreenshotClotheslinePeg, NSEvent) -> Void = { _, _, _ in }
    /// The entry's cached thumbnail, or nil when it has to be drawn again.
    var thumbnail: (ScreenshotShelfStore.Entry) -> NSImage? = { _ in nil }
    var restoreThumbnail: (ScreenshotShelfStore.Entry) async -> NSImage? = { _ in nil }
    var pixelDimensions: (UUID) -> CGSize? = { _ in nil }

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
    private let tagView = ScreenshotClotheslineTag()
    private let emptyBacking = ScreenshotToolbarSurface(cornerRadius: Token.tagRadius)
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
    /// Where the tag hangs between openings; see `ScreenshotClotheslineMotion.tagPosition`.
    var tagPosition: CGFloat? { didSet { motion.hangTag(at: tagPosition) } }
    private var tagStart: CGFloat = 0
    /// Where the sliding card started and the order before it.
    private var slide: (center: CGFloat, order: [UUID])?
    var animates = true { didSet { motion.isStill = !animates } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        emptyLabel.font = Design.Text.body.nsFont
        tagView.onPickGroup = { [weak self] in self?.onPickGroup($0) }
        tagView.onName = { [weak self] in self?.onName($0, $1) ?? true }
        tagView.onGrab = { [weak self] in
            guard let self else { return }
            tagStart = motion.tagCenter
            motion.holdTag()
            wake()
        }
        tagView.onSlide = { [weak self] distance in
            guard let self else { return }
            motion.slideTag(to: tagStart + distance)
            place()
            wake()
        }
        tagView.onRelease = { [weak self] in
            guard let self else { return }
            motion.releaseTag()
            tagPosition = motion.tagPosition
            onTagMove(tagPosition)
            place()
            wake()
        }
        for view in [line, rail, emptyBacking, emptyLabel, tagView] { addSubview(view) }
        rail.setAccessibilityElement(true)
        rail.setAccessibilityRole(.list)
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) { emptyLabel.textColor = palette.inkSecondary }

    // MARK: Measures

    /// The strip the line and its cards take up, with a little room to aim; leaving it closes the shelf.
    static func bandHeight(width: CGFloat) -> CGFloat {
        ceil(Token.lineTop + Token.sag(width: width) + Token.cardOffset + Token.tallPictureHeight + 2 * Token.glassInset + Design.Space.l)
    }

    /// The band plus the space cards fall through.
    static func windowHeight(width: CGFloat) -> CGFloat { bandHeight(width: width) + Token.fallDistance }

    // MARK: Content

    /// Shows `entries`, newest first. `opening` starts them swinging; otherwise new ones clip on and missing ones fall.
    func show(_ newEntries: [ScreenshotShelfStore.Entry], opening: Bool = false, showsEmptyMessage: Bool = true) {
        let kept = Set(newEntries.map(\.id))
        motion.width = bounds.width
        if opening { motion.scrollToStart() }
        let leaving = entries.filter { !kept.contains($0.id) }.compactMap { pegs.removeValue(forKey: $0.id) }
        if opening || !animates {
            leaving.forEach { $0.removeFromSuperview() }
        } else {
            startFalling(leaving)
        }
        if let hoveredID, !kept.contains(hoveredID) { setHovered(nil) }
        entries = newEntries
        motion.hang(newEntries.map { ($0.id, ScreenshotClotheslineMotion.cardSize(for: $0)) },
                    arriving: !opening)
        if opening { motion.swingOnOpening() }
        let isEmpty = newEntries.isEmpty && showsEmptyMessage
        emptyLabel.isHidden = !isEmpty
        emptyBacking.isHidden = !isEmpty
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
                peg?.image = image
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
        motion.hangTag(at: tagPosition)
        tagView.cancelPress()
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

    private func placeEmptyMessage() {
        let label = emptyLabel.intrinsicContentSize
        let center = motion.trailingLimit / 2
        var frame = CGRect(x: (center - label.width / 2).rounded(), y: motion.lineY(at: center) + Token.cardOffset + Design.Space.s,
                           width: ceil(label.width), height: ceil(label.height)).insetBy(dx: -Design.Space.m, dy: -Design.Space.s)
        // The tag may hang right where the message goes.
        if frame.intersects(tagView.frame) { frame.origin.y = tagView.frame.maxY + Design.Space.s }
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
            let y = motion.lineY(at: center) + Token.cardOffset
            // Frames stay on whole pixels so a card at rest is sharp; the rest of the movement goes to the layer.
            let origin = CGPoint(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale)
            if peg.frame.origin != origin { peg.setFrameOrigin(origin) }
            peg.swing(by: model.rotation, offset: CGVector(dx: 0, dy: model.drop), lift: model.lift)
            peg.layer?.zPosition = model.id == motion.carried?.id ? 3 : model.drop != 0 ? 2 : model.id == hoveredID || model.id == focusID ? 1 : 0
        }
        line.update { motion.lineY(at: $0) }
        rail.reservesTagZone = motion.reservesTagZone
        let tagCenter = motion.tagCenter
        // Wider while a group is being named, it must not reach past the end of the line.
        let tagX = min(max(Design.Space.s, tagCenter - tagView.frame.width / 2), bounds.width - tagView.frame.width - Design.Space.s)
        tagView.setFrameOrigin(CGPoint(x: (tagX * scale).rounded() / scale,
                                       y: (motion.lineY(at: tagCenter) * scale).rounded() / scale))
        tagView.swing(by: motion.tagAngle)
        placeEmptyMessage()
    }

    // MARK: Pointer

    /// The card under `point`; the one in focus wins where cards overlap.
    func entryID(at point: CGPoint) -> UUID? {
        guard !tagView.frame.contains(point), !isOnEmptyClip(point), !motion.reservesTagZone || point.x < bounds.width - Token.tagZone + Token.trailingFade
        else { return nil }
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
        tagView.frame.contains(point) || isOnEmptyClip(point) || entryID(at: point) != nil
    }

    /// A press or a scroll in progress keeps the pointer even while it passes over a gap.
    var holdsPointer: Bool {
        CACurrentMediaTime() - lastScroll < Token.scrollHold || isTagPressed || pegs.values.contains { $0.isPressed }
    }

    /// The tag follows the pointer sideways even when the pointer strays from the line.
    var isTagPressed: Bool { tagView.isPressed }

    /// So does a card being slid.
    var isCardSliding: Bool { pegs.values.contains { $0.isSliding } }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if tagView.frame.contains(local) { return super.hitTest(point) }
        return entryID(at: local).flatMap { pegs[$0] } ?? (bounds.contains(local) && (holdsPointer || isOnEmptyClip(local)) ? self : nil)
    }

    /// Follows the pointer; nil means it left the shelf.
    func trackPointer(_ point: CGPoint?) {
        guard heldIDs.isEmpty, !motion.isScrolling, !isTagPressed, !pegs.values.contains(where: \.isPressed) else { return }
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

    func setKeepOpen(_ on: Bool, animated: Bool) { tagView.setKeepOpen(on, animated: animated) }

    // MARK: Groups

    func setGroup(_ name: String) { tagView.groupButton.name = name }

    func beginNaming(_ name: String) {
        tagView.beginNaming(name)
        place()
        window?.makeFirstResponder(tagView.field)
    }

    func commitNaming() { tagView.commitNaming() }

    func endNaming() {
        tagView.endNaming()
        place()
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

/// The cards' container. Its mask fades cards out toward both ends, and before the tag while it hangs at the trailing one.
@MainActor
private final class ScreenshotClotheslineRail: NSView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    private let fade = CAGradientLayer()
    var reservesTagZone = true { didSet { if reservesTagZone != oldValue { needsLayout = true } } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.mask = fade
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        fade.colors = [clear, opaque, opaque, clear, clear]
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = max(1, bounds.width)
        let end = reservesTagZone ? width - Token.tagZone + Token.trailingFade + Design.Space.xs : width
        let length = reservesTagZone ? Token.trailingFade : Token.leadingFade
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.locations = [0, Token.leadingFade / width, (end - length) / width, end / width, 1].map { NSNumber(value: Double($0)) }
        CATransaction.commit()
    }
}

/// The tag tied to the line: a matte plate with a raised key for the current group, the count set into it, and Keep Open
/// and Clear as two keys in a tray. Dragging it anywhere, its buttons included, slides it along.
@MainActor
private final class ScreenshotClotheslineTag: ThemedDrawingView, NSTextFieldDelegate {
    typealias Token = Design.ScreenshotShelf.Clothesline
    let countLabel = ScreenshotClotheslineCountLabel()
    let keepOpenButton = AnimatedSymbolButton(symbol: "pin", label: L10n.text("screenshotShelf.keepOpen"), size: Token.tagKeyIcon)
    let clearButton = SymbolButton(symbol: "trash", label: L10n.text("screenshotShelf.clearContext"), size: Token.tagKeyIcon)
    let groupButton = ScreenshotClotheslineGroupButton()
    private(set) var field: ScreenshotShelfNameField?
    private let plate = ScreenshotClotheslineTagPlate()
    private let string = ScreenshotClotheslineTagString()

    var onPickGroup: (NSView) -> Void = { _ in }
    var onName: (_ name: String?, _ isFinal: Bool) -> Bool = { _, _ in true }
    var onGrab: () -> Void = {}
    /// How far the pointer is from where it took the tag, to the right.
    var onSlide: (CGFloat) -> Void = { _ in }
    var onRelease: () -> Void = {}
    private var pressPoint: CGPoint?
    private var pressedButton: NSButton?
    private var isSliding = false

    override var isFlipped: Bool { true }

    init() {
        let top = 2 * Token.tagPadding + Token.tagSlotSize.height
        let height = Token.tagString + top + Design.ScreenshotShelf.Tray.tabHeight + Token.tagCountHeight + Token.tagTrayHeight
            + Token.tagPadding
        super.init(frame: CGRect(x: 0, y: 0, width: Token.tagWidth, height: height))
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = Token.shadowColor
        shadow.shadowBlurRadius = Design.ScreenshotEditor.toolbarShadowBlur
        shadow.shadowOffset = Design.ScreenshotEditor.toolbarShadowOffset
        plate.wantsLayer = true
        plate.shadow = shadow
        keepOpenButton.translatesAutoresizingMaskIntoConstraints = true
        clearButton.translatesAutoresizingMaskIntoConstraints = true
        groupButton.target = self
        groupButton.action = #selector(pickGroup)
        for view in [plate, string, groupButton, countLabel, keepOpenButton, clearButton] { addSubview(view) }
        arrange()
    }

    private func arrange() {
        let width = bounds.width, inset = Token.tagPadding
        plate.frame = CGRect(x: 0, y: Token.tagString, width: width, height: bounds.height - Token.tagString)
        string.frame = bounds
        string.needsDisplay = true
        groupButton.frame = CGRect(x: inset, y: plate.frame.minY + 2 * inset + Token.tagSlotSize.height, width: width - 2 * inset,
                                   height: Design.ScreenshotShelf.Tray.tabHeight)
        groupButton.isHidden = field != nil
        field?.frame = groupButton.frame
        // The digits, not the line around them, sit midway between the group key and the tray.
        let line = countLabel.lineHeight, font = ScreenshotClotheslineCountLabel.numberFont
        let middle = groupButton.frame.maxY + Token.tagCountHeight / 2
        countLabel.frame = CGRect(x: 0, y: (middle - font.ascender + font.capHeight / 2).rounded(), width: width, height: line)
        let tray = CGRect(x: inset, y: groupButton.frame.maxY + Token.tagCountHeight, width: width - 2 * inset,
                          height: Token.tagTrayHeight)
        let gap = Token.tagTrayInset
        let keys = tray.insetBy(dx: gap, dy: gap)
        let key = (keys.width - gap) / 2
        keepOpenButton.frame = CGRect(x: keys.minX, y: keys.minY, width: key, height: keys.height)
        clearButton.frame = CGRect(x: keys.maxX - key, y: keys.minY, width: key, height: keys.height)
        plate.tray = tray.offsetBy(dx: 0, dy: -plate.frame.minY)
        plate.keys = [keepOpenButton.frame, clearButton.frame].map { $0.offsetBy(dx: 0, dy: -plate.frame.minY) }
    }

    // MARK: Group

    @objc private func pickGroup() { onPickGroup(groupButton) }

    /// Swaps the group's name for a field, in a wider tag.
    func beginNaming(_ name: String) {
        endNaming()
        let field = ScreenshotShelfNameField(name: name)
        field.delegate = self
        self.field = field
        addSubview(field)
        setFrameSize(CGSize(width: Token.tagNamingWidth, height: frame.height))
        arrange()
    }

    func endNaming() {
        guard let field else { return }
        self.field = nil
        field.delegate = nil
        field.removeFromSuperview()
        setFrameSize(CGSize(width: Token.tagWidth, height: frame.height))
        arrange()
    }

    func commitNaming() {
        guard let field else { return }
        _ = onName(field.stringValue, true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): if !onName(textView.string, false) { NSSound.beep() }
        case #selector(NSResponder.cancelOperation(_:)): _ = onName(nil, true)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { commitNaming() }

    required init?(coder: NSCoder) { nil }

    // MARK: Mouse

    var isPressed: Bool { pressPoint != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Takes presses for the buttons too, since a press may turn into a slide. Everything else, such as their hover and
    /// tooltips, still finds them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let field, hit === field || hit.isDescendant(of: field) { return hit }
        return NSApp.currentEvent?.type == .leftMouseDown ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        pressPoint = event.locationInWindow
        isSliding = false
        pressedButton = button(at: event)
        pressedButton?.highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressPoint else { return }
        let point = event.locationInWindow
        if !isSliding, hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= Design.ScreenshotShelf.dragThreshold {
            isSliding = true
            pressedButton?.highlight(false)
            pressedButton = nil
            onGrab()
        }
        if isSliding { onSlide(point.x - pressPoint.x) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        let slid = isSliding, pressed = pressedButton
        cancelPress()
        if slid { onRelease() } else if let pressed, pressed === button(at: event) { pressed.performClick(nil) }
    }

    /// Forgets a press that the shelf closed under.
    func cancelPress() {
        pressedButton?.highlight(false)
        pressPoint = nil
        pressedButton = nil
        isSliding = false
    }

    private func button(at event: NSEvent) -> NSButton? {
        let point = convert(event.locationInWindow, from: nil)
        return [groupButton, keepOpenButton, clearButton].first { $0.isEnabled && !$0.isHidden && $0.frame.contains(point) }
    }

    func swing(by degrees: CGFloat) {
        layer?.sublayerTransform = ScreenshotClotheslinePeg.turn(in: self, by: degrees, around: CGPoint(x: bounds.midX, y: 0), offset: .zero)
    }

    func setKeepOpen(_ on: Bool, animated: Bool) {
        keepOpenButton.setSymbol(on ? "pin.fill" : "pin", animated: animated)
        if animated, on { keepOpenButton.wiggle() }
        keepOpenButton.setThemeTint(on ? .accent : .inkSecondary)
        keepOpenButton.setAccessibilityValue(L10n.text(on ? "pinned" : "unpinned"))
        plate.pressedKey = on ? 0 : nil
    }

    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        countLabel.palette = palette
    }
}

/// The tag's matte plate, with the tray its two keys sit in. The keys' faces are drawn here, under the buttons.
@MainActor
private final class ScreenshotClotheslineTagPlate: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    var tray = CGRect.zero { didSet { needsDisplay = true } }
    var keys: [CGRect] = [] { didSet { needsDisplay = true } }
    /// The key shown held down, as Keep Open is while it is on.
    var pressedKey: Int? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let hairline = 1 / (window?.backingScaleFactor ?? 1)
        let look = ScreenshotClotheslineKeyFace.Look(theme)
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Token.tagRadius, yRadius: Token.tagRadius)
        NSGradient(starting: look.plateTop, ending: look.plateBottom)?.draw(in: shape, angle: 90)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: hairline / 2, dy: hairline / 2),
                                   xRadius: Token.tagRadius - hairline / 2, yRadius: Token.tagRadius - hairline / 2)
        outline.lineWidth = hairline
        theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).setStroke()
        outline.stroke()
        // A light catching the top edge.
        look.plateHighlight.setFill()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSBezierPath(rect: CGRect(x: 0, y: hairline, width: bounds.width, height: hairline)).fill()
        NSGraphicsContext.restoreGraphicsState()

        look.tray.setFill()
        NSBezierPath(roundedRect: tray, xRadius: Token.tagTrayRadius, yRadius: Token.tagTrayRadius).fill()
        for (index, key) in keys.enumerated() {
            let pressed = index == pressedKey
            ScreenshotClotheslineKeyFace.draw(in: key, radius: Token.tagKeyRadius, palette: theme, pressed: pressed)
        }
    }
}

/// A raised key face: the group key and the tray's keys share it, and a held key takes the accent.
@MainActor
enum ScreenshotClotheslineKeyFace {
    typealias Token = Design.ScreenshotShelf.Clothesline

    /// The tag's colors: fixed ones under the system look, so the plate and its keys stay apart however the panel
    /// resolves system colors, and the theme's own otherwise.
    struct Look {
        let plateTop, plateBottom, plateHighlight, key, keyStroke, keyShadow, tray, chevron, slot, heldFill, heldRing: NSColor

        init(_ palette: ThemePalette) {
            let dark = palette.variant == .dark
            func pick(_ pair: (NSColor, NSColor)) -> NSColor { dark ? pair.1 : pair.0 }
            func strength(_ pair: (CGFloat, CGFloat)) -> CGFloat { dark ? pair.1 : pair.0 }
            heldFill = palette.accent.withAlphaComponent(strength(Token.tagHeldFill))
            heldRing = palette.accent.withAlphaComponent(strength(Token.tagHeldRing))
            keyShadow = pick(Token.tagKeyShadow)
            tray = pick(Token.tagTrayFill)
            chevron = pick(Token.tagChevronFill)
            slot = pick(Token.tagSlotFill)
            plateHighlight = pick(Token.tagPlateHighlight)
            if palette.isSystem {
                plateTop = pick(Token.tagPlateTop)
                plateBottom = pick(Token.tagPlateBottom)
                key = pick(Token.tagKeyFill)
                keyStroke = pick(Token.tagKeyStroke)
            } else {
                plateTop = palette.surface
                plateBottom = palette.surface
                key = palette.surfaceRaised
                keyStroke = palette.separator
            }
        }
    }

    static func draw(in rect: CGRect, radius: CGFloat, palette: ThemePalette, pressed: Bool) {
        let look = Look(palette)
        let hairline: CGFloat = 1
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: hairline / 2, dy: hairline / 2), xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = pressed ? .clear : look.keyShadow
        shadow.shadowBlurRadius = Token.tagKeyShadowBlur
        shadow.shadowOffset = CGSize(width: 0, height: -hairline)
        shadow.set()
        (pressed ? look.heldFill : look.key).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        if pressed {
            path.lineWidth = hairline
            look.heldRing.setStroke()
        } else {
            path.lineWidth = hairline / 2
            look.keyStroke.setStroke()
        }
        path.stroke()
    }
}

/// The count on the tag: its number large, its unit small beside it, in whatever order the language puts them.
@MainActor
final class ScreenshotClotheslineCountLabel: NSTextField {
    typealias Token = Design.ScreenshotShelf.Clothesline
    var palette = ThemePalette.system { didSet { restyle() } }

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        alignment = .center
    }

    required init?(coder: NSCoder) { nil }

    override var stringValue: String {
        get { super.stringValue }
        set { super.attributedStringValue = styled(newValue) }
    }

    private func restyle() { super.attributedStringValue = styled(stringValue) }

    /// The height the field needs for a line holding the number.
    var lineHeight: CGFloat {
        let measure = NSTextFieldCell(textCell: "")
        measure.isBordered = false
        measure.attributedStringValue = NSAttributedString(string: "0", attributes: [.font: Self.numberFont])
        return ceil(measure.cellSize.height)
    }

    static var numberFont: NSFont {
        let base = Token.tagCountText.nsFont
        return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: base.pointSize) ?? base
    }

    private func styled(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let unit = Design.Text.note.nsFont
        let styled = NSMutableAttributedString(string: text, attributes: [
            .font: unit, .foregroundColor: palette.inkSecondary, .paragraphStyle: style
        ])
        let number = Self.numberFont
        let digits = text as NSString
        var range = digits.rangeOfCharacter(from: .decimalDigits)
        while range.location != NSNotFound {
            styled.addAttributes([.font: number, .foregroundColor: palette.ink], range: range)
            let next = NSMaxRange(range)
            range = digits.rangeOfCharacter(from: .decimalDigits, range: NSRange(location: next, length: digits.length - next))
        }
        return styled
    }
}

/// The current group's name on the tag, which opens the list of groups.
@MainActor
final class ScreenshotClotheslineGroupButton: NSButton, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.Tray
    var name = "" {
        didSet {
            toolTip = name
            setAccessibilityLabel(L10n.text("screenshotShelf.groups"))
            setAccessibilityValue(name)
            needsDisplay = true
        }
    }
    private var palette = ThemePalette.system

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setAccessibilityRole(.popUpButton)
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    /// Drawn as a raised key with the name at its leading edge and a box of up and down arrows at its trailing one.
    override func draw(_ dirtyRect: NSRect) {
        typealias Line = Design.ScreenshotShelf.Clothesline
        ScreenshotClotheslineKeyFace.draw(in: bounds, radius: Token.tabRadius, palette: palette, pressed: false)
        if isHighlighted {
            palette.toolbarHoverFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Token.tabRadius, yRadius: Token.tabRadius).fill()
        }
        let inset = Design.Space.xxs + Design.Space.xs / 2
        let box = CGRect(x: bounds.maxX - inset - Line.tagChevronBox.width, y: (bounds.height - Line.tagChevronBox.height) / 2,
                         width: Line.tagChevronBox.width, height: Line.tagChevronBox.height)
        ScreenshotClotheslineKeyFace.Look(palette).chevron.setFill()
        NSBezierPath(roundedRect: box, xRadius: Line.tagChevronRadius, yRadius: Line.tagChevronRadius).fill()
        let arrow = Line.tagArrowSize
        let chevrons = NSBezierPath()
        for direction: CGFloat in [-1, 1] {
            // -1 points up, above the middle; 1 points down, below it.
            let tip = box.midY + direction * (Line.tagChevronGap / 2 + arrow.height)
            let base = box.midY + direction * Line.tagChevronGap / 2
            chevrons.move(to: CGPoint(x: box.midX - arrow.width / 2, y: base))
            chevrons.line(to: CGPoint(x: box.midX, y: tip))
            chevrons.line(to: CGPoint(x: box.midX + arrow.width / 2, y: base))
        }
        chevrons.lineWidth = Line.tagChevronStroke
        chevrons.lineCapStyle = .round
        chevrons.lineJoinStyle = .round
        palette.inkSecondary.setStroke()
        chevrons.stroke()

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: Design.Text.body.size, weight: .semibold)
        let label = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: palette.ink, .paragraphStyle: style])
        let lead = Design.Space.xs + Design.Space.xxs
        let height = ceil(label.size().height)
        label.draw(with: CGRect(x: lead, y: (bounds.height - height) / 2, width: box.minX - Design.Space.xxs - lead, height: height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The string into the slot at the top of the tag.
@MainActor
private final class ScreenshotClotheslineTagString: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let size = Token.tagSlotSize
        let slot = CGRect(x: bounds.midX - size.width / 2, y: Token.tagString + Token.tagPadding, width: size.width, height: size.height)
        ScreenshotClotheslineKeyFace.Look(theme).slot.setFill()
        NSBezierPath(roundedRect: slot, xRadius: size.height / 2, yRadius: size.height / 2).fill()
        Token.lineColor.setFill()
        let width = Token.lineWidth
        NSBezierPath(rect: CGRect(x: bounds.midX - width / 2, y: 0, width: width, height: slot.midY)).fill()
    }
}
