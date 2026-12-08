import AppKit

/// Shared frozen-screen dim mask for region selection, region editing, and window editing; excluded from exported images.
enum FrozenCaptureMask {
    static func shadePath(in bounds: CGRect, revealing rects: [CGRect], cornerRadii: CGSize) -> CGPath {
        let shade = CGMutablePath()
        shade.addRect(bounds)
        let holes = rects.filter { !$0.isEmpty }.map {
            let width = max(0, min(cornerRadii.width, $0.width / 2))
            let height = max(0, min(cornerRadii.height, $0.height / 2))
            return CGPath(roundedRect: $0, cornerWidth: width, cornerHeight: height, transform: nil)
        }
        // Merge overlapping windows so the even-odd mask does not dim their shared area.
        if let first = holes.first {
            shade.addPath(holes.dropFirst().reduce(first) { $0.union($1) })
        }
        return shade
    }
    /// Scrolling capture draws only the mask outside the selection without freezing the backdrop; mouse pass-through is controlled by the owning window.
    static func drawOverlay(in bounds: CGRect, revealing rect: CGRect) {
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: rect.intersection(bounds)))
        path.windingRule = .evenOdd
        Design.ScreenshotCapture.maskFill.setFill()
        path.fill()
    }
}
