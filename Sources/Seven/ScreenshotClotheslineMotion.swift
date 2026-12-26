import CoreGraphics
import Foundation

/// Where everything on the clothesline hangs and how it swings, without any views.
/// Coordinates have y pointing down from the top of the line's band. Angles are degrees, positive clockwise on screen.
struct ScreenshotClotheslineMotion {
    typealias Token = Design.ScreenshotShelf.Clothesline

    struct Peg: Identifiable {
        let id: UUID
        /// The whole card, frame included.
        var size: CGSize
        /// The resting tilt from -1 to 1. It follows the entry's identifier, so a card hangs the same way every time.
        let lean: CGFloat
        /// Distance along the line before scrolling.
        fileprivate(set) var x: CGFloat = 0
        fileprivate(set) var angle: CGFloat = 0
        fileprivate(set) var tilt: CGFloat = 0
        /// How far this card pulls the line down.
        fileprivate(set) var dip: CGFloat = 0
        /// How far the card has come toward the viewer, from 0 to 1.
        fileprivate(set) var lift: CGFloat = 0
        /// Height left to drop before a newly hung card reaches the line; negative is above it.
        fileprivate(set) var drop: CGFloat = 0
        /// How much the card weighs on the line right now; it grows and fades so the line never jumps.
        fileprivate(set) var load: CGFloat = 0
        fileprivate var xVelocity: CGFloat = 0
        fileprivate(set) var angleVelocity: CGFloat = 0
        fileprivate var dipVelocity: CGFloat = 0

        init(id: UUID, size: CGSize) {
            self.id = id
            self.size = size
            lean = CGFloat(id.uuid.0) / 127.5 - 1
        }

        var rotation: CGFloat { angle + tilt }

        static let minimumWeight: CGFloat = 0.3

        /// Larger cards weigh more, against an ordinary one of 1.
        var weight: CGFloat {
            min(1.8, max(Self.minimumWeight, size.width * size.height / (Token.pictureWidth * Token.pictureHeight)))
        }

        fileprivate mutating func rest(at target: CGFloat, tilt: CGFloat, lift: CGFloat, load: CGFloat) {
            x = target
            self.tilt = tilt
            self.lift = lift
            self.load = load
            angle = 0
            dip = 0
            drop = 0
            xVelocity = 0
            angleVelocity = 0
            dipVelocity = 0
        }
    }

    private(set) var pegs: [Peg] = []
    private(set) var scroll: CGFloat = 0
    /// Whether the hanging tag shares the line (compact clothesline) instead of a floating toolbar above it.
    var showsTag = false { didSet { if showsTag != oldValue { updateTagZone() } } }
    private(set) var tagAngle: CGFloat = 0
    /// Where the tag hangs, as a part of the line's width; nil is its place at the trailing end on every display.
    private(set) var tagPosition: CGFloat?
    private(set) var isTagHeld = false
    /// Whether cards keep clear of the trailing end for the tag. It changes only once the tag is let go.
    private(set) var reservesTagZone = false
    private(set) var tagDip: CGFloat = 0
    private var tagDipVelocity: CGFloat = 0
    /// The card under the pointer or the keyboard hangs straight and comes a little closer.
    var straightened: UUID?
    /// The card being tugged and how far the pointer has pulled it.
    var pull: (id: UUID, offset: CGVector)?
    /// A card being slid along the line and where on screen its center should be.
    private(set) var carried: (id: UUID, x: CGFloat)?
    /// Cards dragged elsewhere, which do not weigh on the line meanwhile.
    var unloaded: Set<UUID> = []
    /// Weight of removed cards, still fading, at their place along the line, with the peak load they started from.
    private var fadingLoads: [(x: CGFloat, load: CGFloat, peak: CGFloat)] = []
    /// Reduce Motion places everything at rest at once.
    var isStill = false
    /// How cards enter or settle when replacing the line's contents.
    enum HangStyle {
        /// Place new cards directly at rest without resetting scroll.
        case inPlace
        /// Clip newly added cards on from above and spring neighbors when items are removed.
        case arrive
        /// Rebase scroll to zero so kept cards glide smoothly from their current on-screen position.
        case switchList
    }

    private var scrollTarget: CGFloat = 0
    private var scrollVelocity: CGFloat = 0
    /// True while kept cards are still gliding sideways after a group or search switch.
    private var isSwitchingGlide = false
    private var tagVelocity: CGFloat = 0

    var width: CGFloat = 0 { didSet { if width != oldValue { updateTagZone() } } }

    // MARK: Layout

    /// Where cards must end so none hides behind the tag at the trailing end. Elsewhere on the line they pass behind it.
    var trailingLimit: CGFloat { max(0, width - (reservesTagZone ? Token.tagZone : 0)) }

    private var lastTagCenter: CGFloat { max(Token.tagInset, width - Token.tagInset) }
    var tagCenter: CGFloat { tagPosition.map { min(max(Token.tagInset, $0 * width), lastTagCenter) } ?? lastTagCenter }

    private mutating func updateTagZone() {
        reservesTagZone = showsTag && tagCenter - Token.tagWidth / 2 >= width - Token.tagZone
        clampScroll()
    }

    private var contentWidth: CGFloat {
        pegs.reduce(2 * Token.leadingInset) { $0 + $1.size.width } + CGFloat(max(0, pegs.count - 1)) * Token.spacing
    }

    var maxScroll: CGFloat { max(0, contentWidth - trailingLimit) }

    /// Centers of the cards at rest: newest first from the leading end, centered while they all fit.
    var restingCenters: [CGFloat] {
        var x = Token.leadingInset + max(0, (trailingLimit - contentWidth) / 2)
        return pegs.map { peg in
            defer { x += peg.size.width + Token.spacing }
            return x + peg.size.width / 2
        }
    }

    func screenX(of peg: Peg) -> CGFloat { peg.x - scroll }

    /// The line as it hangs now, worked out once so that drawing it and placing the cards does not add up every card at
    /// every point.
    struct LineShape {
        fileprivate var width: CGFloat = 0
        fileprivate var top = Token.lineTop
        /// Places along the line, as parts of its width, of the cards weighing on it, in order.
        fileprivate var places: [CGFloat] = []
        /// For each count of leading places, the sum of load × place over those cards, and of load × (1 − place) over
        /// the rest.
        fileprivate var leading: [CGFloat] = [0]
        fileprivate var trailing: [CGFloat] = [0]
        fileprivate var dips: [(x: CGFloat, dip: CGFloat)] = []

        /// The line's height at `x`: nearly straight when bare, bent by the number, places and sizes of its cards, and
        /// pulled down further where one is being tugged.
        func y(at x: CGFloat) -> CGFloat {
            guard width > 0 else { return Token.lineTop }
            let part = min(1, max(0, x / width))
            var y = top + Token.bareSag * 4 * part * (1 - part) + loadedSag(at: part)
            for dip in dips {
                let distance = (x - dip.x) / Token.dipReach
                if abs(distance) < 3 { y += dip.dip * exp(-distance * distance) }
            }
            return y
        }

        /// How far the cards pull a taut line down at `part` of its width. A card at place p pulls by load × p × (1 −
        /// part) when it is before `part`, and by load × part × (1 − p) after, so two running sums cover them all.
        private func loadedSag(at part: CGFloat) -> CGFloat {
            var low = 0, high = places.count
            while low < high {
                let middle = (low + high) / 2
                if places[middle] <= part { low = middle + 1 } else { high = middle }
            }
            let total = (1 - part) * leading[low] + part * trailing[low]
            // The more it carries, the less it gives, so it never sags past its limit.
            let limit = Token.sag(width: width) - Token.bareSag
            return limit * (1 - exp(-total * Token.loadSag / limit))
        }
    }

    func lineShape(below toolbar: CGRect = .zero) -> LineShape {
        var shape = LineShape()
        shape.width = width
        guard width > 0 else { return shape }
        var loads: [(place: CGFloat, load: CGFloat, peak: CGFloat)] = []
        func add(_ x: CGFloat, _ load: CGFloat, _ peak: CGFloat) {
            let place = (x - scroll) / width
            // Cards off the line's ends do not weigh on it.
            if place > 0, place < 1 { loads.append((place, load, peak)) }
        }
        for peg in pegs { add(peg.x, peg.load, peg.weight) }
        for fading in fadingLoads { add(fading.x, fading.load, fading.peak) }
        loads.sort { $0.place < $1.place }
        shape.places = loads.map(\.place)
        shape.leading = loads.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.load * $1.place) }
        var trailing = [CGFloat](repeating: 0, count: loads.count + 1)
        for index in loads.indices.reversed() { trailing[index] = trailing[index + 1] + loads[index].load * (1 - loads[index].place) }
        shape.trailing = trailing
        // Measure before local tugs and swings. Blend clip clearance smoothly by load progress and horizontal proximity
        // to the bar span, using one steady corner clearance whether the line fits or scrolls.
        if !toolbar.isEmpty {
            let edge = min(shape.y(at: toolbar.minX), shape.y(at: toolbar.maxX))
            let span = toolbar.insetBy(dx: -Token.pegSize.width / 2, dy: 0)
            let ramp = Token.pictureWidth / 2
            var maxPresence: CGFloat = 0
            for entry in loads where entry.load > 0 {
                let x = entry.place * width
                let outside = max(span.minX - x, x - span.maxX, 0)
                guard outside < ramp else { continue }
                let spatial = 1 - outside / ramp
                let loadRatio = min(1, entry.load / max(entry.peak, Peg.minimumWeight))
                let presence = spatial * spatial * (3 - 2 * spatial) * loadRatio * loadRatio * (3 - 2 * loadRatio)
                maxPresence = max(maxPresence, presence)
            }
            let bare = Design.ScreenshotShelf.barInset - edge
            let cleared = Design.Space.s + Token.pegRise - edge
            shape.top += toolbar.maxY + bare + (cleared - bare) * maxPresence
        }
        shape.dips = pegs.filter { $0.dip != 0 }.map { (screenX(of: $0), $0.dip) }
        if showsTag, tagDip != 0 { shape.dips.append((tagCenter, tagDip)) }
        return shape
    }

    /// The line's height at `x`; see `LineShape`. Placing many points at once should take one shape for them all.
    func lineY(at x: CGFloat) -> CGFloat { lineShape().y(at: x) }

    // MARK: Changes

    /// Replaces what hangs on the line according to `style`. Cards already there keep moving from where they are.
    mutating func hang(_ items: [(id: UUID, size: CGSize)], style: HangStyle) {
        if style == .switchList { rebaseScrollToStart() }
        let old = Dictionary(uniqueKeysWithValues: pegs.map { ($0.id, $0) })
        let removed = Set(old.keys).subtracting(items.map(\.id))
        let neighbors = pegs.indices.filter { !removed.contains(pegs[$0].id) }.filter { index in
            (index > 0 && removed.contains(pegs[index - 1].id)) || (index + 1 < pegs.count && removed.contains(pegs[index + 1].id))
        }.map { pegs[$0].id }
        if !isStill { fadingLoads += pegs.filter { removed.contains($0.id) }.map { ($0.x, $0.load, $0.weight) } }
        if let carried, removed.contains(carried.id) { self.carried = nil }
        pegs = items.map { item in
            var peg = old[item.id] ?? Peg(id: item.id, size: item.size)
            peg.size = item.size
            return peg
        }
        let centers = restingCenters
        if style == .switchList { isSwitchingGlide = false }
        for index in pegs.indices {
            if let previous = old[pegs[index].id] {
                if style == .switchList, !isStill {
                    let travel = centers[index] - previous.x
                    if abs(travel) > 4 {
                        pegs[index].angleVelocity -= min(max(travel * 0.04, -14), 14)
                        isSwitchingGlide = true
                    }
                }
                continue
            }
            pegs[index].rest(at: centers[index], tilt: restingTilt(pegs[index]), lift: restingLift(pegs[index]),
                             load: restingLoad(pegs[index]))
            guard !isStill else { continue }
            switch style {
            case .inPlace:
                break
            case .arrive:
                pegs[index].angle = Token.swing * 1.6
                pegs[index].drop = -Token.arrivalDrop
                pegs[index].load = 0
                pegs[index].dipVelocity = Token.arrivalImpulse
            case .switchList:
                let sign: CGFloat = index.isMultiple(of: 2) ? 1 : -1
                pegs[index].angle = sign * Token.swing * Token.switchSwing
                pegs[index].drop = -Token.switchLift
                pegs[index].load = 0
                pegs[index].dipVelocity = Token.switchImpulse
            }
        }
        if !isStill, style != .switchList {
            for index in pegs.indices where neighbors.contains(pegs[index].id) {
                pegs[index].dipVelocity -= Token.releaseImpulse
                pegs[index].angleVelocity += pegs[index].lean * Token.swing * 3
            }
        }
        if let pull, !pegs.contains(where: { $0.id == pull.id }) { self.pull = nil }
        clampScroll()
        if isStill { settle() }
    }

    /// The swing left over from the line coming down.
    mutating func swingOnOpening() {
        guard !isStill else { settle(); return }
        for index in pegs.indices {
            let sign: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            pegs[index].angle = sign * Token.swing * (0.3 + 0.35 * abs(pegs[index].lean))
        }
        if showsTag { tagAngle = Token.swing * 0.3 }
    }

    /// A nudge after copying a card.
    mutating func nudge(_ id: UUID) { push(id, spin: Token.swing * 3, dip: Token.nudgeImpulse) }
    /// A card the pointer has just swept off swings after it; `direction` is the pointer's way along the line.
    mutating func brush(_ id: UUID, direction: CGFloat) {
        guard direction != 0, !isStill, let index = pegs.firstIndex(where: { $0.id == id }) else { return }
        // A positive angle carries the card's foot back along the line, so the push is against the pointer's way.
        pegs[index].angleVelocity -= (direction > 0 ? 1 : -1) * Token.swing * Token.brushSpin
    }

    /// The line springs up when cards are torn off it.
    mutating func release(_ ids: [UUID]) { ids.forEach { push($0, spin: 0, dip: -Token.tearImpulse) } }
    /// Cards clip back on after a drag that nobody accepted.
    mutating func clipBack(_ ids: [UUID]) { ids.forEach { push($0, spin: Token.swing * 5, dip: Token.arrivalImpulse) } }

    private mutating func push(_ id: UUID, spin: CGFloat, dip: CGFloat) {
        guard !isStill, let index = pegs.firstIndex(where: { $0.id == id }) else { return }
        pegs[index].angleVelocity += pegs[index].lean < 0 ? -spin : spin
        pegs[index].dipVelocity += dip
    }

    // MARK: Sliding

    /// Slides a card so its center follows `x` on screen; the others make room as it passes them.
    mutating func carry(_ id: UUID, to x: CGFloat) {
        guard let index = pegs.firstIndex(where: { $0.id == id }) else { return }
        let x = min(max(0, x), trailingLimit)
        if !isStill { pegs[index].angleVelocity += (x - (carried?.x ?? x)) * Token.slideSwing }
        carried = (id, x)
        if isStill {
            scrollWhileCarrying(for: 1.0 / 60)
            scroll = scrollTarget
        }
        makeRoom()
    }

    /// Lets the carried card settle into the place it reached.
    mutating func letGo() { carried = nil }

    /// Lets go and puts the cards back in `order`.
    mutating func letGo(restoring order: [UUID]) {
        carried = nil
        let places = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        pegs.sort { places[$0.id, default: 0] < places[$1.id, default: 0] }
    }

    private mutating func makeRoom() {
        guard let carried, var index = pegs.firstIndex(where: { $0.id == carried.id }) else { return }
        let x = carried.x + scroll
        var centers = restingCenters
        while index + 1 < pegs.count, x > centers[index + 1] {
            pegs.swapAt(index, index + 1)
            index += 1
            centers = restingCenters
        }
        while index > 0, x < centers[index - 1] {
            pegs.swapAt(index, index - 1)
            index -= 1
            centers = restingCenters
        }
    }

    private mutating func scrollWhileCarrying(for time: CGFloat) {
        guard let carried else { return }
        let zone = Token.slideScrollZone
        let pressure = carried.x < zone ? carried.x / zone - 1 : max(0, (carried.x - trailingLimit) / zone + 1)
        scrollTarget += pressure * Token.slideScrollSpeed * time
        clampScroll()
    }

    // MARK: Tag

    mutating func hangTag(at position: CGFloat?) {
        tagPosition = position
        updateTagZone()
        if isStill { settle() }
    }

    mutating func holdTag() { isTagHeld = true }

    /// Slides the held tag; the bottom of it lags behind.
    mutating func slideTag(to x: CGFloat) {
        guard width > 0 else { return }
        let previous = tagCenter
        // At the very end it returns to its usual place, which holds on displays of any width.
        tagPosition = x >= lastTagCenter ? nil : max(Token.tagInset, x) / width
        if !isStill { tagVelocity += (tagCenter - previous) * Token.tagSwing }
    }

    mutating func releaseTag() {
        isTagHeld = false
        updateTagZone()
        if isStill { settle() }
    }

    // MARK: Scrolling

    mutating func scroll(by distance: CGFloat) {
        scrollTarget += distance
        clampScroll()
        if isStill { scroll = scrollTarget }
    }

    /// Scrolls just enough to bring a whole card into view.
    mutating func reveal(_ id: UUID) {
        guard let index = pegs.firstIndex(where: { $0.id == id }) else { return }
        let center = restingCenters[index]
        let reach = pegs[index].size.width / 2 + Token.leadingInset
        if center - reach < scrollTarget { scrollTarget = center - reach }
        if center + reach - scrollTarget > trailingLimit { scrollTarget = center + reach - trailingLimit }
        clampScroll()
        if isStill { scroll = scrollTarget }
    }

    mutating func scrollToStart() {
        scrollTarget = 0
        scroll = 0
        scrollVelocity = 0
    }

    /// Resets scroll to zero while keeping cards and fading loads at their current on-screen x so list switches glide
    /// smoothly from where cards already were.
    private mutating func rebaseScrollToStart() {
        let shift = scroll
        scrollTarget = 0
        scroll = 0
        scrollVelocity = 0
        guard shift != 0 else { return }
        for index in pegs.indices { pegs[index].x -= shift }
        for index in fadingLoads.indices { fadingLoads[index].x -= shift }
    }

    private mutating func clampScroll() { scrollTarget = min(max(0, scrollTarget), maxScroll) }

    /// Cards sliding under a still pointer — from scrolling or a list switch — must not light up one after another.
    var suppressesHover: Bool { abs(scrollVelocity) > Token.hoverScrollSpeed || isSwitchingGlide }

    // MARK: Time

    private func restingTilt(_ peg: Peg) -> CGFloat { peg.id == straightened || peg.id == carried?.id ? 0 : peg.lean * Token.tilt }

    private func restingLift(_ peg: Peg) -> CGFloat { peg.id == straightened || peg.id == carried?.id ? 1 : 0 }

    private func restingLoad(_ peg: Peg) -> CGFloat { unloaded.contains(peg.id) ? 0 : peg.weight }

    /// Puts everything where it would come to rest.
    mutating func settle() {
        let centers = restingCenters
        scroll = scrollTarget
        for index in pegs.indices {
            let place = pegs[index].id == carried?.id ? (carried?.x ?? 0) + scroll : centers[index]
            pegs[index].rest(at: place, tilt: restingTilt(pegs[index]), lift: restingLift(pegs[index]), load: restingLoad(pegs[index]))
        }
        fadingLoads = []
        scrollVelocity = 0
        isSwitchingGlide = false
        tagAngle = 0
        tagVelocity = 0
        tagDip = 0
        tagDipVelocity = 0
        pull = nil
    }

    /// Moves time forward and reports whether anything is still moving.
    mutating func advance(by elapsed: TimeInterval) -> Bool {
        guard !isStill else { settle(); return false }
        // A long gap, such as a busy main thread, must not fling the cards.
        let time = CGFloat(min(max(elapsed, 0.001), 0.034))
        let steps = max(1, Int((time * 240).rounded(.up)))
        let step = time / CGFloat(steps)
        // Swings fade to a twentieth over the settling time.
        let damping = 3 / Token.settleTime

        scrollWhileCarrying(for: time)
        let previous = scroll
        scroll += (scrollTarget - scroll) * (1 - exp(-time * Token.scrollFollow))
        if abs(scrollTarget - scroll) < 0.2 { scroll = scrollTarget }
        let velocity = (scroll - previous) / time
        let change = velocity - scrollVelocity
        scrollVelocity = velocity
        var moving = scroll != scrollTarget || abs(velocity) > 1

        makeRoom()
        for index in fadingLoads.indices { fadingLoads[index].load *= exp(-time * Token.loadFollow) }
        fadingLoads.removeAll { $0.load < 0.01 }
        if !fadingLoads.isEmpty { moving = true }

        let centers = restingCenters
        for index in pegs.indices {
            var peg = pegs[index]
            let load = restingLoad(peg)
            peg.load += (load - peg.load) * (1 - exp(-time * Token.loadFollow))
            if abs(peg.load - load) < 0.01 { peg.load = load } else { moving = true }
            let tug = pull.flatMap { $0.id == peg.id ? $0.offset : nil }
            let tilt = tug == nil ? restingTilt(peg) : 0
            peg.tilt += (tilt - peg.tilt) * (1 - exp(-time * 14))
            let lift = tug == nil ? restingLift(peg) : 0
            peg.lift += (lift - peg.lift) * (1 - exp(-time * 16))
            if abs(peg.lift - lift) < 0.01 { peg.lift = lift } else { moving = true }
            // Moving the line sideways leaves the bottom of the cards behind.
            peg.angleVelocity += change * Token.scrollSwing
            let stiffness = Token.swingStiffness * Token.referenceHeight / max(70, peg.size.height)
            let drag = 2 * damping + (peg.id == straightened ? 8 : 0)
            let isCarried = peg.id == carried?.id
            if isCarried, let carried {
                peg.x += (carried.x + scroll - peg.x) * (1 - exp(-time * Token.slideFollow))
                peg.xVelocity = 0
                moving = true
            }
            for _ in 0..<steps {
                if !isCarried {
                    peg.xVelocity += (-170 * (peg.x - centers[index]) - 24 * peg.xVelocity) * step
                    peg.x += peg.xVelocity * step
                }
                if let tug {
                    peg.angle += (min(22, max(-22, -tug.dx * 0.6)) - peg.angle) * step * 30
                    peg.dip += (max(-8, tug.dy * 0.7) - peg.dip) * step * 34
                    peg.angleVelocity = 0
                    peg.dipVelocity = 0
                } else {
                    peg.angleVelocity += (-stiffness * peg.angle - drag * peg.angleVelocity) * step
                    peg.angle += peg.angleVelocity * step
                    peg.dipVelocity += (-420 * peg.dip - 13 * peg.dipVelocity) * step
                    peg.dip += peg.dipVelocity * step
                }
            }
            peg.angle = min(Token.maximumSwing, max(-Token.maximumSwing, peg.angle))
            peg.drop *= exp(-time * 11)
            if abs(peg.tilt - tilt) < 0.03 { peg.tilt = tilt } else { moving = true }
            if !isCarried, abs(peg.x - centers[index]) < 0.1, abs(peg.xVelocity) < 1 {
                peg.x = centers[index]
                peg.xVelocity = 0
            } else { moving = true }
            if abs(peg.drop) < 0.2 { peg.drop = 0 } else { moving = true }
            if tug != nil {
                moving = true
            } else {
                if abs(peg.angle) < 0.05, abs(peg.angleVelocity) < 0.4 {
                    peg.angle = 0
                    peg.angleVelocity = 0
                } else { moving = true }
                if abs(peg.dip) < 0.05, abs(peg.dipVelocity) < 1 {
                    peg.dip = 0
                    peg.dipVelocity = 0
                } else { moving = true }
            }
            pegs[index] = peg
        }
        if isSwitchingGlide {
            let gliding = pegs.indices.contains { index in
                pegs[index].id != carried?.id &&
                    (abs(pegs[index].xVelocity) > Token.hoverScrollSpeed || abs(pegs[index].x - centers[index]) > 4)
            }
            if !gliding { isSwitchingGlide = false }
        }
        if showsTag {
            for _ in 0..<steps {
                tagVelocity += (-60 * tagAngle - 2 * damping * tagVelocity) * step
                tagAngle += tagVelocity * step
                tagDipVelocity += (-420 * (tagDip - (isTagHeld ? Token.tagPull : 0)) - 26 * tagDipVelocity) * step
                tagDip += tagDipVelocity * step
            }
            tagAngle = min(Token.maximumSwing, max(-Token.maximumSwing, tagAngle))
            if isTagHeld {
                moving = true
            } else if abs(tagDip) < 0.05, abs(tagDipVelocity) < 1 {
                tagDip = 0
                tagDipVelocity = 0
            } else { moving = true }
            if abs(tagAngle) < 0.05, abs(tagVelocity) < 0.4 {
                tagAngle = 0
                tagVelocity = 0
            } else { moving = true }
        }
        return moving
    }

    // MARK: Sizes

    /// The picture's size on the line: its own shape however thin, never enlarged, and tall pages longer than the rest.
    static func pictureSize(for size: CGSize, isRecording: Bool = false) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: Token.pictureWidth, height: Token.pictureHeight) }
        let height = size.height > size.width * 2 ? Token.tallPictureHeight : Token.pictureHeight
        let scale = min(Token.pictureWidth / size.width, height / size.height, 1)
        let minimum = isRecording ? Token.minimumRecording : CGSize(width: Token.minimumPicture, height: Token.minimumPicture)
        return CGSize(width: max(minimum.width, (size.width * scale).rounded()),
                      height: max(minimum.height, (size.height * scale).rounded()))
    }

    /// `cover` is a copied picture's or video's thumbnail, whose shape its card follows like a screenshot's or a
    /// recording's; a wide frame stands in until it is drawn.
    static func cardSize(for entry: ScreenshotShelfStore.Entry, cover: CGSize? = nil) -> CGSize {
        let paper = Design.ScreenshotShelf.Paper.hangingSize
        // Pictures are never enlarged, so the stand-in is a full-sized wide frame rather than a bare 16:9.
        if entry.fileLook?.isMedia == true { return cardSize(for: cover ?? CGSize(width: 1920, height: 1080), isRecording: entry.isFilm) }
        guard entry.isText || entry.fileLook != nil else { return cardSize(for: entry.size, isRecording: entry.isFilm) }
        return CGSize(width: paper.width + 2 * Token.glassInset, height: paper.height + 2 * Token.glassInset)
    }

    /// The card around the picture; a recording's film edges take more room at the sides.
    static func cardSize(for size: CGSize, isRecording: Bool) -> CGSize {
        let picture = pictureSize(for: size, isRecording: isRecording)
        return CGSize(width: picture.width + 2 * (isRecording ? Token.filmInset : Token.glassInset),
                      height: picture.height + 2 * (isRecording ? Token.cardInset : Token.glassInset))
    }
}
