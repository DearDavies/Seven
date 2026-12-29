import AppKit

/// Slides one card along the bar. A picture of the card follows the pointer in front of the row while the row makes room.
@MainActor
final class ScreenshotShelfCardSlide {
    enum Ending {
        case placed
        /// Pulled away from the row far enough to be dragged elsewhere instead.
        case tornOff(NSEvent)
        /// The card or the shelf went away meanwhile.
        case interrupted
    }

    private typealias Token = Design.ScreenshotShelf
    let picture = NSImageView()
    private let surface: ScreenshotShelfSurface
    private let collection: NSCollectionView
    private let start: CGRect
    private let grab: CGPoint

    /// `grab` is where the pointer took the card, in the bar's coordinates.
    init(tile: NSView, grab: CGPoint, surface: ScreenshotShelfSurface, collection: NSCollectionView) {
        self.surface = surface
        self.collection = collection
        self.grab = grab
        start = surface.convert(tile.bounds, from: tile)
        if let bitmap = tile.bitmapImageRepForCachingDisplay(in: tile.bounds) {
            tile.cacheDisplay(in: tile.bounds, to: bitmap)
            let image = NSImage(size: tile.bounds.size)
            image.addRepresentation(bitmap)
            picture.image = image
        }
        picture.frame = start
        picture.wantsLayer = true
        // Cards are only a tint over the bar, so the one in front brings the bar's own colour along.
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
            picture.layer?.backgroundColor = surface.theme.surfaceRaised.cgColor
        }
        picture.layer?.cornerRadius = Token.cardRadius
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(Design.ScreenshotEditor.toolbarShadowOpacity)
        shadow.shadowBlurRadius = Token.slideShadowBlur
        shadow.shadowOffset = Design.ScreenshotEditor.toolbarShadowOffset
        picture.shadow = shadow
        surface.addSubview(picture)
    }

    /// Follows the pointer until the button is released. A loop of its own keeps the slide going when scrolling takes the
    /// pressed card out of the row.
    func track(from event: NSEvent, isValid: () -> Bool, move: (Int) -> Void) -> Ending {
        var latest = event
        while isValid(), let window = surface.window {
            let point = surface.convert(latest.locationInWindow, from: nil)
            if isTornOff(at: point) { return .tornOff(latest) }
            move(follow(point))
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 1.0 / 60),
                                              inMode: .eventTracking, dequeue: true) else { continue }
            if next.type == .leftMouseUp { return isValid() ? .placed : .interrupted }
            latest = next
        }
        return .interrupted
    }

    func isTornOff(at point: CGPoint) -> Bool {
        abs(surface.isVertical ? point.x - grab.x : point.y - grab.y) >= Token.slideTearDistance
    }

    /// Puts the picture at the pointer, scrolls when it is held near an end, and returns the place it is over.
    func follow(_ point: CGPoint) -> Int {
        let room = surface.scroll.frame
        var frame = start
        if surface.isVertical {
            frame.origin.y = min(max(room.minY, start.minY + point.y - grab.y), room.maxY - start.height)
            scroll(toward: point.y, from: room.minY, to: room.maxY)
        } else {
            frame.origin.x = min(max(room.minX, start.minX + point.x - grab.x), room.maxX - start.width)
            scroll(toward: point.x, from: room.minX, to: room.maxX)
        }
        picture.frame = frame
        let middle = collection.convert(CGPoint(x: frame.midX, y: frame.midY), from: surface)
        let card = surface.isVertical ? surface.cardSize.height : surface.cardSize.width
        let along = surface.isVertical ? middle.y : middle.x
        return Int(floor((along - Token.ringRoom + Token.cardSpacing / 2) / (card + Token.cardSpacing)))
    }

    private func scroll(toward point: CGFloat, from start: CGFloat, to end: CGFloat) {
        let zone = Token.slideScrollZone
        let pressure = max(-1, min(0, (point - start) / zone - 1)) + min(1, max(0, (point - end) / zone + 1))
        if pressure != 0 { surface.scroll.nudge(by: pressure * Token.slideScrollStep) }
    }

    /// Lets the picture glide into its place, then takes it away.
    func finish(over tile: NSView?, animated: Bool, completion: @escaping () -> Void) {
        let picture = picture
        guard animated, let tile else {
            picture.removeFromSuperview()
            completion()
            return
        }
        let end = surface.convert(tile.bounds, from: tile)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.fast
            picture.animator().frame = end
        } completionHandler: {
            MainActor.assumeIsolated {
                picture.removeFromSuperview()
                completion()
            }
        }
    }
}
