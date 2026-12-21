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
    var onDrag: (UUID, ScreenshotClotheslinePeg, NSEvent) -> Void = { _, _, _ in }
    /// The entry's cached thumbnail, or nil when it has to be drawn again.
    var thumbnail: (ScreenshotShelfStore.Entry) -> NSImage? = { _ in nil }
    var restoreThumbnail: (ScreenshotShelfStore.Entry) async -> NSImage? = { _ in nil }
    var pixelDimensions: (UUID) -> CGSize? = { _ in nil }

    private(set) var motion = ScreenshotClotheslineMotion()
    private(set) var pegs: [UUID: ScreenshotClotheslinePeg] = [:]
    private var entries: [ScreenshotShelfStore.Entry] = []
    private var falling: [(peg: ScreenshotClotheslinePeg, start: CFTimeInterval, frame: CGRect, angle: CGFloat, turn: CGFloat)] = []
    private let line = ScreenshotClotheslineRope()
    /// Holds the cards, faded at both ends of the line.
    private let rail = ScreenshotClotheslineRail()
    private let detail = ScreenshotClotheslineDetail()
    private let tagView = ScreenshotClotheslineTag()
    private let emptyBacking = ScreenshotToolbarSurface(cornerRadius: Token.tagRadius)
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var lastScroll: CFTimeInterval = -.infinity
    private var selection: [UUID] = []
    private var copiedID: UUID?
    private var focusID: UUID?
    private var hoveredID: UUID?
    private var heldIDs: Set<UUID> = []
    var animates = true { didSet { motion.isStill = !animates } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        emptyLabel.font = Design.Text.body.nsFont
        detail.isHidden = true
        detail.onEdit = { [weak self] in self?.performOnHovered(.edit) }
        detail.onPin = { [weak self] in self?.performOnHovered(.pin) }
        detail.onDelete = { [weak self] in self?.performOnHovered(.delete) }
        for view in [line, rail, tagView, detail, emptyBacking, emptyLabel] { addSubview(view) }
        rail.setAccessibilityElement(true)
        rail.setAccessibilityRole(.list)
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) { emptyLabel.textColor = palette.inkSecondary }

    // MARK: Measures

    /// The strip the line, its cards and their details take up; leaving it closes the shelf.
    static func bandHeight(width: CGFloat) -> CGFloat {
        let shelf = Design.ScreenshotShelf.self
        return ceil(Token.lineTop + Token.sag(width: width) + Token.cardOffset + Token.tallPictureHeight + 2 * Token.glassInset
            - Token.detailOverlap + shelf.miniButtonSize + 2 * shelf.miniBarInset + Design.Space.s)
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
        motion.hang(newEntries.map { ($0.id, ScreenshotClotheslineMotion.cardSize(for: $0.size, isRecording: $0.isRecording)) },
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
        detail.refreshLanguage()
        for peg in pegs.values { describe(peg) }
        needsLayout = true
    }

    func setSelection(_ ids: [UUID]) {
        selection = ids
        pegs.values.forEach(refresh)
    }

    func setCopied(_ id: UUID?) {
        copiedID = id
        pegs.values.forEach(refresh)
        if let id {
            motion.nudge(id)
            wake()
        }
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
        wake()
    }

    /// Puts dragged cards back; after a drop somewhere else they were only copied and never left.
    func returnHeld(clipping: Bool) {
        let ids = Array(heldIDs)
        heldIDs = []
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
        peg.showCopied(copiedID == id)
    }

    private func describe(_ peg: ScreenshotClotheslinePeg) {
        peg.setAccessibilityLabel(caption(for: peg.entry).spoken)
        var actions: [ScreenshotShelfPanel.Action] = [.delete]
        if !peg.entry.isRecording { actions = [.edit, .pin, .delete] }
        let id = peg.entry.id
        peg.setAccessibilityCustomActions(actions.map { action in
            NSAccessibilityCustomAction(name: L10n.text(action.key)) { [weak self] in
                self?.onAction(action, id)
                return true
            }
        })
    }

    private func caption(for entry: ScreenshotShelfStore.Entry) -> (spoken: String, age: String, size: String?) {
        ScreenshotShelfCard.caption(mediaTag: ScreenshotShelfCard.mediaTag(for: entry.kind),
                                    duration: ScreenshotShelfCard.duration(for: entry.kind),
                                    pixels: pixelDimensions(entry.id), date: entry.date)
    }

    private func makePeg(for entry: ScreenshotShelfStore.Entry, size: CGSize) -> ScreenshotClotheslinePeg {
        let peg = ScreenshotClotheslinePeg(entry: entry, size: size)
        let id = entry.id
        if !animates { peg.tearDistance = Design.ScreenshotShelf.dragThreshold }
        peg.onClick = { [weak self] modifiers in self?.onClick(id, modifiers) }
        peg.onToggleSelection = { [weak self] in self?.onClick(id, .command) }
        peg.onPull = { [weak self] offset in
            guard let self else { return }
            motion.pull = offset.map { (id, $0) }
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
            peg.selectionOrder = nil
            peg.selectionActive = false
            peg.setAccessibilityElement(false)
            let wait = min(Double(index) * Token.fallStagger, Token.fallStaggerLimit)
            falling.append((peg, now + wait, peg.frame, model.rotation, model.lean < 0 ? -1 : 1))
        }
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
        if !moving, falling.isEmpty { stopFrames() }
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
        pegs.values.forEach { $0.removeFromSuperview() }
        pegs = [:]
        entries = []
        motion = ScreenshotClotheslineMotion()
        motion.isStill = !animates
        selection = []
        heldIDs = []
        copiedID = nil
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
        let label = emptyLabel.intrinsicContentSize
        let center = motion.trailingLimit / 2
        emptyLabel.frame = CGRect(x: (center - label.width / 2).rounded(), y: motion.lineY(at: center) + Token.cardOffset + Design.Space.s,
                                  width: ceil(label.width), height: ceil(label.height))
        emptyBacking.frame = emptyLabel.frame.insetBy(dx: -Design.Space.m, dy: -Design.Space.s)
        place()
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
            peg.swing(by: model.rotation, offset: CGVector(dx: 0, dy: model.drop))
            peg.layer?.zPosition = model.drop != 0 ? 2 : model.id == hoveredID || model.id == focusID ? 1 : 0
        }
        line.update { motion.lineY(at: $0) }
        let tagCenter = bounds.width - Token.tagInset
        tagView.setFrameOrigin(CGPoint(x: (tagCenter - Token.tagWidth / 2).rounded(), y: motion.lineY(at: tagCenter).rounded()))
        tagView.swing(by: motion.tagAngle)
        placeDetail()
    }

    private func placeDetail() {
        guard let hoveredID, let peg = pegs[hoveredID], !motion.isScrolling else { detail.isHidden = true; return }
        detail.isHidden = false
        let margin = Design.Space.s
        // A thin strip would disappear under the full overlap.
        let overlap = min(Token.detailOverlap, peg.frame.height / 8)
        let x = min(max(margin, peg.frame.midX - detail.frame.width / 2), bounds.width - Token.tagZone + margin - detail.frame.width)
        detail.setFrameOrigin(CGPoint(x: x.rounded(), y: (peg.frame.maxY - overlap).rounded()))
    }

    // MARK: Pointer

    /// The card under `point`; the one in focus wins where cards overlap.
    func entryID(at point: CGPoint) -> UUID? {
        guard point.x < bounds.width - Token.tagZone + Token.trailingFade else { return nil }
        if let hoveredID, pegs[hoveredID]?.grabFrame.contains(point) == true { return hoveredID }
        return motion.pegs.last { pegs[$0.id]?.grabFrame.contains(point) == true }?.id
    }

    private func isOnDetail(_ point: CGPoint) -> Bool { !detail.isHidden && detail.frame.contains(point) }

    /// Whether the shelf wants the pointer at `point`. Everywhere else belongs to the app behind.
    func isInteractive(at point: CGPoint) -> Bool {
        tagView.frame.contains(point) || isOnDetail(point) || entryID(at: point) != nil
    }

    /// A press or a scroll in progress keeps the pointer even while it passes over a gap.
    var holdsPointer: Bool {
        CACurrentMediaTime() - lastScroll < Token.scrollHold || pegs.values.contains { $0.isPressed }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if isOnDetail(local) || tagView.frame.contains(local) { return super.hitTest(point) }
        return entryID(at: local).flatMap { pegs[$0] } ?? (bounds.contains(local) && holdsPointer ? self : nil)
    }

    /// Follows the pointer; nil means it left the shelf.
    func trackPointer(_ point: CGPoint?) {
        guard heldIDs.isEmpty, !motion.isScrolling, !pegs.values.contains(where: \.isPressed) else { return }
        guard let point else { setHovered(nil); return }
        if isOnDetail(point) { return }
        setHovered(entryID(at: point))
    }

    private func setHovered(_ id: UUID?) {
        guard hoveredID != id else { return }
        if let hoveredID { pegs[hoveredID]?.hovered = false }
        hoveredID = id
        if let id, let peg = pegs[id] {
            peg.hovered = true
            let caption = caption(for: peg.entry)
            detail.show([caption.age, caption.size].compactMap { $0 }.joined(separator: " · "), offersImageActions: !peg.entry.isRecording)
        }
        updateStraightened()
        placeDetail()
        wake()
    }

    var hoveredEntryID: UUID? { hoveredID }

    private func updateStraightened() { motion.straightened = hoveredID ?? focusID }

    private func performOnHovered(_ action: ScreenshotShelfPanel.Action) {
        if let hoveredID { onAction(action, hoveredID) }
    }

    override func scrollWheel(with event: NSEvent) {
        lastScroll = CACurrentMediaTime()
        let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = sideways ? event.scrollingDeltaX : event.scrollingDeltaY
        motion.scroll(by: -(event.hasPreciseScrollingDeltas ? delta : delta * Design.ScreenshotShelf.wheelLineStep))
        place()
        wake()
    }

    func setKeepOpen(_ on: Bool, animated: Bool) { tagView.setKeepOpen(on, animated: animated) }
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

/// The cards' container. Its mask fades cards out toward the tag and the leading edge.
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
        fade.colors = [clear, opaque, opaque, clear, clear]
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = max(1, bounds.width)
        let end = width - Token.tagZone + Token.trailingFade + Design.Space.xs
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.locations = [0, Token.leadingFade / width, (end - Token.trailingFade) / width, end / width, 1].map { NSNumber(value: Double($0)) }
        CATransaction.commit()
    }
}

/// The tag tied to the trailing end of the line: the count, Keep Open and Clear.
@MainActor
private final class ScreenshotClotheslineTag: ThemedDrawingView {
    typealias Token = Design.ScreenshotShelf.Clothesline
    let countLabel = NSTextField(labelWithString: "")
    let keepOpenButton = AnimatedSymbolButton(symbol: "pin", label: L10n.text("screenshotShelf.keepOpen"))
    let clearButton = SymbolButton(symbol: "trash", label: L10n.text("screenshotShelf.clearContext"))
    private let plate = ScreenshotToolbarSurface(cornerRadius: Token.tagRadius)
    private let string = ScreenshotClotheslineTagString()

    override var isFlipped: Bool { true }

    init() {
        let button = Design.ScreenshotEditor.toolbarButtonSize
        let count = ceil(Design.Text.noteDigits.nsFont.boundingRectForFont.height)
        let holeRoom = Token.tagHoleSize + Design.Space.s
        let height = Token.tagString + holeRoom + count + 2 * button + Design.Space.xs
        super.init(frame: CGRect(x: 0, y: 0, width: Token.tagWidth, height: height))
        wantsLayer = true
        plate.frame = CGRect(x: 0, y: Token.tagString, width: Token.tagWidth, height: height - Token.tagString)
        let shadow = NSShadow()
        shadow.shadowColor = Token.shadowColor
        shadow.shadowBlurRadius = Design.ScreenshotEditor.toolbarShadowBlur
        shadow.shadowOffset = Design.ScreenshotEditor.toolbarShadowOffset
        plate.wantsLayer = true
        plate.shadow = shadow
        string.frame = bounds
        countLabel.font = Design.Text.noteDigits.nsFont
        countLabel.alignment = .center
        countLabel.frame = CGRect(x: 0, y: plate.frame.minY + holeRoom, width: Token.tagWidth, height: count)
        keepOpenButton.translatesAutoresizingMaskIntoConstraints = true
        clearButton.translatesAutoresizingMaskIntoConstraints = true
        keepOpenButton.frame = CGRect(x: (Token.tagWidth - button) / 2, y: countLabel.frame.maxY, width: button, height: button)
        clearButton.frame = keepOpenButton.frame.offsetBy(dx: 0, dy: button)
        for view in [plate, string, countLabel, keepOpenButton, clearButton] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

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
        countLabel.textColor = palette.inkSecondary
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
