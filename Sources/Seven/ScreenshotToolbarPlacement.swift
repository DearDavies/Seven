import CoreGraphics

enum ScreenshotToolbarPlacement {
    /// The main panel includes the active tool's options, so all rows move and clear the dimensions panel together.
    static func resolve(main: CGRect, dimensionsSize: CGSize, selection: CGRect, screen: CGRect,
                        gap: CGFloat, stacksAtTop: Bool, canMoveMain: Bool) -> (main: CGRect, dimensions: CGRect) {
        let area = screen.insetBy(dx: gap, dy: gap)
        let width = dimensionsSize.width
        let height = dimensionsSize.height
        let rightmost = max(area.minX, area.maxX - width)
        let selectionLeft = min(max(selection.minX, area.minX), rightmost)
        let toolbarLeft = min(max(main.minX, area.minX), rightmost)
        func dimensions(x: CGFloat, y: CGFloat) -> CGRect {
            CGRect(origin: CGPoint(x: x, y: y), size: dimensionsSize)
        }

        let aboveY = selection.maxY + gap
        let above = dimensions(x: selectionLeft, y: aboveY)
        let insideY = min(max(selection.maxY - height - gap, area.minY), max(area.minY, area.maxY - height))
        let inside = dimensions(x: selectionLeft, y: insideY)
        let preferred = area.contains(above) ? above : inside
        let exclusion = main.insetBy(dx: -gap, dy: -gap)
        func fits(_ frame: CGRect) -> Bool {
            area.contains(frame) && frame.intersection(exclusion).isEmpty
        }

        if stacksAtTop {
            let lift = max(0, aboveY + height + gap - main.minY)
            let raisedMain = main.offsetBy(dx: 0, dy: lift)
            let outside = dimensions(x: toolbarLeft, y: raisedMain.minY - gap - height)
            if (lift == 0 || canMoveMain), area.contains(raisedMain), area.contains(outside) {
                return (raisedMain, outside)
            }

            let selectionRight = min(max(selectionLeft, selection.maxX - width), rightmost)
            let leftInside = min(max(toolbarLeft, selectionLeft), selectionRight)
            let stackedInside = dimensions(x: leftInside, y: min(insideY, main.minY - gap - height))
            if fits(stackedInside) { return (main, stackedInside) }
        } else if fits(preferred) {
            return (main, preferred)
        }

        // Use whatever vertical space remains around the full toolbar frame.
        let belowToolbar = dimensions(x: toolbarLeft, y: main.minY - gap - height)
        let aboveToolbar = dimensions(x: toolbarLeft, y: main.maxY + gap)
        return (main, [belowToolbar, aboveToolbar].first(where: fits) ?? preferred)
    }
}
