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
            guard state == .on, isEnabled, !palette.isSystem,
                  let check = Design.Icon.symbol("checkmark")?.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: frame.height * 2 / 3, weight: .semibold)
                        .applying(.init(paletteColors: [palette.onAccent]))
                  ) else {
                super.drawImage(image, withFrame: frame, in: controlView)
                return
            }

            let radius = min(Design.Radius.control, frame.height / 3)
            let box = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
            palette.switchFill.setFill()
            box.fill()
            if isHighlighted {
                palette.controlPressedFill.setFill()
                box.fill()
            }
            let mark = NSRect(x: frame.midX - check.size.width / 2, y: frame.midY - check.size.height / 2,
                              width: check.size.width, height: check.size.height)
            check.draw(in: mark, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
