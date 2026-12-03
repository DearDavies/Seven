import AppKit

class ContentFontPanel: NSPanel {
    var onFontScroll: ((Int) -> Void)?
    private var accumulatedScroll: CGFloat = 0

    override func sendEvent(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard event.type == .scrollWheel, modifiers == .command, let onFontScroll else {
            if event.type == .scrollWheel { accumulatedScroll = 0 }
            super.sendEvent(event)
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        if !event.hasPreciseScrollingDeltas {
            if event.scrollingDeltaY != 0 { onFontScroll(event.scrollingDeltaY > 0 ? 1 : -1) }
            return
        }
        if event.phase.contains(.began) { accumulatedScroll = 0 }
        accumulatedScroll += event.scrollingDeltaY
        let stepDistance: CGFloat = 12
        let steps = Int(accumulatedScroll / stepDistance)
        if steps != 0 {
            accumulatedScroll -= CGFloat(steps) * stepDistance
            onFontScroll(steps)
        }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty { accumulatedScroll = 0 }
    }
}
