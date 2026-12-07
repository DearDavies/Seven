import AppKit
import SwiftUI

@MainActor
final class ScreenshotShelfSurface: NSView, ThemeApplying {
    var edge: ScreenshotShelfPosition = .top { didSet { needsDisplay = true } }
    weak var emptyLabel: NSTextField? { didSet { emptyLabel?.textColor = palette.inkSecondary } }
    private var palette = ThemePalette.system

    override var isFlipped: Bool { true }

    static func insets(for edge: ScreenshotShelfPosition) -> NSEdgeInsets {
        let shadow = Design.ScreenshotShelf.shadowInset
        return NSEdgeInsets(top: edge == .bottom ? shadow : 0, left: shadow,
                            bottom: edge == .bottom ? 0 : shadow, right: shadow)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        emptyLabel?.textColor = palette.inkSecondary
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let top = edge == .bottom ? Design.ScreenshotShelf.farEdgeRadius : Design.ScreenshotShelf.nearEdgeRadius
        let bottom = edge == .bottom ? Design.ScreenshotShelf.nearEdgeRadius : Design.ScreenshotShelf.farEdgeRadius
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                           bottomTrailingRadius: bottom, topTrailingRadius: top)
        let gutters = Self.insets(for: edge)
        let rect = CGRect(x: gutters.left, y: gutters.top, width: bounds.width - gutters.left - gutters.right,
                          height: bounds.height - gutters.top - gutters.bottom)
        let stroke = Design.ScreenshotShelf.hairline
        let path = shape.path(in: rect.insetBy(dx: stroke / 2, dy: stroke / 2)).cgPath

        context.saveGState()
        // Draw the shadow within the window so AppKit's larger floating-window shadow is unnecessary.
        let opacity = palette.variant == .dark ? 0.28 : 0.16
        context.setShadow(offset: .zero, blur: Design.ScreenshotShelf.shadowBlur,
                          color: NSColor.black.withAlphaComponent(opacity).cgColor)
        context.addPath(path)
        context.setFillColor(palette.surface.cgColor)
        context.fillPath()
        context.restoreGState()
        context.addPath(path)
        context.setStrokeColor(palette.separator.cgColor)
        context.setLineWidth(stroke)
        context.strokePath()
    }
}
