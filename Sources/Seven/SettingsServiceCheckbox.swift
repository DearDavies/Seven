import AppKit

final class SettingsServiceCheckbox: NSButton {
    override class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    func applyTheme(_ palette: ThemePalette) {
        guard let cell = cell as? Cell else { return }
        cell.palette = palette
        needsDisplay = true
    }

    private final class Cell: NSButtonCell {
        var palette = ThemePalette.system

        override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
            // Locked services (always on) dim the theme fill like a disabled native checkbox instead of falling back to the system accent.
            guard state == .on, !palette.usesNativeAccent,
                  let check = Design.Icon.symbol("checkmark")?.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: frame.height * 2 / 3, weight: .semibold)
                        .applying(.init(paletteColors: [palette.onAccentGlyph]))
                  ) else {
                super.drawImage(image, withFrame: frame, in: controlView)
                return
            }

            let context = NSGraphicsContext.current?.cgContext
            if !isEnabled {
                context?.saveGState()
                context?.setAlpha(Design.Opacity.disabled)
                context?.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            let radius = min(Design.Radius.control, frame.height / 3)
            let box = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
            palette.switchFill.setFill()
            box.fill()
            if isHighlighted, isEnabled {
                palette.controlPressedFill.setFill()
                box.fill()
            }
            let mark = NSRect(x: frame.midX - check.size.width / 2, y: frame.midY - check.size.height / 2,
                              width: check.size.width, height: check.size.height)
            check.draw(in: mark, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if !isEnabled {
                context?.endTransparencyLayer()
                context?.restoreGState()
            }
        }
    }
}
