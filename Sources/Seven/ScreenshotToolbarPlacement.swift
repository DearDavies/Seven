import CoreGraphics

enum ScreenshotToolbarPlacement {
    /// The main panel includes the active tool's options, so all rows move and clear the dimensions panel together.
    static func resolve(main: CGRect, dimensionsSize: CGSize, selection: CGRect, screen: CGRect,
                        gap: CGFloat, canMoveMain: Bool) -> (main: CGRect, dimensions: CGRect) {
        let area = screen.insetBy(dx: gap, dy: gap)
        let left = min(max(selection.minX, area.minX), max(area.minX, area.maxX - dimensionsSize.width))
        func dimensions(x: CGFloat, y: CGFloat) -> CGRect {
            CGRect(origin: CGPoint(x: x, y: y), size: dimensionsSize)
        }
        let above = dimensions(x: left, y: selection.maxY + gap)
        let insideY = min(max(selection.maxY - dimensionsSize.height - gap, area.minY),
                          max(area.minY, area.maxY - dimensionsSize.height))
        let inside = dimensions(x: left, y: insideY)
        let preferred = area.contains(above) ? above : inside
        let exclusion = main.insetBy(dx: -gap, dy: -gap)
        func fits(_ frame: CGRect) -> Bool {
            area.contains(frame) && frame.intersection(exclusion).isEmpty
        }

        if fits(preferred) { return (main, preferred) }

        let sideBySide = [
            dimensions(x: main.minX - gap - dimensionsSize.width, y: preferred.minY),
            dimensions(x: main.maxX + gap, y: preferred.minY)
        ]
        if let freeSide = sideBySide.first(where: fits) { return (main, freeSide) }

        if main.minY >= above.minY {
            // Lift only automatically placed tools to make room for the dimensions row against the selection.
            let lift = max(0, above.maxY + gap - main.minY)
            let raisedMain = main.offsetBy(dx: 0, dy: lift)
            let stacked = dimensions(x: left, y: raisedMain.minY - gap - dimensionsSize.height)
            if (lift == 0 || canMoveMain), area.contains(raisedMain), area.contains(stacked) {
                return (raisedMain, stacked)
            }
        }

        let remaining = [
            inside,
            dimensions(x: left, y: main.minY - gap - dimensionsSize.height),
            dimensions(x: left, y: main.maxY + gap)
        ]
        return (main, remaining.first(where: fits) ?? preferred)
    }
}
