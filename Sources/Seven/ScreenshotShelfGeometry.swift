import CoreGraphics

enum ScreenshotShelfGeometry {
    static func triggerRect(for edge: ScreenshotShelfPosition, screen: CGRect, otherScreens: [CGRect]) -> CGRect? {
        let tolerance: CGFloat = 1
        for other in otherScreens where other != screen {
            let overlapX = min(screen.maxX, other.maxX) - max(screen.minX, other.minX)
            let overlapY = min(screen.maxY, other.maxY) - max(screen.minY, other.minY)
            switch edge {
            case .top where overlapX > 0 && abs(other.minY - screen.maxY) <= tolerance: return nil
            case .left where overlapY > 0 && abs(other.maxX - screen.minX) <= tolerance: return nil
            case .right where overlapY > 0 && abs(other.minX - screen.maxX) <= tolerance: return nil
            default: break
            }
        }
        switch edge {
        case .top:
            return CGRect(x: screen.minX + screen.width / 3, y: screen.maxY - 2, width: screen.width / 3, height: 3)
        case .left:
            return CGRect(x: screen.minX - 1, y: screen.minY + screen.height / 3, width: 3, height: screen.height / 3)
        case .right:
            return CGRect(x: screen.maxX - 2, y: screen.minY + screen.height / 3, width: 3, height: screen.height / 3)
        case .manual:
            return nil
        }
    }

    static func safeHoverFrame(panel: CGRect, screen: CGRect, edge: ScreenshotShelfPosition,
                               entryPoint: CGPoint?) -> CGRect {
        var safe = panel
        switch edge.panelEdge {
        case .top:
            if let entryPoint {
                safe = safe.union(CGRect(x: entryPoint.x, y: safe.minY, width: 1, height: safe.height))
            }
            safe.size.height = screen.maxY - safe.minY + 1
        case .left:
            if let entryPoint {
                safe = safe.union(CGRect(x: safe.minX, y: entryPoint.y, width: safe.width, height: 1))
            }
            safe.size.width = safe.maxX - screen.minX
            safe.origin.x = screen.minX
        case .right:
            if let entryPoint {
                safe = safe.union(CGRect(x: safe.minX, y: entryPoint.y, width: safe.width, height: 1))
            }
            safe.size.width = screen.maxX - safe.minX + 1
        case .manual: break
        }
        return safe
    }

    static func panelFrame(for position: ScreenshotShelfPosition, screen: CGRect, visible: CGRect,
                           safeTop: CGFloat, size: CGSize) -> CGRect {
        let top = min(visible.maxY, screen.maxY - safeTop)
        let area = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: max(0, top - visible.minY))
        let size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        let centerX = min(max(screen.midX - size.width / 2, area.minX), area.maxX - size.width)
        let centerY = min(max(screen.midY - size.height / 2, area.minY), area.maxY - size.height)
        switch position.panelEdge {
        case .left: return CGRect(origin: CGPoint(x: area.minX, y: centerY), size: size)
        case .right: return CGRect(origin: CGPoint(x: area.maxX - size.width, y: centerY), size: size)
        default: return CGRect(origin: CGPoint(x: centerX, y: area.maxY - size.height), size: size)
        }
    }
}
