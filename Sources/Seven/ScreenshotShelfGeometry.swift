import CoreGraphics

enum ScreenshotShelfGeometry {
    static func triggerRect(for edge: ScreenshotShelfPosition, screen: CGRect, otherScreens: [CGRect],
                            visibleBottom: CGFloat? = nil) -> CGRect? {
        guard edge != .manual else { return nil }
        let touchesAnotherScreen = otherScreens.contains { other in
            guard other != screen, min(screen.maxX, other.maxX) > max(screen.minX, other.minX) else { return false }
            let gap = edge == .top ? other.minY - screen.maxY : screen.minY - other.maxY
            return abs(gap) <= 1
        }
        guard !touchesAnotherScreen else { return nil }

        let bottom = max(screen.minY, visibleBottom ?? screen.minY)
        let inset = screen.width * (edge == .top ? 1.0 / 3 : 0.1)
        let y = edge == .top ? screen.maxY - 2 : bottom - 1
        return CGRect(x: screen.minX + inset, y: y, width: screen.width - 2 * inset, height: 3)
    }

    static func safeHoverFrame(panel: CGRect, screen: CGRect, edge: ScreenshotShelfPosition,
                               entryPoint: CGPoint?) -> CGRect {
        let minX = min(panel.minX, entryPoint?.x ?? panel.minX)
        let maxX = max(panel.maxX, (entryPoint?.x ?? panel.maxX) + 1)
        let minY = edge == .bottom ? screen.minY - 1 : panel.minY
        let maxY = edge == .bottom ? panel.maxY : screen.maxY + 1
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func panelFrame(for position: ScreenshotShelfPosition, screen: CGRect, visible: CGRect,
                           safeTop: CGFloat, size: CGSize, edgeGap: CGFloat = 0, dockTop: CGFloat? = nil) -> CGRect {
        let bottom = max(visible.minY, dockTop ?? visible.minY) + edgeGap
        let top = min(visible.maxY, screen.maxY - safeTop) - edgeGap
        let height = min(size.height, max(0, top - bottom))
        let width = min(size.width, visible.width)
        let x = min(max(screen.midX - width / 2, visible.minX), visible.maxX - width)
        let y = position == .bottom ? bottom : top - height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
