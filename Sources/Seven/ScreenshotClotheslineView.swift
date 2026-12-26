import AppKit
import QuartzCore

/// Shows and animates the hanging cards, with a trailing tag in compact mode. The shelf panel owns the entries, toolbar and actions.
@MainActor
final class ScreenshotClotheslineView: NSView {
    typealias Token = Design.ScreenshotShelf.Clothesline

    let showsTag: Bool
    var countLabel: NSTextField? { tagView?.countLabel }
    var keepOpenButton: AnimatedSymbolButton? { tagView?.keepOpenButton }
    var clearButton: SymbolButton? { tagView?.clearButton }
    var settingsButton: SymbolButton? { tagView?.settingsButton }
    var onClick: (UUID, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var onAction: (ScreenshotShelfPanel.Action, UUID) -> Void = { _, _ in }
    /// The tag was let go at a new place; nil is its usual one at the trailing end.
    var onTagMove: (CGFloat?) -> Void = { _ in }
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
    /// Cards softly fading out on a group or search switch without dropping like deleted items.
    private var fadingOut: [(peg: ScreenshotClotheslinePeg, start: CFTimeInterval, angle: CGFloat, startDrop: CGFloat, startAlpha: CGFloat)] = []
    /// Newly shown cards fading in during a group or search switch.
    private var fadingIn: [UUID: CFTimeInterval] = [:]
    /// Pegs whose card was let go, still on the line for a moment.
    private var emptyClips: [(clip: ScreenshotClotheslineClip, start: CFTimeInterval)] = []
    private var unclippingID: UUID?
    private let line = ScreenshotClotheslineRope()
    /// Holds the cards, faded at both ends of the line.
    private let rail = ScreenshotClotheslineRail()
    private let tagView: ScreenshotClotheslineTag?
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

    init(frame frameRect: NSRect = .zero, showsTag: Bool = false) {
        self.showsTag = showsTag
        tagView = showsTag ? ScreenshotClotheslineTag() : nil
        super.init(frame: frameRect)
        motion.showsTag = showsTag
        wantsLayer = true
        for view in [line, rail] { addSubview(view) }
        if let tagView {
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
            addSubview(tagView)
        }
        rail.setAccessibilityElement(true)
        rail.setAccessibilityRole(.list)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Measures

    /// The toolbar (when shown), line and cards, with a little room to aim. Leaving this band closes the shelf.
    static func bandHeight(width: CGFloat, showsToolbar: Bool = true) -> CGFloat {
        let top = showsToolbar ? ScreenshotShelfSurface.floatingHeight : 0
        return ceil(top + Token.lineTop + Token.sag(width: width) + Token.cardOffset + Token.tallPictureHeight + 2 * Token.glassInset + Design.Space.l)
    }

    /// The band plus the space cards fall through.
    static func windowHeight(width: CGFloat, showsToolbar: Bool = true) -> CGFloat {
        bandHeight(width: width, showsToolbar: showsToolbar) + Token.fallDistance
    }

    // MARK: Content

    /// Shows `entries`, newest first. `opening` starts them swinging; `switching` softly cross-fades and glides the
    /// rope and cards between groups or search results; `leavesWithoutFall` removes entries moved to another group
    /// without dropping them or resetting scroll.
    func show(_ newEntries: [ScreenshotShelfStore.Entry], opening: Bool = false, switching: Bool = false,
              leavesWithoutFall: Bool = false) {
        let previousIDs = Set(entries.map(\.id))
        let kept = Set(newEntries.map(\.id))
        motion.width = bounds.width
        let animateSwitch = switching && !opening && animates && window != nil
        if opening || (switching && !animateSwitch) {
            motion.scrollToStart()
        } else if animateSwitch {
            motion.rebaseScrollToStart()
        }
        // Any previously fading card that re-enters on a rapid switch or keystroke is cleared immediately.
        fadingOut.removeAll { item in
            guard opening || !animates || kept.contains(item.peg.entry.id) else { return false }
            item.peg.removeFromSuperview()
            return true
        }
        if opening || !animates {
            fadingIn = [:]
        } else {
            fadingIn = fadingIn.filter { kept.contains($0.key) }
        }
        let leaving = entries.filter { !kept.contains($0.id) }.compactMap { pegs.removeValue(forKey: $0.id) }
        if animateSwitch {
            startFadingOut(leaving)
        } else if opening || switching || leavesWithoutFall || !animates {
            leaving.forEach { $0.removeFromSuperview() }
        } else {
            startFalling(leaving)
        }
        if let hoveredID, !kept.contains(hoveredID) { setHovered(nil) }
        entries = newEntries
        if animateSwitch {
            let now = CACurrentMediaTime()
            for entry in newEntries where !previousIDs.contains(entry.id) {
                fadingIn[entry.id] = now
            }
        }
        motion.hang(newEntries.map { ($0.id, cardSize(for: $0)) }, arriving: !opening && !switching, switching: animateSwitch)
        if animateSwitch, motion.isSwitchingGlide { setHovered(nil) }
        if switching && !animateSwitch { motion.settle() }
        if opening { motion.swingOnOpening() }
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

    private func startFadingOut(_ leaving: [ScreenshotClotheslinePeg]) {
        let now = CACurrentMediaTime()
        for peg in leaving {
            let model = motion.pegs.first(where: { $0.id == peg.entry.id })
            let angle = model?.rotation ?? 0
            let startDrop = model?.drop ?? 0
            let startAlpha = peg.alphaValue
            peg.hovered = false
            peg.clipHovered = false
            peg.selectionOrder = nil
            peg.selectionActive = false
            peg.setAccessibilityElement(false)
            peg.layer?.zPosition = -1
            fadingOut.append((peg, now, angle, startDrop, startAlpha))
        }
    }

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
        fadingOut.removeAll { item in
            let progress = (now - item.start) / Token.switchFadeOutDuration
            guard progress < 1 else { item.peg.removeFromSuperview(); return true }
            guard progress > 0 else { return false }
            let inv = 1 - CGFloat(progress)
            let eased = 1 - inv * inv
            item.peg.swing(by: item.angle, offset: CGVector(dx: 0, dy: item.startDrop - Token.switchLift * 0.5 * eased),
                           scale: 1 - (1 - Token.switchScale) * eased)
            item.peg.alphaValue = item.startAlpha * (1 - eased)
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
            fadingOut.forEach { $0.peg.removeFromSuperview() }
            fadingOut = []
            fadingIn = [:]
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
        place(at: now)
        advanceFalling(at: now)
        if !moving, falling.isEmpty, fadingOut.isEmpty, fadingIn.isEmpty, emptyClips.isEmpty { stopFrames() }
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
        fadingOut.forEach { $0.peg.removeFromSuperview() }
        fadingOut = []
        fadingIn = [:]
        emptyClips.forEach { $0.clip.removeFromSuperview() }
        emptyClips = []
        pegs.values.forEach { $0.removeFromSuperview() }
        pegs = [:]
        entries = []
        motion = ScreenshotClotheslineMotion()
        motion.showsTag = showsTag
        motion.isStill = !animates
        motion.hangTag(at: tagPosition)
        tagView?.cancelPress()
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

    /// Puts every view where the motion says it is. Only cards near the screen have views and decoded thumbnails.
    private func place(at now: CFTimeInterval = CACurrentMediaTime()) {
        guard bounds.width > 0 else {
            fadingIn = fadingIn.filter { now - $0.value < Token.switchFadeInDuration }
            return
        }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Worked out once for the whole frame: the line, every card on it and the tag all read the same shape.
        let shape = motion.lineShape(below: toolbarRect)
        for model in motion.pegs {
            let center = motion.screenX(of: model)
            let reach = model.size.width / 2 + Token.cardBleed
            guard center + reach > 0, center - reach < bounds.width else {
                pegs.removeValue(forKey: model.id)?.removeFromSuperview()
                fadingIn.removeValue(forKey: model.id)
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
            if let start = fadingIn[model.id] {
                let progress = (now - start) / Token.switchFadeInDuration
                if progress >= 1 || !animates {
                    peg.alphaValue = 1
                    fadingIn.removeValue(forKey: model.id)
                } else {
                    let inv = 1 - CGFloat(max(0, progress))
                    peg.alphaValue = 1 - inv * inv
                }
            } else if peg.alphaValue != 1 {
                peg.alphaValue = 1
            }
        }
        line.update { shape.y(at: $0) }
        rail.reservesTagZone = motion.reservesTagZone
        if let tagView {
            let tagCenter = motion.tagCenter
            let tagX = min(max(Design.Space.s, tagCenter - tagView.frame.width / 2), bounds.width - tagView.frame.width - Design.Space.s)
            tagView.setFrameOrigin(CGPoint(x: (tagX * scale).rounded() / scale,
                                           y: (shape.y(at: tagCenter) * scale).rounded() / scale))
            tagView.swing(by: motion.tagAngle)
        }
    }

    // MARK: Pointer

    /// The card under `point`; the one in focus wins where cards overlap.
    func entryID(at point: CGPoint) -> UUID? {
        guard tagView?.frame.contains(point) != true, !isOnEmptyClip(point),
              !motion.reservesTagZone || point.x < bounds.width - Token.tagZone + Token.trailingFade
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
        tagView?.frame.contains(point) == true || isOnEmptyClip(point) || entryID(at: point) != nil
    }

    /// A press or a scroll in progress keeps the pointer even while it passes over a gap.
    var holdsPointer: Bool {
        CACurrentMediaTime() - lastScroll < Token.scrollHold || isTagPressed || pegs.values.contains { $0.isPressed }
    }

    /// A card is in the user's hand: pressed, slid along the line, tugged, or dragged out of the shelf. Whatever must not
    /// move a card's view from under the pointer asks this, so a new way of handling cards is added here once. Taking a
    /// card off its peg happens within one call and needs no entry.
    private var isHandlingCard: Bool {
        !heldIDs.isEmpty || slide != nil || motion.carried != nil || motion.pull != nil || pegs.values.contains(where: \.isPressed)
    }

    /// The tag follows the pointer sideways even when the pointer strays from the line.
    var isTagPressed: Bool { tagView?.isPressed == true }

    var isCardSliding: Bool { pegs.values.contains { $0.isSliding } }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if let tagView, tagView.frame.contains(local) { return super.hitTest(point) }
        return entryID(at: local).flatMap { pegs[$0] } ?? (bounds.contains(local) && (holdsPointer || isOnEmptyClip(local)) ? self : nil)
    }

    /// Follows the pointer; nil means it left the shelf.
    func trackPointer(_ point: CGPoint?) {
        guard !isHandlingCard, !motion.isScrolling, !motion.isSwitchingGlide, !isTagPressed else { return }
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

    func setKeepOpen(_ on: Bool, animated: Bool) { tagView?.setKeepOpen(on, animated: animated) }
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
    var reservesTagZone = false { didSet { if reservesTagZone != oldValue { needsLayout = true } } }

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

/// The tag tied to the line by a string in compact mode: a narrow card with the count, and Keep Open, Clear and Settings below it.
/// Dragging it anywhere, its buttons included, slides it along.
@MainActor
private final class ScreenshotClotheslineTag: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    let countLabel = ScreenshotClotheslineCountLabel()
    let keepOpenButton = AnimatedSymbolButton(symbol: "pin", label: L10n.text("screenshotShelf.keepOpen"), size: Token.tagIcon)
    let clearButton = SymbolButton(symbol: "trash", label: L10n.text("screenshotShelf.clearContext"), size: Token.tagIcon)
    /// The same button as the cards' bar has, opening the shelf's settings.
    let settingsButton = SymbolButton(symbol: "switch.2", label: L10n.text("screenshotShelf.openSettings"), size: Token.tagIcon)
    private let card = ScreenshotClotheslineTagCard()
    private let string = ScreenshotClotheslineTagString()

    var onGrab: () -> Void = {}
    /// How far the pointer is from where it took the tag, to the right.
    var onSlide: (CGFloat) -> Void = { _ in }
    var onRelease: () -> Void = {}
    private var pressPoint: CGPoint?
    private var pressedButton: NSButton?
    private var isSliding = false

    override var isFlipped: Bool { true }

    /// Where the count starts: below the hole the string goes through.
    private static var countTop: CGFloat {
        typealias Token = Design.ScreenshotShelf.Clothesline
        return Token.tagString + Design.Space.xs + Token.tagHoleSize + Design.Space.xs
    }

    init() {
        let buttons = 3 * Token.tagButtonSize + 2 * Design.Space.xxs
        let height = Self.countTop + countLabel.lineHeight + 2 * Design.Space.xs + buttons + Design.Space.xs
        super.init(frame: CGRect(x: 0, y: 0, width: Token.tagWidth, height: height))
        wantsLayer = true
        keepOpenButton.translatesAutoresizingMaskIntoConstraints = true
        clearButton.translatesAutoresizingMaskIntoConstraints = true
        settingsButton.translatesAutoresizingMaskIntoConstraints = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(Design.ScreenshotEditor.toolbarShadowOpacity)
        shadow.shadowBlurRadius = Design.ScreenshotEditor.toolbarShadowBlur
        shadow.shadowOffset = Design.ScreenshotEditor.toolbarShadowOffset
        card.wantsLayer = true
        card.shadow = shadow
        for view in [card, string, countLabel, keepOpenButton, clearButton, settingsButton] { addSubview(view) }
        arrange()
    }

    private func arrange() {
        let width = bounds.width
        let cardFrame = CGRect(x: 0, y: Token.tagString, width: width, height: bounds.height - Token.tagString)
        card.frame = cardFrame
        string.frame = bounds
        string.needsDisplay = true
        let line = countLabel.lineHeight
        countLabel.frame = CGRect(x: Design.Space.xxs, y: Self.countTop, width: width - 2 * Design.Space.xxs, height: line)
        let rule = countLabel.frame.maxY + Design.Space.xs
        let size = Token.tagButtonSize
        keepOpenButton.frame = CGRect(x: ((width - size) / 2).rounded(), y: rule + Design.Space.xs, width: size, height: size)
        clearButton.frame = keepOpenButton.frame.offsetBy(dx: 0, dy: size + Design.Space.xxs)
        settingsButton.frame = clearButton.frame.offsetBy(dx: 0, dy: size + Design.Space.xxs)
        card.rule = CGRect(x: (width - Token.tagRuleWidth) / 2, y: rule - cardFrame.minY,
                           width: Token.tagRuleWidth, height: Design.ScreenshotShelf.hairline)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Mouse

    var isPressed: Bool { pressPoint != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Takes presses for the buttons too, since a press may turn into a slide. Everything else, such as their hover and
    /// tooltips, still finds them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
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
        return [keepOpenButton, clearButton, settingsButton].first {
            $0.isEnabled && !$0.isHidden && $0.convert($0.bounds, to: self).contains(point)
        }
    }

    func swing(by degrees: CGFloat) {
        layer?.sublayerTransform = ScreenshotClotheslinePeg.turn(in: self, by: degrees, around: CGPoint(x: bounds.midX, y: 0), offset: .zero)
    }

    func setKeepOpen(_ on: Bool, animated: Bool) {
        keepOpenButton.setSymbol(on ? "pin.fill" : "pin", animated: animated)
        if animated, on { keepOpenButton.wiggle() }
        keepOpenButton.setThemeTint(on ? .accent : .inkSecondary)
        keepOpenButton.setAccessibilityValue(L10n.text(on ? "pinned" : "unpinned"))
    }

    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        countLabel.palette = palette
    }
}

/// The tag's card: shares the exact fixed raised surface, border and shadow as the floating clothesline bar across
/// light mode, dark mode and custom themes, with a short rule between the count and the buttons.
@MainActor
private final class ScreenshotClotheslineTagCard: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    var rule = CGRect.zero { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let width = 1 / (window?.backingScaleFactor ?? 2)
        let inset = bounds.insetBy(dx: width / 2, dy: width / 2)
        let shape = NSBezierPath(roundedRect: inset, xRadius: Token.tagRadius, yRadius: Token.tagRadius)
        theme.surfaceRaised.setFill()
        shape.fill()
        shape.lineWidth = width
        theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).setStroke()
        shape.stroke()
        theme.separator.setFill()
        NSBezierPath(rect: rule).fill()
    }
}

/// The count on the tag. It shows the number alone, since units in some languages do not fit; the whole count stays its
/// value, for its tooltip and for VoiceOver.
@MainActor
final class ScreenshotClotheslineCountLabel: NSTextField {
    typealias Token = Design.ScreenshotShelf.Clothesline
    var palette = ThemePalette.system { didSet { restyle() } }
    private var text = ""

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        alignment = .center
        usesSingleLineMode = true
        maximumNumberOfLines = 1
        cell?.lineBreakMode = .byClipping
    }

    required init?(coder: NSCoder) { nil }

    override var stringValue: String {
        get { text }
        set {
            text = newValue
            restyle()
        }
    }

    /// The height the field needs for its line.
    var lineHeight: CGFloat {
        let measure = NSTextFieldCell(textCell: "")
        measure.isBordered = false
        measure.attributedStringValue = NSAttributedString(string: "0", attributes: [.font: Self.font])
        return ceil(measure.cellSize.height)
    }

    static var font: NSFont {
        let base = Token.tagCountText.nsFont
        return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: base.pointSize) ?? base
    }

    private func restyle() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let number = text.filter(\.isNumber)
        super.attributedStringValue = NSAttributedString(string: number.isEmpty ? text : number, attributes: [
            .font: Self.font, .foregroundColor: palette.ink, .paragraphStyle: style
        ])
    }
}

/// The string through the hole at the top of the tag.
@MainActor
private final class ScreenshotClotheslineTagString: NSView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Token.lineColor.setFill()
        let hole = CGRect(x: bounds.midX - Token.tagHoleSize / 2, y: Token.tagString + Design.Space.xs,
                          width: Token.tagHoleSize, height: Token.tagHoleSize)
        NSBezierPath(ovalIn: hole).fill()
        let width = Token.lineWidth
        NSBezierPath(rect: CGRect(x: bounds.midX - width / 2, y: 0, width: width, height: hole.midY)).fill()
    }
}
