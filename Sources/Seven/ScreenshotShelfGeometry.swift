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

    /// The part of the desktop a shelf on `edge` leaves free, where a preview goes.
    static func previewArea(beside panel: CGRect, edge: ScreenshotShelfPosition, visible: CGRect) -> CGRect {
        var area = visible
        switch edge {
        case .top, .manual: area.size.height = max(0, panel.minY - visible.minY)
        case .left:
            area.origin.x = panel.maxX
            area.size.width = max(0, visible.maxX - panel.maxX)
        case .right: area.size.width = max(0, panel.minX - visible.minX)
        }
        return area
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
}
