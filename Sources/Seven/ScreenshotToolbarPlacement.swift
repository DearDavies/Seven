import CoreGraphics

enum ScreenshotToolbarPlacement {
    /// The main panel includes the active tool's options, so all rows move and clear the dimensions panel together.
    static func resolve(main: CGRect, dimensionsSize: CGSize, selection: CGRect, screen: CGRect,
                        gap: CGFloat, stacksAtTop: Bool) -> (main: CGRect, dimensions: CGRect) {
        let area = screen.insetBy(dx: gap, dy: gap)
        let width = dimensionsSize.width
        let height = dimensionsSize.height
        let rightmost = max(area.minX, area.maxX - width)
        let selectionLeft = min(max(selection.minX, area.minX), rightmost)
        func dimensions(y: CGFloat) -> CGRect {
            CGRect(origin: CGPoint(x: selectionLeft, y: y), size: dimensionsSize)
        }

        let aboveY = selection.maxY + gap
        let above = dimensions(y: aboveY)
        let insideY = min(max(selection.maxY - height - gap, area.minY), max(area.minY, area.maxY - height))
        let inside = dimensions(y: insideY)
        let preferred = area.contains(above) ? above : inside
        let exclusion = main.insetBy(dx: -gap, dy: -gap)
        func fits(_ frame: CGRect) -> Bool {
            area.contains(frame) && frame.intersection(exclusion).isEmpty
        }

        if stacksAtTop {
            let lift = max(0, aboveY + height + gap - main.minY)
            let raisedMain = main.offsetBy(dx: 0, dy: lift)
            let outside = dimensions(y: raisedMain.minY - gap - height)
            if area.contains(raisedMain), area.contains(outside) {
                return (raisedMain, outside)
            }

            let stackedInside = dimensions(y: min(insideY, main.minY - gap - height))
            if fits(stackedInside) { return (main, stackedInside) }
        } else if fits(preferred) {
            return (main, preferred)
        }

        // Use whatever vertical space remains around the full toolbar frame.
        let belowToolbar = dimensions(y: main.minY - gap - height)
        let aboveToolbar = dimensions(y: main.maxY + gap)
        return (main, [belowToolbar, aboveToolbar].first(where: fits) ?? preferred)
    }

    static func avoidingDimensions(_ main: CGRect, dimensions: CGRect, screen: CGRect, gap: CGFloat) -> CGRect {
        let clearance = dimensions.insetBy(dx: -gap, dy: -gap)
        guard !main.intersection(clearance).isEmpty else { return main }

        let area = screen.insetBy(dx: gap, dy: gap)
        let offsets = [
            CGSize(width: 0, height: clearance.maxY - main.minY),
            CGSize(width: 0, height: clearance.minY - main.maxY),
            CGSize(width: clearance.maxX - main.minX, height: 0),
            CGSize(width: clearance.minX - main.maxX, height: 0)
        ]
        return offsets.sorted { abs($0.width) + abs($0.height) < abs($1.width) + abs($1.height) }
            .lazy.map { main.offsetBy(dx: $0.width, dy: $0.height) }
            .first(where: area.contains) ?? main
    }
}
