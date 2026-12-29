import CoreGraphics

enum ScreenshotShelfGeometry {
    /// Fraction of a side edge kept clear at each end, away from hot corners, the menu bar and the Dock's corners.
    static let sideEdgeInset: CGFloat = 0.2

    /// The strip that opens the shelf: the middle third of the top edge, or the middle of a side edge.
    /// An edge that meets another display is a seam the pointer crosses, so it never opens the shelf.
    static func triggerRect(for edge: ScreenshotShelfPosition, screen: CGRect, otherScreens: [CGRect]) -> CGRect? {
        guard edge != .manual else { return nil }
        let touchesAnotherScreen = otherScreens.contains { other in
            guard other != screen else { return false }
            switch edge {
            case .top:
                return min(screen.maxX, other.maxX) > max(screen.minX, other.minX) && abs(other.minY - screen.maxY) <= 1
            case .left:
                return min(screen.maxY, other.maxY) > max(screen.minY, other.minY) && abs(other.maxX - screen.minX) <= 1
            case .right:
                return min(screen.maxY, other.maxY) > max(screen.minY, other.minY) && abs(other.minX - screen.maxX) <= 1
            case .manual:
                return false
            }
        }
        guard !touchesAnotherScreen else { return nil }
        switch edge {
        case .top:
            let inset = screen.width / 3
            return CGRect(x: screen.minX + inset, y: screen.maxY - 2, width: screen.width - 2 * inset, height: 3)
        case .left, .right:
            let inset = screen.height * sideEdgeInset
            let x = edge == .left ? screen.minX - 1 : screen.maxX - 2
            return CGRect(x: x, y: screen.minY + inset, width: 3, height: screen.height - 2 * inset)
        case .manual:
            return nil
        }
    }

    /// The panel plus the corridor back to the edge it opened from, where leaving does not close it.
    static func safeHoverFrame(panel: CGRect, screen: CGRect, edge: ScreenshotShelfPosition,
                               entryPoint: CGPoint?) -> CGRect {
        switch edge {
        case .left, .right:
            let minY = min(panel.minY, entryPoint?.y ?? panel.minY)
            let maxY = max(panel.maxY, (entryPoint?.y ?? panel.maxY) + 1)
            let minX = edge == .left ? screen.minX - 1 : panel.minX
            let maxX = edge == .left ? panel.maxX : screen.maxX + 1
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case .top, .manual:
            let minX = min(panel.minX, entryPoint?.x ?? panel.minX)
            let maxX = max(panel.maxX, (entryPoint?.x ?? panel.maxX) + 1)
            return CGRect(x: minX, y: panel.minY, width: maxX - minX, height: screen.maxY + 1 - panel.minY)
        }
    }

    /// The top bar sits centered under the menu bar and notch; a side column sits centered beside the Dock or screen edge.
    static func panelFrame(for position: ScreenshotShelfPosition, screen: CGRect, visible: CGRect,
                           safeTop: CGFloat, size: CGSize, edgeGap: CGFloat = 0) -> CGRect {
        let top = min(visible.maxY, screen.maxY - safeTop) - edgeGap
        let bottom = visible.minY + edgeGap
        let width = min(size.width, visible.width)
        switch position {
        case .left, .right:
            let height = min(size.height, max(0, top - bottom))
            let x = position == .left ? visible.minX + edgeGap : visible.maxX - edgeGap - width
            let y = min(max((top + bottom) / 2 - height / 2, bottom), top - height)
            return CGRect(x: x, y: y, width: width, height: height)
        case .top, .manual:
            let height = min(size.height, max(0, top - bottom))
            let x = min(max(screen.midX - width / 2, visible.minX), visible.maxX - width)
            return CGRect(x: x, y: top - height, width: width, height: height)
        }
    }

    /// The window frame that keeps up to `room` on the edge side for a bar travelling toward its edge, and where the
    /// bar sits inside it. The room ends at the panel's own screen, so it never reaches over a neighboring display;
    /// the bar is cut off at the screen edge instead.
    static func travelFrame(panel: CGRect, edge: ScreenshotShelfPosition, room: CGFloat,
                            screen: CGRect) -> (frame: CGRect, bar: CGRect) {
        let available = switch edge {
        case .left: panel.minX - screen.minX
        case .right: screen.maxX - panel.maxX
        case .top, .manual: screen.maxY - panel.maxY
        }
        let room = min(room, max(0, available))
        var frame = panel
        var bar = CGRect(origin: .zero, size: panel.size)
        switch edge {
        case .left:
            frame.origin.x -= room
            frame.size.width += room
            bar.origin.x = room
        case .right: frame.size.width += room
        case .top, .manual: frame.size.height += room
        }
        return (frame, bar)
    }

    /// Room for the column along a side edge, used to fit whole cards rather than cut one off.
    static func sideColumnRoom(screen: CGRect, visible: CGRect, safeTop: CGFloat, edgeGap: CGFloat) -> CGFloat {
        max(0, min(visible.maxY, screen.maxY - safeTop) - visible.minY - 2 * edgeGap)
    }

    /// Which edge of the bar is being dragged.
    enum ResizeEdge: Equatable {
        case left, right, top, bottom

        var isHorizontal: Bool { self == .left || self == .right }
    }

    /// What dragging an edge adjusts: how many cards show along the main axis, or the cards' own size on the cross axis.
    enum ResizeKind: Equatable {
        case count, cardScale
    }

    struct ResizeTarget: Equatable {
        let edge: ResizeEdge
        let kind: ResizeKind
        let rect: CGRect
    }

    /// Interactive resize strips around `barRect` in flipped surface coordinates (`minY` at top).
    /// Main-axis edges change visible card count; the single inward-facing cross-axis edge scales the cards themselves.
    static func resizeTargets(barRect: CGRect, position: ScreenshotShelfPosition, allowsCountResize: Bool,
                              allowsCardResize: Bool, outerInset: CGFloat, horizontalInnerInset: CGFloat,
                              verticalInnerInset: CGFloat) -> [ResizeTarget] {
        guard barRect.width > 0, barRect.height > 0 else { return [] }
        let horizontalThickness = outerInset + horizontalInnerInset
        let verticalThickness = outerInset + verticalInnerInset
        var targets: [ResizeTarget] = []
        switch position.panelEdge {
        case .top, .manual:
            if allowsCountResize {
                targets.append(.init(edge: .left, kind: .count,
                                     rect: CGRect(x: barRect.minX - outerInset, y: barRect.minY,
                                                  width: horizontalThickness, height: barRect.height)))
                targets.append(.init(edge: .right, kind: .count,
                                     rect: CGRect(x: barRect.maxX - horizontalInnerInset, y: barRect.minY,
                                                  width: horizontalThickness, height: barRect.height)))
            }
            if allowsCardResize {
                let inset = allowsCountResize ? horizontalInnerInset : 0
                let width = max(0, barRect.width - 2 * inset)
                targets.append(.init(edge: .bottom, kind: .cardScale,
                                     rect: CGRect(x: barRect.minX + inset, y: barRect.maxY - verticalInnerInset,
                                                  width: width, height: verticalThickness)))
            }
        case .left, .right:
            if allowsCountResize {
                targets.append(.init(edge: .top, kind: .count,
                                     rect: CGRect(x: barRect.minX, y: barRect.minY - outerInset,
                                                  width: barRect.width, height: verticalThickness)))
                targets.append(.init(edge: .bottom, kind: .count,
                                     rect: CGRect(x: barRect.minX, y: barRect.maxY - verticalInnerInset,
                                                  width: barRect.width, height: verticalThickness)))
            }
            if allowsCardResize {
                let inset = allowsCountResize ? verticalInnerInset : 0
                let height = max(0, barRect.height - 2 * inset)
                let edge: ResizeEdge = position == .left ? .right : .left
                let x = position == .left ? barRect.maxX - horizontalInnerInset : barRect.minX - outerInset
                targets.append(.init(edge: edge, kind: .cardScale,
                                     rect: CGRect(x: x, y: barRect.minY + inset,
                                                  width: horizontalThickness, height: height)))
            }
        }
        return targets
    }

    /// Card size for `width`, clamped to `minWidth...maxWidth` while preserving `baseSize`'s aspect ratio.
    static func cardSize(forWidth width: CGFloat, baseSize: CGSize = Design.ScreenshotShelf.cardSize,
                         minWidth: CGFloat = Design.ScreenshotShelf.minimumCardWidth,
                         maxWidth: CGFloat = Design.ScreenshotShelf.maximumCardWidth) -> CGSize {
        let clamped = min(max(width, minWidth), max(minWidth, maxWidth))
        let roundedWidth = clamped.rounded()
        let roundedHeight = (roundedWidth * baseSize.height / baseSize.width).rounded()
        return CGSize(width: roundedWidth, height: roundedHeight)
    }

    /// New card size as the cross-axis edge moves from `startPoint` to `currentPoint` in screen coordinates (y up).
    /// Because the screen-facing edge stays anchored, the dragged edge tracks the pointer 1:1.
    static func scaledCardSize(startSize: CGSize, edge: ResizeEdge, startPoint: CGPoint, currentPoint: CGPoint,
                               baseSize: CGSize = Design.ScreenshotShelf.cardSize,
                               minWidth: CGFloat = Design.ScreenshotShelf.minimumCardWidth,
                               maxWidth: CGFloat = Design.ScreenshotShelf.maximumCardWidth) -> CGSize {
        let desiredWidth: CGFloat = switch edge {
        case .bottom:
            (startSize.height + (startPoint.y - currentPoint.y)) * baseSize.width / baseSize.height
        case .right:
            startSize.width + (currentPoint.x - startPoint.x)
        case .left:
            startSize.width + (startPoint.x - currentPoint.x)
        case .top:
            (startSize.height + (currentPoint.y - startPoint.y)) * baseSize.width / baseSize.height
        }
        return cardSize(forWidth: desiredWidth, baseSize: baseSize, minWidth: minWidth, maxWidth: maxWidth)
    }

    /// New centered window length as one edge moves from `startPoint` to `currentPoint` in screen coordinates (y up).
    /// Because the panel stays centered, moving one edge outward by `delta` grows the total length by `2 * delta`.
    static func resizedLength(startLength: CGFloat, edge: ResizeEdge, startPoint: CGPoint, currentPoint: CGPoint,
                              minLength: CGFloat, maxLength: CGFloat) -> CGFloat {
        let delta: CGFloat = switch edge {
        case .left: startPoint.x - currentPoint.x
        case .right: currentPoint.x - startPoint.x
        case .top: currentPoint.y - startPoint.y
        case .bottom: startPoint.y - currentPoint.y
        }
        let upper = max(minLength, maxLength)
        return min(max(startLength + 2 * delta, minLength), upper)
    }
}
