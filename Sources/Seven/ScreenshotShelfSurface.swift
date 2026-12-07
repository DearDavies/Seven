import AppKit
import SwiftUI

@MainActor
final class ScreenshotShelfSurface: NSView, ThemeApplying {
    var edge: ScreenshotShelfPosition = .top { didSet { needsDisplay = true } }
    weak var emptyLabel: NSTextField? { didSet { emptyLabel?.textColor = palette.inkSecondary } }
    private var palette = ThemePalette.system

    override var isFlipped: Bool { true }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        emptyLabel?.textColor = palette.inkSecondary
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenshotShelf.radius
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: edge == .right ? radius : 0,
            bottomLeadingRadius: edge == .left ? 0 : radius,
            bottomTrailingRadius: edge == .right ? 0 : radius,
            topTrailingRadius: edge == .left ? radius : 0,
            style: .continuous
        )
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let stroke = Design.ScreenshotShelf.hairline
        let path = shape.path(in: bounds.insetBy(dx: stroke / 2, dy: stroke / 2)).cgPath
        context.addPath(path)
        context.setFillColor(palette.surface.cgColor)
        context.setStrokeColor(palette.separator.cgColor)
        context.setLineWidth(stroke)
        context.drawPath(using: .fillStroke)
    }
}
