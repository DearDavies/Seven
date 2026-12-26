import AppKit
import CoreImage

/// Annotation tool identifiers; step numbers and text share a toolbar entry.
enum ScreenshotEditorTool: Int, CaseIterable {
    case rectangle, ellipse, line, arrow, pencil, mosaic, text
    // Tool preferences are persisted by rawValue; keep the original numeric ID for spotlight.
    case highlight = 8

    static var toolbarCases: [Self] { allCases }

    var title: String {
        switch self {
        case .rectangle: return L10n.text("rectangle")
        case .ellipse: return L10n.text("ellipse")
        case .line: return L10n.text("straightLine")
        case .arrow: return L10n.text("arrow")
        case .pencil: return L10n.text("pen")
        case .mosaic: return L10n.text("pixelate")
        case .text: return L10n.text("textAnnotation")
        case .highlight: return L10n.text("spotlight")
        }
    }
    /// Default sizes for each annotation tool.
    var defaultSize: CGFloat {
        switch self {
        case .rectangle, .ellipse, .mosaic, .highlight: return 3
        case .line, .pencil: return 16
        case .arrow: return 10
        case .text: return 18
        }
    }
    /// Clamps integer size-control values per tool.
    var sizeRange: ClosedRange<Int> {
        switch self {
        case .text: return 10...100
        case .mosaic: return 1...10
        default: return 1...40
        }
    }
    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .pencil: return "pencil.tip"
        case .mosaic: return Design.Icon.screenshotMosaic
        case .text: return "text.bubble"
        case .highlight: return Design.Icon.screenshotFocus
        }
    }
}

/// The three text annotation styles.
enum ScreenshotEditorTextStyle: Int, CaseIterable {
    case plain, background, outline
    static let toolbarCases: [Self] = [.background, .outline, .plain]
    var title: String { [L10n.text("plainText"), L10n.text("backgroundColor"), L10n.text("border")][rawValue] }
}

enum ScreenshotShapeMode: Int, CaseIterable {
    case outline, fill, solid
    var title: String { [L10n.text("outline"), L10n.text("fill"), L10n.text("solidFill")][rawValue] }
}

enum ScreenshotArrowStyle: Int, CaseIterable {
    // Keep persisted raw values after removing the legacy thin-shaft solid-head style (0).
    case openHead = 1, solid = 2, filledHead = 3
    var title: String {
        switch self {
        case .openHead: L10n.text("openArrowhead")
        case .solid: L10n.text("thickFilledArrow")
        case .filledHead: L10n.text("arrow")
        }
    }
}

enum ScreenshotPencilMode: Int, CaseIterable {
    case freehand, highlighter
    static let toolbarCases: [Self] = [.highlighter, .freehand]
    var title: String { self == .highlighter ? L10n.text("straightHighlighter") : L10n.text("freehandPen") }
    var symbol: String { self == .highlighter ? "text.line.magnify" : "scribble" }
}

enum ScreenshotAnnotationMarker: Int, CaseIterable {
    case none, dot, number
    var title: String { [L10n.text("plainText"), L10n.text("dot"), L10n.text("number")][rawValue] }
    var symbol: String { ["nosign", "circle.fill", "1.circle.fill"][rawValue] }
}

struct ScreenshotEditorStroke: Equatable {
    let id: UUID
    var tool: ScreenshotEditorTool
    var isDeleted=false
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var color: NSColor
    var width: CGFloat
    var opacity: CGFloat
    var text = ""
    var textBoxWidth: CGFloat?
    var textWidthIsManual = false
    var textMaximumWidth = Design.AnnotationEditor.maximumAutoWidth
    var textTopY: CGFloat?
    var marker: ScreenshotAnnotationMarker = .none
    var markerAnchor: CGPoint?
    var markerSize = Design.ScreenshotEditor.textSize
    var isEditingPreview = false
    var isPlacementPreview = false
    var textLayoutBounds: CGRect?
    var focusIsEllipse = false
    var serial = 0
    var filled = false
    var fillHasBorder = false
    var cornerRadius = Design.ScreenshotEditor.defaultCornerRadius
    var dashed = false
    var shapeMode: ScreenshotShapeMode {
        get { filled ? (fillHasBorder ? .fill : .solid) : .outline }
        set { filled = newValue != .outline; fillHasBorder = newValue == .fill }
    }
    var rounded = false
    var blurred = false
    var curved = false
    var control1: CGPoint?
    var control2: CGPoint?
    var arrowStyle: ScreenshotArrowStyle = .solid
    var pencilMode: ScreenshotPencilMode = .freehand
    var textStyle: ScreenshotEditorTextStyle = .background
    mutating func setCurved(_ value: Bool) {
        curved = value
        if value, control1 == nil || control2 == nil { resetCurveControls() }
    }
    mutating func resetCurveControls() {
        let dx = end.x - start.x, dy = end.y - start.y
        control1 = CGPoint(x: start.x + dx / 3 - dy / 4, y: start.y + dy / 3 + dx / 4)
        control2 = CGPoint(x: start.x + dx * 2 / 3 - dy / 4, y: start.y + dy * 2 / 3 + dx / 4)
    }
    var rect: CGRect { CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x-start.x), height: abs(end.y-start.y)) }
    var textEditorFrame: CGRect { rect.insetBy(dx: -Design.AnnotationEditor.inset, dy: -Design.AnnotationEditor.inset) }
    var textDecorationFrame: CGRect { textEditorFrame.insetBy(dx: Design.AnnotationEditor.borderWidth, dy: Design.AnnotationEditor.borderWidth) }
    var textGlyphFrame: CGRect {
        let height = ScreenshotEditorGeometry.textSize(text, font: Design.ScreenshotEditor.font(size: width), wrappingWidth: textBoxWidth).height
        return CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
    }
    func hitsTextBorder(_ point: CGPoint) -> Bool {
        let frame = textDecorationFrame
        let tolerance = Design.ScreenshotEditor.handleSize / 2
        return frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point) && !frame.insetBy(dx: tolerance, dy: tolerance).contains(point)
    }
    func hitsMarker(_ point: CGPoint) -> Bool {
        guard marker != .none, let anchor = markerAnchor else { return false }
        let radius = markerSize * (marker == .dot ? Design.ScreenshotEditor.annotationDotRatio : Design.ScreenshotEditor.annotationNumberRatio)
        return hypot(point.x - anchor.x, point.y - anchor.y) <= max(radius, Design.ScreenshotEditor.handleSize / 2)
    }
    var textBackdropStyle:ScreenshotEditorTextStyle? {
        let style=isPlacementPreview && textStyle == .plain ? ScreenshotEditorTextStyle.background:textStyle
        return style != .plain || (text.isEmpty && !isEditingPreview) ? style : nil
    }
    var textBackdropFrame:CGRect? {
        guard let style=textBackdropStyle else{return nil}
        let inset=style == .background ? 0:Design.AnnotationEditor.textBorderInset
        return textDecorationFrame.insetBy(dx:inset,dy:inset)
    }
    var textAttachment: CGPoint {
        let frame = textBackdropFrame ?? textDecorationFrame
        return CGPoint(x: (markerAnchor?.x ?? frame.minX) < frame.midX ? frame.minX : frame.maxX, y: frame.midY)
    }
    mutating func layoutText(_ value: String) {
        text = value
        let font = Design.ScreenshotEditor.font(size: width)
        var boxWidth: CGFloat
        if textWidthIsManual, let textBoxWidth {
            boxWidth = textBoxWidth
        } else {
            let natural = ScreenshotEditorGeometry.textSize(value, font: font)
            let emptyWidth = (max(Design.AnnotationEditor.minimumHeight, natural.height) + Design.AnnotationEditor.inset*2) * Design.AnnotationEditor.emptyAspectRatio - Design.AnnotationEditor.inset*2
            boxWidth = min(max(Design.AnnotationEditor.minimumWidth, value.isEmpty ? emptyWidth : ceil(natural.width) + Design.AnnotationEditor.textMeasurementPadding), max(Design.AnnotationEditor.minimumWidth, textMaximumWidth))
        }
        if !value.isEmpty {
            let widest = value.filter { !$0.isNewline }.map { ScreenshotEditorGeometry.textSize(String($0), font: font).width }.max() ?? 0
            boxWidth = max(boxWidth, widest + Design.AnnotationEditor.textMeasurementPadding)
        }
        textBoxWidth = boxWidth
        let size = ScreenshotEditorGeometry.textSize(value, font: font, wrappingWidth: boxWidth)
        let top = textTopY ?? (start.y + max(Design.AnnotationEditor.minimumHeight, size.height))
        textTopY = top
        start.y = top - max(Design.AnnotationEditor.minimumHeight, ceil(size.height))
        end = CGPoint(x: start.x + boxWidth, y: top)
        if !textWidthIsManual, let bounds = textLayoutBounds {
            let frame = textEditorFrame
            let dx = max(bounds.minX - frame.minX, min(0, bounds.maxX - frame.maxX))
            let dy = max(bounds.minY - frame.minY, min(0, bounds.maxY - frame.maxY))
            if frame.width <= bounds.width, frame.height <= bounds.height {
                translateText(to: CGPoint(x: start.x + dx, y: start.y + dy))
            }
        }
    }
    mutating func translateText(to point: CGPoint) {
        let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
        start = point; end.x += delta.x; end.y += delta.y
        if let top = textTopY { textTopY = top + delta.y }
    }
    mutating func translate(_ delta: CGPoint) {
        if let top = textTopY { textTopY = top + delta.y }
        if let p = markerAnchor { markerAnchor = CGPoint(x: p.x + delta.x, y: p.y + delta.y) }
        start.x += delta.x; start.y += delta.y; end.x += delta.x; end.y += delta.y
        points = points.map { CGPoint(x: $0.x+delta.x, y: $0.y+delta.y) }
        if let p = control1 { control1 = CGPoint(x:p.x+delta.x,y:p.y+delta.y) }
        if let p = control2 { control2 = CGPoint(x:p.x+delta.x,y:p.y+delta.y) }
    }
}

/// Maintains edit history across versions of the same identity; layers stay in creation order without raising on preview/edit. undo excludes the history tail, and new edits truncate redo.
struct ScreenshotEditorDocument {
    private var operations: [[ScreenshotEditorStroke]] = []
    var history: [ScreenshotEditorStroke] { operations.flatMap { $0 } }
    private var appliedOperations: ArraySlice<[ScreenshotEditorStroke]> { operations.dropLast(undone) }
    private(set) var undone = 0
    var preview: ScreenshotEditorStroke?
    private(set) var isGrouping = false
    private var pending: ScreenshotEditorStroke?
    var visible: [ScreenshotEditorStroke] {
        var order: [UUID] = []
        var latest: [UUID: ScreenshotEditorStroke] = [:]
        for stroke in appliedOperations.joined() {
            if latest[stroke.id] == nil { order.append(stroke.id) }
            latest[stroke.id] = stroke
        }
        if let preview {
            if latest[preview.id] == nil { order.append(preview.id) }
            latest[preview.id] = preview
        }
        return order.compactMap { latest[$0] }.filter{!$0.isDeleted}
    }
    mutating func beginOperation() {
        guard !isGrouping else { return }
        isGrouping = true; pending = nil
    }
    mutating func endOperation() {
        guard isGrouping else { return }
        let final = pending
        isGrouping = false; pending = nil
        if let final { commit(final) }
    }
    mutating func commit(_ stroke: ScreenshotEditorStroke) {
        if isGrouping { pending = stroke; preview = stroke; return }
        preview = nil
        // Ignore no-op edits (reverting to original, selection-only, or open-then-close) without discarding the redo stack.
        if latestStroke(stroke.id) == stroke { return }
        commitBatch([stroke])
    }
    mutating func commitBatch(_ strokes: [ScreenshotEditorStroke]) {
        guard !strokes.isEmpty else { return }
        endOperation()
        operations.removeLast(undone)
        undone = 0
        operations.append(strokes)
    }
    mutating func delete(_ id:UUID) {
        guard var stroke=visible.first(where:{$0.id==id}) else{return}
        stroke.isDeleted=true;commit(stroke)
    }
    mutating func rebase(by delta: CGPoint) {
        for operation in operations.indices {
            for stroke in operations[operation].indices { operations[operation][stroke].translate(delta) }
        }
        preview?.translate(delta)
        pending?.translate(delta)
    }
    mutating func undo() { endOperation(); preview = nil; undone = min(operations.count,undone+1) }
    mutating func redo() { endOperation(); preview = nil; undone = max(0,undone-1) }
    private func latestStroke(_ id: UUID) -> ScreenshotEditorStroke? {
        for operation in appliedOperations.reversed() {
            if let stroke = operation.last(where: { $0.id == id }) { return stroke }
        }
        return nil
    }

    private var hasPendingChange: Bool {
        guard let pending else { return false }
        return latestStroke(pending.id) != pending
    }
    var canUndo: Bool { undone < operations.count || hasPendingChange }
    var canRedo: Bool { undone > 0 && !hasPendingChange }
}

enum ScreenshotEditorGeometry {
    /// Scales and rotates the seven-point solid straight-arrow contour between start and end points.
    static func arrowVertices(start: CGPoint, end: CGPoint, width: CGFloat) -> [CGPoint] {
        let length = hypot(end.x-start.x,end.y-start.y)
        let scale = length == 0 ? 1/CGFloat(30) : length/30
        let q = (3*width+2)/scale
        let local: [CGPoint] = [.init(x:0,y:0.05),.init(x:30-q,y:0.4*q),.init(x:30-1.1*q,y:0.8*q),.init(x:30,y:0),.init(x:30-1.1*q,y:-0.8*q),.init(x:30-q,y:-0.4*q),.init(x:0,y:-0.05)]
        let angle = atan2(end.y-start.y,end.x-start.x)
        return local.map { point in
            CGPoint(x:start.x + scale*(point.x*cos(angle)-point.y*sin(angle)), y:start.y + scale*(point.x*sin(angle)+point.y*cos(angle)))
        }
    }
    /// Outlines a straight arrow with an even shaft and a filled triangular head whose slightly rounded tip points at `end`.
    static func filledHeadArrow(start: CGPoint, end: CGPoint, width: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 0 else { return path }
        // Scale short arrows down as a whole so the head never extends past the start.
        let width = min(width, length / 4)
        let half = width / 2, headHalf = width * 1.75, neck = length - width * 3
        let ux = (end.x - start.x) / length, uy = (end.y - start.y) / length
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: start.x + ux * x - uy * y, y: start.y + uy * x + ux * y)
        }
        let tailRadius = width / 4, headRadius = width / 8
        path.move(to: point(width / 2, half))
        path.line(to: point(neck, half))
        path.appendArc(from: point(neck, headHalf), to: point(length, 0), radius: headRadius)
        path.appendArc(from: point(length, 0), to: point(neck, -headHalf), radius: headRadius)
        path.appendArc(from: point(neck, -headHalf), to: point(neck, -half), radius: headRadius)
        path.line(to: point(neck, -half))
        path.appendArc(from: point(0, -half), to: point(0, half), radius: tailRadius)
        path.appendArc(from: point(0, half), to: point(width / 2, half), radius: tailRadius)
        path.close()
        return path
    }
    /// Extends the curved arrow along its terminal tangent by `2 * (width + 3)`.
    static func curveHead(end: CGPoint, control2: CGPoint, width: CGFloat) -> [CGPoint] {
        let dx = end.x-control2.x, dy = end.y-control2.y, length = hypot(dx,dy), a = width+3
        guard length != 0 else { return [] }
        let nx = -dy/length, ny = dx/length
        return [.init(x:end.x+a*nx,y:end.y+a*ny),.init(x:end.x-a*nx,y:end.y-a*ny),.init(x:end.x+2*a*dx/length,y:end.y+2*a*dy/length)]
    }
    /// The last 10 precomputed entries use blur radius 1.5*k-1.5 (k=1...10); the first 10 use pixelation levels 1...10.
    static func filterRadius(level:Int)->CGFloat {CGFloat(level)*1.5-1.5}
    static func path(_ stroke: ScreenshotEditorStroke) -> NSBezierPath {
        let path = NSBezierPath()
        switch stroke.tool {
        case .rectangle: return stroke.rounded ? NSBezierPath(roundedRect:stroke.rect,xRadius:stroke.cornerRadius,yRadius:stroke.cornerRadius) : NSBezierPath(rect:stroke.rect)
        case .ellipse: return NSBezierPath(ovalIn:stroke.rect)
        case .arrow where !stroke.curved && stroke.arrowStyle == .solid:
            let vertices = arrowVertices(start:stroke.start,end:stroke.end,width:stroke.width)
            if let first = vertices.first { path.move(to:first); vertices.dropFirst().forEach(path.line); path.close() }
        case .arrow where !stroke.curved && stroke.arrowStyle == .filledHead:
            return filledHeadArrow(start: stroke.start, end: stroke.end, width: stroke.width)
        case .arrow where stroke.curved:
            path.move(to:stroke.start)
            path.curve(to:stroke.end, controlPoint1:stroke.control1 ?? stroke.start, controlPoint2:stroke.control2 ?? stroke.end)
        case .pencil where stroke.pencilMode == .highlighter:
            let rect = CGRect(x: min(stroke.start.x, stroke.end.x), y: stroke.start.y - stroke.width / 2,
                              width: abs(stroke.end.x - stroke.start.x), height: stroke.width)
            return NSBezierPath(roundedRect: rect, xRadius: Design.ScreenshotEditor.highlighterRadius, yRadius: Design.ScreenshotEditor.highlighterRadius)
        case .pencil:
            path.move(to:stroke.start); stroke.points.forEach(path.line)
        case .arrow: path.move(to: stroke.start); path.line(to: stroke.end)
        default: path.move(to:stroke.start); path.line(to:stroke.end)
        }
        return path
    }
    static func arrowHead(_ stroke: ScreenshotEditorStroke) -> NSBezierPath {
        let direction = stroke.curved ? stroke.control2 ?? stroke.start : stroke.start
        let angle = atan2(stroke.end.y - direction.y, stroke.end.x - direction.x)
        let length = min(hypot(stroke.end.x - stroke.start.x, stroke.end.y - stroke.start.y), stroke.width * 3)
        let halfWidth = length / 2
        let center = CGPoint(x: stroke.end.x - cos(angle) * length, y: stroke.end.y - sin(angle) * length)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: center.x - sin(angle) * halfWidth, y: center.y + cos(angle) * halfWidth))
        path.line(to: stroke.end)
        path.line(to: CGPoint(x: center.x + sin(angle) * halfWidth, y: center.y - cos(angle) * halfWidth))
        return path
    }
    /// When attaching a badge to a positioned text box, prefer left/right then top/bottom while keeping the full badge inside the selection.
    static func markerAnchor(frame: CGRect, bounds: CGRect, radius: CGFloat) -> CGPoint? {
        let safe = bounds.insetBy(dx: radius, dy: radius)
        guard !safe.isEmpty else { return nil }
        let gap = radius + Design.ScreenshotEditor.annotationMarkerGap
        let x = min(max(frame.midX, safe.minX), safe.maxX)
        let y = min(max(frame.midY, safe.minY), safe.maxY)
        return [CGPoint(x: frame.minX - gap, y: y), CGPoint(x: frame.maxX + gap, y: y),
                CGPoint(x: x, y: frame.maxY + gap), CGPoint(x: x, y: frame.minY - gap)].first { safe.contains($0) }
    }
    /// Measures line layout and glyph bounds with TextKit using zero line-fragment padding.
    static func textSize(_ text: String, font: NSFont, wrappingWidth: CGFloat? = nil) -> NSSize {
        let storage = NSTextStorage(string:text.isEmpty ? " " : text,attributes:[.font:font])
        storage.fixFontAttribute(in:NSRange(location:0,length:storage.length))
        let manager = NSLayoutManager(), container = NSTextContainer(containerSize:NSSize(width:wrappingWidth ?? CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0; manager.addTextContainer(container); storage.addLayoutManager(manager)
        manager.ensureLayout(for:container)
        let range = manager.glyphRange(for: container)
        let used = manager.usedRect(for: container)
        let ink = manager.boundingRect(forGlyphRange: range, in: container)
        return CGSize(width: ceil(max(used.maxX, ink.maxX)), height: ceil(max(used.maxY, ink.maxY)))
    }
    /// Evaluates a cubic Bézier curve at parameter `t`.
    static func curvePoint(start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint, t: CGFloat) -> CGPoint {
        let u = 1 - t, tt = t * t, uu = u * u
        let a = u * uu, b = 3 * uu * t, c = 3 * u * tt, d = tt * t
        return CGPoint(x: ((start.x * a + control1.x * b) + control2.x * c) + end.x * d,
                       y: ((start.y * a + control1.y * b) + control2.y * c) + end.y * d)
    }
    /// Tests whether the segment intersects any of the four edges of the pointer hit-test box.
    static func segmentCrossesPointerBox(_ a: CGPoint, _ b: CGPoint, center: CGPoint, radius: CGFloat) -> Bool {
        let radius = CGFloat(Float(radius))
        let x1 = center.x - radius, x2 = center.x + radius, y1 = center.y - radius, y2 = center.y + radius
        let dx = b.x - a.x, dy = b.y - a.y
        for y in [y2, y1] {
            let x = a.x + dx * (y - a.y) / dy
            if x >= x1 && x <= x2 && y >= min(a.y, b.y) && y <= max(a.y, b.y) { return true }
        }
        for x in [x1, x2] {
            let y = a.y + dy * (x - a.x) / dx
            if y >= y1 && y <= y2 && x >= min(a.x, b.x) && x <= max(a.x, b.x) { return true }
        }
        return false
    }
    /// Determines whether a point lies inside a triangle (inclusive of edges) via cross products of its three directed edges.
    static func triangleContains(_ point: CGPoint, _ vertices: [CGPoint]) -> Bool {
        guard vertices.count == 3 else { return false }
        let a = vertices[0], b = vertices[1], c = vertices[2]
        let values = [(point.x - c.x) * (a.y - c.y) - (a.x - c.x) * (point.y - c.y),
                      (point.x - a.x) * (b.y - a.y) - (point.y - a.y) * (b.x - a.x),
                      (point.x - b.x) * (c.y - b.y) - (point.y - b.y) * (c.x - b.x)]
        return !(values.contains { $0 < 0 } && values.contains { $0 > 0 })
    }
    static func hit(_ point: CGPoint, stroke: ScreenshotEditorStroke) -> Bool {
        let tolerance = CGFloat(max(5, (Int(stroke.width) + 1) / 2))
        switch stroke.tool {
        case .arrow where stroke.curved:
            let radius = CGFloat(max(3, Int(stroke.width)) / 2)
            var previous = stroke.start
            for index in 0..<100 {
                let sample = curvePoint(start: stroke.start, control1: stroke.control1 ?? stroke.start,
                                        control2: stroke.control2 ?? stroke.end, end: stroke.end, t: CGFloat(index) / 100)
                if segmentCrossesPointerBox(previous, sample, center: point, radius: radius) { return true }
                previous = sample
            }
            return triangleContains(point, curveHead(end: stroke.end, control2: stroke.control2 ?? stroke.start, width: CGFloat(max(3, Int(stroke.width)))))
        case .line:
            return segmentCrossesPointerBox(stroke.start, stroke.end, center: point, radius: CGFloat(max(3, Int(stroke.width) / 2)))
        case .pencil where stroke.pencilMode == .highlighter:
            return path(stroke).contains(point)
        case .arrow where stroke.arrowStyle == .openHead:
            return segmentCrossesPointerBox(stroke.start, stroke.end, center: point, radius: max(3, stroke.width / 2)) || arrowHead(stroke).contains(point)
        case .pencil:
            let radius = CGFloat(max(4, (Int(stroke.width) + 1) / 2))
            let points = [stroke.start] + stroke.points
            return zip(points, points.dropFirst()).contains { segmentCrossesPointerBox($0, $1, center: point, radius: radius) }
        case .text:
            return stroke.hitsMarker(point) || stroke.hitsTextBorder(point)
        case .mosaic, .highlight: return stroke.rect.insetBy(dx:-tolerance,dy:-tolerance).contains(point)
        case .ellipse:
            let r=stroke.rect,rx=r.width/2,ry=r.height/2,dx=point.x-r.midX,dy=point.y-r.midY
            guard rx>0,ry>0 else{return false}
            let innerX=rx-tolerance,innerY=ry-tolerance
            let outer=dx*dx/((rx+tolerance)*(rx+tolerance))+dy*dy/((ry+tolerance)*(ry+tolerance))
            if stroke.filled{return dx*dx/(rx*rx)+dy*dy/(ry*ry)<1}
            let inner=innerX>0 && innerY>0 ? dx*dx/(innerX*innerX)+dy*dy/(innerY*innerY) : .infinity
            return outer<=1 && inner>=1
        case .rectangle:
            return stroke.rect.insetBy(dx:-tolerance,dy:-tolerance).contains(point) && (stroke.filled || !stroke.rect.insetBy(dx:tolerance,dy:tolerance).contains(point))
        default:
            let points = stroke.tool == .pencil ? [stroke.start]+stroke.points : [stroke.start,stroke.end]
            return zip(points,points.dropFirst()).contains { a,b in
                let dx=b.x-a.x,dy=b.y-a.y,l2=dx*dx+dy*dy
                let t=l2==0 ? 0 : max(0,min(1,((point.x-a.x)*dx+(point.y-a.y)*dy)/l2))
                return hypot(point.x-a.x-t*dx,point.y-a.y-t*dy)<=tolerance
            } || path(stroke).contains(point)
        }
    }
}

/// Generates a downscaled effect backing image from logical size and pixel scale, then maps it back to the annotation canvas.
@MainActor final class ScreenshotEditorEffects {
    let base:NSImage
    private var cached:[Int:NSImage]=[:]
    private lazy var reduced:CGImage? = {
        var rect=NSRect(origin:.zero,size:base.size)
        let bands = base.screenshotBands
        let image: CGImage?
        if let bands {
            image = bands.width * bands.height <= 1_048_576 ? bands.bitmap(rows: 0..<bands.height)?.makeImage() : nil
        } else { image = base.cgImage(forProposedRect: &rect, context: nil, hints: nil) }
        guard let pixelWidth = bands?.width ?? image?.width else { return nil }
        let space = ScreenshotColorSpace.output(for: bands?.colorSpace ?? image?.colorSpace)
        let backingScale=CGFloat(pixelWidth)/base.size.width
        let factor=CGFloat(Float(1/backingScale)*0.5)
        let width=max(1,Int(base.size.width*factor)),height=max(1,Int(base.size.height*factor))
        guard let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo: .init(alpha: .premultipliedFirst, byteOrder: .order32Little)) else{return nil}
        let destination = CGRect(x: 0, y: 0, width: base.size.width * factor, height: base.size.height * factor)
        if let image { context.draw(image, in: destination) }
        else if let bands { bands.drawResampled(in: context, to: destination) }
        return context.makeImage()
    }()
    init(base:NSImage){self.base=base}
    func canRenderMosaics(_ strokes: [ScreenshotEditorStroke]) -> Bool {
        strokes.allSatisfy { stroke in
            stroke.tool != .mosaic || image(level: Int(stroke.width), blurred: stroke.blurred) != nil
        }
    }

    func image(level:Int,blurred:Bool)->NSImage? {
        let level=max(1,min(10,level)),key=level+(blurred ? 10 : 0)
        if let image=cached[key]{return image}
        guard let reduced else{return nil}
        let input = CIImage(cgImage: reduced)
        var output=input
        if blurred,level>1 {
            guard let clamp=CIFilter(name:"CIAffineClamp"),let blur=CIFilter(name:"CIGaussianBlur") else{return nil}
            clamp.setValue(input,forKey:kCIInputImageKey)
            var transform=CGAffineTransform.identity
            clamp.setValue(NSValue(bytes:&transform,objCType:"{CGAffineTransform=dddddd}"),forKey:kCIInputTransformKey)
            blur.setValue(clamp.outputImage,forKey:kCIInputImageKey)
            blur.setValue(Float(ScreenshotEditorGeometry.filterRadius(level:level)),forKey:kCIInputRadiusKey)
            guard let image=blur.outputImage else{return nil};output=image
        } else if !blurred {
            guard let pixelate=CIFilter(name:"CIPixellate") else{return nil}
            pixelate.setValue(input,forKey:kCIInputImageKey);pixelate.setValue(level,forKey:kCIInputScaleKey)
            guard let image=pixelate.outputImage else{return nil};output=image
        }
        // Without an explicit space Core Image renders sRGB, which would shift a wide-gamut mosaic against its surroundings.
        let space = reduced.colorSpace ?? ScreenshotColorSpace.sRGB
        guard let cg=CIContext(options:nil).createCGImage(output,from:input.extent,format:.RGBA8,colorSpace:space) else{return nil}
        let image=NSImage(cgImage:cg,size:base.size);cached[key]=image;return image
    }
}

@MainActor enum ScreenshotEditorRenderer {
    static func draw(_ strokes: [ScreenshotEditorStroke], range: Range<Int>? = nil, base: NSImage,
                     effects: ScreenshotEditorEffects, effectOrigin: CGPoint) {
        let spotlights = strokes.filter { $0.tool == .highlight && !$0.rect.isEmpty }
        let lastSpotlightID = spotlights.last?.id
        for stroke in strokes[range ?? strokes.indices] {
            if stroke.tool == .highlight {
                if stroke.id == lastSpotlightID { drawFocus(spotlights, size: base.size) }
            } else {
                draw(stroke, effects: effects, effectOrigin: effectOrigin)
            }
        }
    }

    private static func draw(_ stroke: ScreenshotEditorStroke, effects: ScreenshotEditorEffects, effectOrigin: CGPoint) {
        stroke.color.withAlphaComponent(stroke.tool == .line || stroke.tool == .arrow ? 1 : stroke.opacity).set()
        let path = ScreenshotEditorGeometry.path(stroke)
        path.lineWidth = stroke.width; path.lineCapStyle = .round; path.lineJoinStyle = .round
        if stroke.dashed { path.setLineDash([stroke.width * 2, stroke.width * 2], count: 2, phase: 0) }
        switch stroke.tool {
        case .text:
            ScreenshotAnnotationRendering.drawMarker(stroke)
            if !stroke.isEditingPreview { ScreenshotEditorTextRendering.draw(stroke) }
        case .mosaic:
            guard let image = effects.image(level:Int(stroke.width),blurred:stroke.blurred) else{return}
            image.draw(in: stroke.rect, from: stroke.rect.offsetBy(dx: effectOrigin.x, dy: effectOrigin.y), operation: .sourceOver, fraction: 1)
        case .pencil where stroke.pencilMode == .highlighter:
            stroke.color.withAlphaComponent(stroke.opacity).setFill(); path.fill()
        case .arrow where stroke.arrowStyle == .openHead:
            stroke.color.withAlphaComponent(1).set()
            path.stroke()
            let head = ScreenshotEditorGeometry.arrowHead(stroke)
            head.lineWidth = stroke.width; head.lineCapStyle = .round; head.lineJoinStyle = .round
            head.stroke()
        case .arrow where stroke.curved:
            stroke.color.withAlphaComponent(1).set(); path.stroke(); let points=ScreenshotEditorGeometry.curveHead(end:stroke.end,control2:stroke.control2 ?? stroke.start,width:stroke.width)
            if let first=points.first { let head=NSBezierPath();head.move(to:first);points.dropFirst().forEach(head.line);head.close();head.fill() }
        case .arrow: stroke.color.withAlphaComponent(1).set(); path.fill()
        case .rectangle,.ellipse:
            switch stroke.shapeMode {
            case .outline: path.stroke()
            case .fill:
                path.fill()
                stroke.color.withAlphaComponent(1).setStroke()
                path.stroke()
            case .solid:
                stroke.color.withAlphaComponent(1).setFill()
                path.fill()
            }
        default: path.stroke()
        }
    }
    /// Draw the shared mask at the last spotlight's place in the annotation stack.
    private static func drawFocus(_ spotlights: [ScreenshotEditorStroke], size: NSSize) {
        guard let last = spotlights.last, let context = NSGraphicsContext.current?.cgContext else { return }
        let bounds = CGRect(origin: .zero, size: size)
        var holes = spotlightPath(spotlights[0])
        for spotlight in spotlights.dropFirst() {
            holes = holes.union(spotlightPath(spotlight))
        }
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addPath(holes)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        context.setFillColor(Design.ScreenshotEditor.highlightFill.withAlphaComponent(last.opacity).cgColor)
        context.addPath(mask)
        context.drawPath(using: .eoFill)
    }

    static func spotlightPath(_ stroke: ScreenshotEditorStroke) -> CGPath {
        if stroke.focusIsEllipse { return CGPath(ellipseIn: stroke.rect, transform: nil) }
        // Clamp both corners to the short side so a thin spotlight keeps circular corners.
        let radius = min(max(0, stroke.cornerRadius), min(stroke.rect.width, stroke.rect.height) / 2)
        return RoundedRectPath.make(stroke.rect, cornerRadius: radius)
    }

    static func bandImage(base: NSImage, strokes: [ScreenshotEditorStroke], effects: ScreenshotEditorEffects,
                          effectOrigin: CGPoint, cornerRadiusPixels: CGFloat, forceBands: Bool = false) -> NSImage? {
        guard let source = ScreenshotBandImage.rasterSource(base, minimumPixels: forceBands ? 0 : 12_000_000) else { return nil }
        let scale = CGSize(width: CGFloat(source.width) / source.size.width, height: CGFloat(source.height) / source.size.height)
        let bounds = CGRect(origin: .zero, size: source.size)
        let radius = min(max(0, cornerRadiusPixels), (CGFloat(min(source.width, source.height)) / 2).rounded(.down))
        // Built once from the same curves the flat renderer clips with, then applied as Core Graphics state.
        let clip = radius > 0 ? NSBezierPath(roundedRect: bounds, xRadius: radius / scale.width, yRadius: radius / scale.height).cgPath : nil
        let drawSource = { (context: CGContext) in
            context.scaleBy(x: scale.width, y: scale.height)
            if let clip { context.addPath(clip); context.clip() }
            source.draw(in: context, rect: bounds)
        }
        guard !strokes.isEmpty else {
            // Touches only the source and Core Graphics, so it inherits the source's thread safety.
            return ScreenshotBandImage(width: source.width, height: source.height, size: source.size,
                                       colorSpace: source.colorSpace, isOpaque: source.isOpaque && clip == nil,
                                       rendersOffMainActor: source.rendersOffMainActor) { context in
                context.saveGState()
                defer { context.restoreGState() }
                drawSource(context)
            }.makeImage()
        }
        return ScreenshotBandImage(width: source.width, height: source.height, size: source.size, colorSpace: source.colorSpace,
                                   drawMargin: 128, isOpaque: source.isOpaque && clip == nil) { context in
            context.saveGState()
            defer { context.restoreGState() }
            drawSource(context)
            draw(strokes, base: base, effects: effects, effectOrigin: effectOrigin)
        }.makeImage()
    }

    static func image(base:NSImage,strokes:[ScreenshotEditorStroke],effects:ScreenshotEditorEffects? = nil,effectOrigin:CGPoint = .zero,cornerRadiusPixels: CGFloat = 0,
                      archiveValidation: ((Bool) -> Void)? = nil) -> NSImage {
        var proposed=NSRect(origin:.zero,size:base.size)
        let source=base.cgImage(forProposedRect:&proposed,context:nil,hints:nil)
        let pixelWidth=source?.width ?? Int(base.size.width),pixelHeight=source?.height ?? Int(base.size.height)
        // Render in the capture's own color space so exported pixels keep the display's values and profile.
        guard let canvas=CGContext(data:nil,width:pixelWidth,height:pixelHeight,bitsPerComponent:8,bytesPerRow:0,
                                   space:ScreenshotColorSpace.output(for:source),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            archiveValidation?(false)
            return base
        }
        let context=NSGraphicsContext(cgContext:canvas,flipped:false)
        NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.cgContext.scaleBy(x:CGFloat(pixelWidth)/base.size.width,y:CGFloat(pixelHeight)/base.size.height)
        let radius = min(max(0, cornerRadiusPixels), (CGFloat(min(pixelWidth, pixelHeight)) / 2).rounded(.down))
        if radius > 0 {
            NSBezierPath(roundedRect: CGRect(origin: .zero, size: base.size), xRadius: radius * base.size.width / CGFloat(pixelWidth), yRadius: radius * base.size.height / CGFloat(pixelHeight)).addClip()
        }
        base.draw(at:.zero,from:.zero,operation:.copy,fraction:1)
        let effects = effects ?? ScreenshotEditorEffects(base: base)
        archiveValidation?(effects.canRenderMosaics(strokes))
        draw(strokes, base: base, effects: effects, effectOrigin: effectOrigin)
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered=canvas.makeImage() else { return base }
        let bitmap=NSBitmapImageRep(cgImage:rendered);bitmap.size=base.size
        let output=NSImage(size:base.size);output.addRepresentation(bitmap);return output
    }
}
