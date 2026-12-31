import AppKit
import XCTest
@testable import Seven

@MainActor final class ScreenshotEditorTests:XCTestCase {
    private func stroke(_ tool:ScreenshotEditorTool = .rectangle,id:UUID = UUID(),end:CGPoint = CGPoint(x:50,y:50))->ScreenshotEditorStroke {
        ScreenshotEditorStroke(id:id,tool:tool,start:.zero,end:end,color:ThemePalette.system.accent,width:4,opacity:1)
    }
    func testHollowEllipseDoesNotSelectItsInterior(){
        let ellipse=stroke(.ellipse)
        XCTAssertFalse(ScreenshotEditorGeometry.hit(CGPoint(x:25,y:25),stroke:ellipse))
        XCTAssertTrue(ScreenshotEditorGeometry.hit(CGPoint(x:25,y:50),stroke:ellipse))
    }
    func testCurveHitSamplesActualBezierRatherThanEndpointChord() {
        var curve = stroke(.arrow, end: CGPoint(x: 100, y: 0))
        curve.curved = true; curve.control1 = CGPoint(x: 0, y: 100); curve.control2 = CGPoint(x: 100, y: 100)
        XCTAssertEqual(ScreenshotEditorGeometry.curvePoint(start: curve.start, control1: CGPoint(x: 0, y: 100), control2: CGPoint(x: 100, y: 100), end: curve.end, t: 0.5), CGPoint(x: 50, y: 75))
        XCTAssertTrue(ScreenshotEditorGeometry.hit(CGPoint(x: 50, y: 75), stroke: curve))
        XCTAssertFalse(ScreenshotEditorGeometry.hit(CGPoint(x: 50, y: 0), stroke: curve))
    }
    func testFilledHeadArrowStaysBetweenItsEndpointsAndIsSelectable() {
        for length in [CGFloat(3), 12, 200] {
            var arrow = stroke(.arrow, end: CGPoint(x: length, y: 0))
            arrow.arrowStyle = .filledHead; arrow.width = 10
            let bounds = ScreenshotEditorGeometry.path(arrow).bounds
            XCTAssertEqual(bounds.minX, 0, accuracy: 0.01)
            XCTAssertLessThanOrEqual(bounds.maxX, length + 0.01)
            XCTAssertEqual(bounds.maxX, length, accuracy: min(arrow.width, length / 4) / 4, "圆角只让箭尖略微缩回")
        }
        var arrow = stroke(.arrow, end: CGPoint(x: 200, y: 0))
        arrow.arrowStyle = .filledHead; arrow.width = 10
        XCTAssertTrue(ScreenshotEditorGeometry.hit(CGPoint(x: 100, y: 0), stroke: arrow))
        XCTAssertTrue(ScreenshotEditorGeometry.hit(CGPoint(x: 173, y: 14.5), stroke: arrow), "实心三角头的边角也能选中，此处在开放箭头头部之外")
        XCTAssertFalse(ScreenshotEditorGeometry.hit(CGPoint(x: 100, y: 13), stroke: arrow))
    }
    func testFilledHeadArrowExportsAnEvenShaftAndMatchesTheSolidStyleWhenCurved() throws {
        let base = NSImage(size: CGSize(width: 240, height: 120), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        var arrow = ScreenshotEditorStroke(id: UUID(), tool: .arrow, start: CGPoint(x: 20, y: 60), end: CGPoint(x: 210, y: 60), color: .red, width: 10, opacity: 1)
        arrow.arrowStyle = .filledHead
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(ScreenshotEditorRenderer.image(base: base, strokes: [arrow]).tiffRepresentation)))
        func isPainted(_ x: Int, _ y: Int) throws -> Bool {
            let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * x / 240, y: bitmap.pixelsHigh * y / 120)?.usingColorSpace(.deviceRGB))
            return color.greenComponent < 0.5
        }
        XCTAssertTrue(try isPainted(40, 60)); XCTAssertTrue(try isPainted(160, 60))
        for x in [40, 160] { for y in [52, 68] { XCTAssertFalse(try isPainted(x, y), "杆身不能比设定的线宽更粗") } }
        for y in [48, 72] { XCTAssertTrue(try isPainted(184, y), "三角头内部是实心的") }

        arrow.setCurved(true)
        let curved = try XCTUnwrap(ScreenshotEditorRenderer.image(base: base, strokes: [arrow]).tiffRepresentation)
        arrow.arrowStyle = .solid
        XCTAssertEqual(ScreenshotEditorRenderer.image(base: base, strokes: [arrow]).tiffRepresentation, curved)
    }
    func testSegmentHitUsesRecoveredPointerBoxEdges() {
        XCTAssertTrue(ScreenshotEditorGeometry.segmentCrossesPointerBox(.zero, CGPoint(x: 20, y: 0), center: CGPoint(x: 10, y: 0), radius: 3))
        XCTAssertFalse(ScreenshotEditorGeometry.segmentCrossesPointerBox(.zero, CGPoint(x: 20, y: 0), center: CGPoint(x: 10, y: 4), radius: 3))
        XCTAssertFalse(ScreenshotEditorGeometry.segmentCrossesPointerBox(CGPoint(x: 9, y: 0), CGPoint(x: 11, y: 0), center: CGPoint(x: 10, y: 0), radius: 3), "原四边相交算法不把完全在方框内的短线段当作边交点")
        XCTAssertTrue(ScreenshotEditorGeometry.triangleContains(CGPoint(x: 5, y: 0), [.zero, CGPoint(x: 10, y: 0), CGPoint(x: 5, y: 10)]))
        XCTAssertFalse(ScreenshotEditorGeometry.triangleContains(CGPoint(x: 20, y: 0), [.zero, CGPoint(x: 10, y: 0), CGPoint(x: 5, y: 10)]))
    }

    func testSelectionResizeRebasesAllHistoryVersionsWithoutMovingGlobalAnnotations() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let cg = try XCTUnwrap(rep.cgImage)
        let context = FrozenSelectionContext(screenFrame: CGRect(x: -200, y: 40, width: 400, height: 300), localSelection: CGRect(x: 50, y: 40, width: 100, height: 80), image: cg)
        let canvas = ScreenshotEditorCanvas(image: try XCTUnwrap(context.croppedImage(in: context.localSelection)))
        let first = stroke(end: CGPoint(x: 80, y: 50)); canvas.document.commit(first)
        var moved = first; moved.translate(CGPoint(x: 10, y: 5)); canvas.document.commit(moved)
        let overlay = ScreenshotEditorSelectionOverlay(context: context, canvas: canvas)
        overlay.replaceSelection(CGRect(x: 30, y: 20, width: 180, height: 150))
        XCTAssertEqual(overlay.globalSelection, CGRect(x: -170, y: 60, width: 180, height: 150))
        XCTAssertEqual(canvas.image.size, NSSize(width: 180, height: 150))
        XCTAssertEqual(canvas.document.visible.first?.start, CGPoint(x: 30, y: 25))
        canvas.document.undo()
        XCTAssertEqual(canvas.document.visible.first?.start, CGPoint(x: 20, y: 20), "撤销只恢复笔画自身移动，不受选区原点改变影响")
        XCTAssertEqual(canvas.document.visible.first.map { $0.start.x + overlay.selection.minX }, 50)
    }

    @MainActor func testSelectionHandleHoverUsesResizeCursorEvenWhenCanvasTracksMouseMoved() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let cg = try XCTUnwrap(rep.cgImage)
        let selection = CGRect(x: 50, y: 40, width: 140, height: 100)
        let context = FrozenSelectionContext(screenFrame: CGRect(x: 0, y: 0, width: 400, height: 300), localSelection: selection, image: cg)
        let canvas = ScreenshotEditorCanvas(image: try XCTUnwrap(context.croppedImage(in: selection)))
        let overlay = ScreenshotEditorSelectionOverlay(context: context, canvas: canvas)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = overlay

        func moveEvent(at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ))
        }

        // Inner half of right handle: both overlay and canvas tracking areas receive mouseMoved.
        let innerRightHandle = CGPoint(x: selection.maxX - 2, y: selection.midY)
        let innerEvent = try moveEvent(at: innerRightHandle)
        overlay.mouseMoved(with: innerEvent)
        canvas.mouseMoved(with: innerEvent)
        XCTAssertEqual(NSCursor.current, ScreenshotEditCursor.horizontal.cursor)

        // Outer half of right handle: still inside handle hit zone, outside selection.
        let outerRightHandle = CGPoint(x: selection.maxX + 3, y: selection.midY)
        let outerEvent = try moveEvent(at: outerRightHandle)
        canvas.mouseExited(with: outerEvent)
        overlay.mouseMoved(with: outerEvent)
        XCTAssertEqual(NSCursor.current, ScreenshotEditCursor.horizontal.cursor)

        // Top handle inner half.
        let topHandle = CGPoint(x: selection.midX, y: selection.maxY - 2)
        let topEvent = try moveEvent(at: topHandle)
        overlay.mouseMoved(with: topEvent)
        canvas.mouseMoved(with: topEvent)
        XCTAssertEqual(NSCursor.current, ScreenshotEditCursor.vertical.cursor)

        // Border away from the eight handles still shows openHand for moving the selection.
        let borderPoint = CGPoint(x: selection.midX + 30, y: selection.maxY - 1)
        let borderEvent = try moveEvent(at: borderPoint)
        overlay.mouseMoved(with: borderEvent)
        canvas.mouseMoved(with: borderEvent)
        XCTAssertEqual(NSCursor.current, .openHand)

        // While placing a dot/number annotation preview inside the selection, hovering keeps the arrow cursor.
        canvas.tool = .text
        canvas.marker = .dot
        let anchorPoint = CGPoint(x: selection.midX, y: selection.midY)
        let downEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: anchorPoint, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        canvas.mouseDown(with: downEvent)
        XCTAssertTrue(canvas.isPlacingAnnotation)
        let previewMove = try moveEvent(at: CGPoint(x: selection.midX + 10, y: selection.midY))
        overlay.mouseMoved(with: previewMove)
        canvas.mouseMoved(with: previewMove)
        XCTAssertEqual(NSCursor.current, .arrow)
    }

    func testRetinaExportKeepsPixelContentAtOriginalPositions() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: 20, height: 10)
        for y in 0..<20 { for x in 0..<40 { rep.setColor(y < 10 ? NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1) : NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), atX: x, y: y) } }
        XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: 10, y: 2)).redComponent, 1, accuracy: 0.01, "输入fixture必须先包含有效像素")
        let base = NSImage(size: rep.size); base.addRepresentation(rep)
        let output = ScreenshotEditorRenderer.image(base: base, strokes: [])
        let bitmap = try XCTUnwrap(output.representations.first as? NSBitmapImageRep)
        for y in [2, 8, 12, 18] {
            let actual = try XCTUnwrap(bitmap.colorAt(x: 10, y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(actual.redComponent, y < 10 ? 1 : 0, accuracy: 0.01)
            XCTAssertEqual(actual.blueComponent, y < 10 ? 0 : 1, accuracy: 0.01)
        }
    }

    func testRetinaExportPlacesFilledAnnotationAtLogicalCoordinates() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: 20, height: 10)
        for y in 0..<20 { for x in 0..<40 { rep.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
        let base = NSImage(size: rep.size); base.addRepresentation(rep)
        var annotation = stroke(end: CGPoint(x: 10, y: 5))
        annotation.start = CGPoint(x: 4, y: 2); annotation.filled = true
        annotation.color = NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1)
        let output = ScreenshotEditorRenderer.image(base: base, strokes: [annotation])
        let bitmap = try XCTUnwrap(output.representations.first as? NSBitmapImageRep)
        let inside = try XCTUnwrap(bitmap.colorAt(x: 12, y: 13))
        let outside = try XCTUnwrap(bitmap.colorAt(x: 2, y: 13))
        XCTAssertEqual(inside.greenComponent, 1, accuracy: 0.01)
        XCTAssertEqual(outside.redComponent, 1, accuracy: 0.01)
    }

    func testRestartingRecognitionScanDropsTheFadingScanImmediately() throws {
        let canvas = ScreenshotEditorCanvas(image: NSImage(size: NSSize(width: 300, height: 200)))
        let layer = try XCTUnwrap(canvas.layer)
        let baseline = layer.sublayers?.count ?? 0
        canvas.setImageTranslationScanning(true)
        canvas.setImageTranslationScanning(false)
        canvas.setImageTranslationScanning(true)
        XCTAssertEqual(layer.sublayers?.count ?? 0, baseline + 1)
    }

    func testReplacingTheImageDropsTheFadingRecognitionScan() throws {
        let canvas = ScreenshotEditorCanvas(image: NSImage(size: NSSize(width: 300, height: 200)))
        let layer = try XCTUnwrap(canvas.layer)
        let baseline = layer.sublayers?.count ?? 0
        canvas.setImageTranslationScanning(true)
        canvas.setImageTranslationScanning(false)
        canvas.replaceImage(NSImage(size: NSSize(width: 200, height: 120)), rebasing: .zero)
        XCTAssertEqual(layer.sublayers?.count ?? 0, baseline)
    }

    func testCommittedTextCanBeEditedAgainAndUndoRestoresItsPreviousContent() throws {
        let image = NSImage(size: NSSize(width: 300, height: 200))
        let canvas = ScreenshotEditorCanvas(image: image)
        var original = stroke(.text, end: CGPoint(x: 150, y: 70))
        original.start = CGPoint(x: 30, y: 30); original.width = 20; original.text = "原文"
        canvas.document.commit(original)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 50, y: 40), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
        canvas.mouseDown(with: event)
        let nativeEditor = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        XCTAssertEqual(nativeEditor.string, "原文")
        nativeEditor.string = "修改后"
        canvas.textDidChange(Notification(name: NSText.didChangeNotification))
        canvas.commitText()
        XCTAssertEqual(canvas.document.visible.count, 1)
        XCTAssertEqual(canvas.document.visible.first?.text, "修改后")
        XCTAssertEqual(canvas.document.visible.first?.id, original.id)
        canvas.document.undo()
        XCTAssertEqual(canvas.document.visible.first?.text, "原文")
    }

    func testShapeModesRetainOpaqueBorderAndEditAfterSwitchingTools() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let base = NSImage(cgImage: try XCTUnwrap(rep.cgImage), size: CGSize(width: 120, height: 100))
        var shape = stroke(.rectangle, end: CGPoint(x: 90, y: 80))
        shape.start = CGPoint(x: 20, y: 20); shape.width = 6
        shape.color = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1); shape.opacity = 0.25
        for mode in ScreenshotShapeMode.allCases {
            shape.shapeMode = mode
            let output = ScreenshotEditorRenderer.image(base: base, strokes: [shape])
            let raster = NSBitmapImageRep(cgImage: try XCTUnwrap(output.cgImage(forProposedRect: nil, context: nil, hints: nil)))
            let center = try XCTUnwrap(raster.colorAt(x: raster.pixelsWide / 2, y: raster.pixelsHigh / 2))
            XCTAssertEqual(center.alphaComponent, mode == .outline ? 0 : mode == .fill ? 0.25 : 1, accuracy: 0.02)
            if mode == .fill {
                let border = try XCTUnwrap(raster.colorAt(x: raster.pixelsWide * 20 / 120, y: raster.pixelsHigh / 2))
                XCTAssertEqual(border.alphaComponent, 1, accuracy: 0.02)
            }
        }
        shape.shapeMode = .fill
        let canvas = ScreenshotEditorCanvas(image: base)
        canvas.document.commit(shape); canvas.tool = .pencil; canvas.selected = nil
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        canvas.mouseDown(with: click)
        XCTAssertEqual(canvas.selected, shape.id); XCTAssertEqual(canvas.tool, .rectangle)
        XCTAssertTrue(canvas.fillHasBorder); XCTAssertEqual(canvas.opacity, 0.25)
        canvas.updateSelected { $0.cornerRadius = 20; $0.rounded = true; $0.shapeMode = .solid }
        XCTAssertEqual(canvas.document.visible.first?.shapeMode, .solid)
        canvas.document.undo(); XCTAssertEqual(canvas.document.visible.first?.shapeMode, .fill)
    }

    func testSpotlightKeepsDisjointAndOverlappingFramesBrightWithOneDimmingPass() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let white = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
        for y in 0..<200 { for x in 0..<300 { rep.setColor(white, atX: x, y: y) } }
        let base = NSImage(cgImage: try XCTUnwrap(rep.cgImage), size: CGSize(width: 300, height: 200))
        var rectangle = stroke(.highlight, end: CGPoint(x: 130, y: 130))
        rectangle.start = CGPoint(x: 30, y: 30); rectangle.cornerRadius = 20; rectangle.opacity = 0.4
        var ellipse = stroke(.highlight, end: CGPoint(x: 240, y: 140))
        ellipse.start = CGPoint(x: 100, y: 30); ellipse.focusIsEllipse = true; ellipse.opacity = 0.4
        func pixels(_ marks: [ScreenshotEditorStroke]) throws -> NSBitmapImageRep {
            let image = ScreenshotEditorRenderer.image(base: base, strokes: marks)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        }
        var disjoint = stroke(.highlight, end: CGPoint(x: 277, y: 165))
        disjoint.start = CGPoint(x: 246, y: 130); disjoint.opacity = 0.4
        let single = try pixels([rectangle]), multiple = try pixels([rectangle, ellipse, disjoint])
        func red(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(bitmap.colorAt(x: x, y: 200-y)?.usingColorSpace(.deviceRGB)).redComponent
        }
        let dim = try red(single, 280, 180)
        XCTAssertLessThan(dim, 0.95)
        XCTAssertEqual(try red(multiple, 280, 180), dim, accuracy: 0.01)
        for point in [(80, 80), (170, 85), (110, 85), (260, 150)] {
            XCTAssertEqual(try red(multiple, point.0, point.1), 1, accuracy: 0.01)
        }
        XCTAssertEqual(try red(multiple, 31, 31), dim, accuracy: 0.01, "Rounded corners outside the frame stay dim.")
        XCTAssertEqual(try red(multiple, 239, 139), dim, accuracy: 0.01, "Points outside the ellipse stay dim.")
    }

    func testBorderStyleExportsFrameWithSolidTextAndNoFill() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let base = NSImage(cgImage: try XCTUnwrap(rep.cgImage), size: CGSize(width: 400, height: 300))
        var mark = stroke(.text); mark.start = CGPoint(x: 100, y: 100); mark.width = 24
        mark.color = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
        mark.textStyle = .outline; mark.textWidthIsManual = true; mark.textBoxWidth = 180; mark.layoutText("HI")
        let attrs = ScreenshotEditorTextRendering.attributes(for: mark)
        XCTAssertNil(attrs[.strokeWidth]); XCTAssertNil(attrs[.strokeColor])
        let paragraph = try XCTUnwrap(attrs[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(paragraph.alignment, .left)
        let image = ScreenshotEditorRenderer.image(base: base, strokes: [mark])
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        let frame = mark.textDecorationFrame.insetBy(dx: Design.AnnotationEditor.textBorderInset, dy: Design.AnnotationEditor.textBorderInset)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: Int(frame.maxX), y: Int(300-frame.midY))).alphaComponent, 0.1)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: Int(mark.rect.maxX-10), y: Int(300-mark.rect.midY))).alphaComponent, 0, accuracy: 0.01)
    }

    func testFontChangesDoNotResizeAnnotationMarkerOrCropLargeGlyphs() throws {
        var mark = stroke(.text); mark.width = 18
        mark.marker = .number; mark.markerAnchor = CGPoint(x: 20, y: 100)
        mark.start = CGPoint(x: 80, y: 100); mark.layoutText("你好")
        let markerSize = mark.markerSize
        mark.width = 100; mark.layoutText("你好")
        XCTAssertEqual(mark.markerSize, markerSize)
        let measured = ScreenshotEditorGeometry.textSize("你好", font: Design.ScreenshotEditor.font(size: 100))
        XCTAssertGreaterThanOrEqual(mark.rect.width, measured.width)
        XCTAssertGreaterThanOrEqual(mark.rect.height, measured.height)
        mark.textWidthIsManual = true; mark.textBoxWidth = 24; mark.layoutText("你好")
        let character = ScreenshotEditorGeometry.textSize("你", font: Design.ScreenshotEditor.font(size: 100))
        XCTAssertGreaterThanOrEqual(mark.rect.width, character.width, "手动窄框也不能裁掉单个字形")
    }

    /// A thin spotlight keeps circular corners sized by its short side rather than stretching them along the long side.
    @MainActor func testThinSpotlightKeepsCircularCorners() {
        var focus = stroke(.highlight, end: CGPoint(x: 100, y: 10))
        focus.cornerRadius = 20
        let path = ScreenshotEditorRenderer.spotlightPath(focus)
        XCTAssertTrue(path.contains(CGPoint(x: 3, y: 1.5)))
        XCTAssertFalse(path.contains(CGPoint(x: 0.5, y: 0.5)))
    }
}

extension ScreenshotEditorTests {
    private func outputFixture() throws -> NSImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: CGSize(width: 100, height: 50))
    }

    func testSelectionClipsOverflowingAnnotationsInTheEditorAndExport() throws {
        let canvas = ScreenshotEditorCanvas(image: try outputFixture())
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 160, height: 90))
        parent.addSubview(canvas)
        let overflowingText = NSView(frame: CGRect(x: 90, y: 35, width: 40, height: 15))
        canvas.addSubview(overflowingText)
        XCTAssertEqual(overflowingText.visibleRect.maxX, 10)

        let annotation = ScreenshotEditorStroke(id: UUID(), tool: .rectangle, start: CGPoint(x: 90, y: -10),
            end: CGPoint(x: 120, y: 20), color: .blue, width: 3, opacity: 1, filled: true)
        canvas.document.commit(annotation)
        canvas.outputCornerRadius = 20
        let mask = try XCTUnwrap(canvas.layer?.mask as? CAShapeLayer)
        let path = try XCTUnwrap(mask.path)
        XCTAssertFalse(path.contains(CGPoint(x: 99, y: 1)))
        XCTAssertTrue(path.contains(CGPoint(x: 99, y: 12)))

        let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(canvas.renderedImage()))
        XCTAssertEqual(bitmap.pixelsWide, 200)
        XCTAssertEqual(bitmap.pixelsHigh, 100)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 198, y: 98)).alphaComponent, 0, accuracy: 0.01)
        let inside = try XCTUnwrap(bitmap.colorAt(x: 198, y: 76)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(inside.alphaComponent, 1, accuracy: 0.01)
        XCTAssertEqual(inside.blueComponent, 1, accuracy: 0.01)
        XCTAssertEqual(inside.redComponent, 0, accuracy: 0.01)
    }

    func testExportCutsAllLayersIntoTransparentRetinaCornersWithoutChangingSize() throws {
        let canvas = ScreenshotEditorCanvas(image: try outputFixture())
        let square = ScreenshotEditorStroke(id: UUID(), tool: .rectangle, start: .zero, end: CGPoint(x: 100, y: 50), color: .blue, width: 3, opacity: 1, filled: true)
        canvas.document.commit(square)
        canvas.outputCornerRadius = 20
        let result = canvas.renderedImage()
        XCTAssertEqual(result.size, CGSize(width: 100, height: 50))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(result.tiffRepresentation)))
        XCTAssertEqual(bitmap.pixelsWide, 200); XCTAssertEqual(bitmap.pixelsHigh, 100)
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 199, y: 0), CGPoint(x: 0, y: 99), CGPoint(x: 199, y: 99)] {
            XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: Int(point.x), y: Int(point.y))).alphaComponent, 0, accuracy: 0.01)
        }
        let middle = try XCTUnwrap(bitmap.colorAt(x: 100, y: 50)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(middle.alphaComponent, 0.99); XCTAssertGreaterThan(middle.blueComponent, 0.99)
        canvas.outputCornerRadius = 0
        let normal = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(canvas.renderedImage().tiffRepresentation)))
        XCTAssertGreaterThan(try XCTUnwrap(normal.colorAt(x: 0, y: 0)).alphaComponent, 0.99)
    }

    func testFocusCutoutNeverRestoresTheUnredactedBaseImage() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let light = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
        let dark = NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)
        for y in 0..<120 {
            for x in 0..<200 {
                let color = (x / 2 + y / 2).isMultiple(of: 2) ? light : dark
                bitmap.setColor(color, atX: x, y: y)
            }
        }
        let base = NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: CGSize(width: 200, height: 120))
        let focus = ScreenshotEditorStroke(id: UUID(), tool: .highlight, start: CGPoint(x: 100, y: 20), end: CGPoint(x: 190, y: 100), color: .black, width: 3, opacity: 0.6)
        func color(_ image: NSImage, at point: CGPoint) throws -> NSColor {
            let bitmap = try XCTUnwrap(ScreenshotSaving.bitmap(image))
            return try XCTUnwrap(bitmap.colorAt(x: Int(point.x), y: bitmap.pixelsHigh - 1 - Int(point.y))?
                .usingColorSpace(.deviceRGB))
        }
        for blurred in [false, true] {
            var cover = ScreenshotEditorStroke(id: UUID(), tool: .mosaic, start: .zero, end: CGPoint(x: 200, y: 120), color: .red, width: 10, opacity: 1)
            cover.blurred = blurred
            let filtered = ScreenshotEditorRenderer.image(base: base, strokes: [cover])
            let masked = [[focus, cover], [cover, focus]].map { ScreenshotEditorRenderer.image(base: base, strokes: $0) }
            var foundDifferentPixel = false
            for x in 120..<130 {
                let point = CGPoint(x: x, y: 60)
                let raw = try color(base, at: point), redacted = try color(filtered, at: point)
                if abs(raw.redComponent - redacted.redComponent) + abs(raw.blueComponent - redacted.blueComponent) > 0.1 {
                    foundDifferentPixel = true
                    for image in masked {
                        let visible = try color(image, at: point)
                        XCTAssertEqual(visible.redComponent, redacted.redComponent, accuracy: 0.01)
                        XCTAssertEqual(visible.greenComponent, redacted.greenComponent, accuracy: 0.01)
                        XCTAssertEqual(visible.blueComponent, redacted.blueComponent, accuracy: 0.01)
                    }
                    break
                }
            }
            XCTAssertTrue(foundDifferentPixel, "样例必须确实经过打码，才能验证聚焦没有恢复原图")
        }
    }

    func testExpandingToolbarKeepsBothPanelsReachable() throws {
        let toggle = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "1",
            charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
        let cases: [(screen: CGSize, selection: CGSize, outsideBefore: Bool, outsideAfter: Bool)] = [
            (CGSize(width: 720, height: 400), CGSize(width: 600, height: 144), true, true),
            (CGSize(width: 720, height: 260), CGSize(width: 600, height: 144), true, false),
            (CGSize(width: 960, height: 400), CGSize(width: 800, height: 144), true, true),
            (CGSize(width: 960, height: 400), CGSize(width: 800, height: 390), false, false)
        ]

        for fixture in cases {
            let screen = CGRect(origin: CGPoint(x: -fixture.screen.width, y: 100), size: fixture.screen)
            let selection = CGRect(origin: CGPoint(x: 40, y: 10), size: fixture.selection)
            let pixels = try XCTUnwrap(CGContext(data: nil, width: Int(screen.width), height: Int(screen.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
            let context = FrozenSelectionContext(screenFrame: screen, localSelection: selection, image: pixels)
            let image = try XCTUnwrap(context.croppedImage(in: selection))
            let editor = ScreenshotEditorWindowController(image: image, context: .selection(context), preferences: .init())
            defer { editor.close() }
            editor.onScroll = {}
            let main = try XCTUnwrap(screenshotEditorToolbarContent(editor).window)
            let dimensions = try XCTUnwrap(editor.window?.childWindows?.first { $0.contentView is ScreenshotSelectionSizeToolbar })
            let top = screen.minY + selection.maxY
            let initialDimensions = dimensions.frame
            let initialHeight = main.frame.height

            func assertReachable(outside: Bool) {
                XCTAssertTrue(screen.contains(main.frame), "\(fixture)")
                XCTAssertTrue(screen.contains(dimensions.frame), "\(fixture)")
                XCTAssertTrue(main.frame.intersection(dimensions.frame).isEmpty, "\(fixture)")
                if outside {
                    XCTAssertGreaterThanOrEqual(dimensions.frame.minY, top, "\(fixture)")
                } else {
                    XCTAssertLessThanOrEqual(dimensions.frame.maxY, top, "\(fixture)")
                }
            }

            assertReachable(outside: fixture.outsideBefore)
            XCTAssertTrue(editor.performShortcut(toggle))
            XCTAssertGreaterThan(main.frame.height, initialHeight)
            assertReachable(outside: fixture.outsideAfter)
            XCTAssertTrue(editor.performShortcut(toggle))
            XCTAssertEqual(dimensions.frame, initialDimensions)
        }
    }

    func testDraggingMainToolbarLeavesDimensionsStillAndAvoidsThem() throws {
        let screen = CGRect(x: -960, y: 100, width: 960, height: 500)
        let selection = CGRect(x: 40, y: 10, width: 840, height: 144)
        let background = try XCTUnwrap(CGContext(data: nil, width: 960, height: 500, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let context = FrozenSelectionContext(screenFrame: screen, localSelection: selection, image: background)
        let image = try XCTUnwrap(context.croppedImage(in: selection))
        let editor = ScreenshotEditorWindowController(image: image, context: .selection(context), preferences: .init())
        defer { editor.close() }
        let toolbar = try screenshotEditorToolbarContent(editor)
        let main = try XCTUnwrap(toolbar.window)
        let dimensions = try XCTUnwrap(editor.window?.childWindows?.first { $0.contentView is ScreenshotSelectionSizeToolbar })
        let handle = try XCTUnwrap(screenshotDescendants(of: toolbar).compactMap { $0 as? ScreenshotToolbarDragButton }.first)
        let begin = try XCTUnwrap(handle.onDragBegan)
        let drag = try XCTUnwrap(handle.onDrag)
        let end = try XCTUnwrap(handle.onDragEnded)
        let originalMain = main.frame
        let originalDimensions = dimensions.frame
        begin()
        drag(CGSize(width: 60, height: 100))
        XCTAssertEqual(main.frame, originalMain.offsetBy(dx: 60, dy: 100))
        XCTAssertEqual(dimensions.frame, originalDimensions)

        let collision = CGRect(origin: originalDimensions.origin, size: originalMain.size)
        XCTAssertTrue(collision.intersects(originalDimensions))
        drag(CGSize(width: collision.minX - originalMain.minX, height: collision.minY - originalMain.minY))
        end()
        XCTAssertNotEqual(main.frame, collision)
        XCTAssertEqual(dimensions.frame, originalDimensions)
        XCTAssertTrue(main.frame.intersection(originalDimensions).isEmpty)
        XCTAssertTrue(screen.contains(main.frame))
    }

    private func sizingContext(scaleX: Int = 2, scaleY: Int = 2) throws -> FrozenSelectionContext {
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 400 * scaleX, height: 300 * scaleY, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        return FrozenSelectionContext(screenFrame: CGRect(x: -200, y: 100, width: 400, height: 300), localSelection: CGRect(x: 20, y: 50, width: 150, height: 100), image: pixels)
    }

    func testRetinaNumericSizesUseOutputPixelsAndKeepTopLeftWhenTheyFit() throws {
        let context = try sizingContext()
        let rect = ScreenshotSelectionSizing.resized(context.localSelection, width: 399, height: 201, ratio: .free, context: context)
        XCTAssertEqual(ScreenshotSelectionSizing.pixelSize(rect, context: context), CGSize(width: 399, height: 201))
        XCTAssertEqual(rect.minX, context.localSelection.minX)
        XCTAssertEqual(rect.maxY, context.localSelection.maxY)
        let image = try XCTUnwrap(context.croppedImage(in: rect).flatMap(ScreenshotSaving.cgImage))
        XCTAssertEqual(image.width, 399); XCTAssertEqual(image.height, 201)
    }

    func testAllRequestedRatiosAndNumericHeightResizeFitTheScreen() throws {
        let context = try sizingContext()
        for ratio in ScreenshotAspectRatio.allCases where ratio != .free {
            let rect = ScreenshotSelectionSizing.resized(context.localSelection, width: 320, ratio: ratio, context: context)
            let size = ScreenshotSelectionSizing.pixelSize(rect, context: context)
            XCTAssertEqual(size.width / size.height, try XCTUnwrap(ratio.value), accuracy: 0.01)
            XCTAssertTrue(CGRect(origin: .zero, size: context.screenFrame.size).contains(rect))
        }
        let rect = ScreenshotSelectionSizing.resized(context.localSelection, height: 300, ratio: .desktop, context: context)
        XCTAssertEqual(ScreenshotSelectionSizing.pixelSize(rect, context: context), CGSize(width: 480, height: 300))
        let full = ScreenshotSelectionSizing.resized(context.localSelection, width: 100000, height: 500000, ratio: .free, context: context)
        XCTAssertEqual(full, CGRect(origin: .zero, size: context.screenFrame.size))
        let wide = ScreenshotSelectionSizing.resized(context.localSelection, width: 100000, ratio: .wide, context: context)
        XCTAssertEqual(ScreenshotSelectionSizing.pixelSize(wide, context: context), CGSize(width: 800, height: 450))
    }

    func testEveryResizeHandleKeepsRatioAndFreeUsesExistingGeometry() throws {
        let context = try sizingContext()
        let original = CGRect(x: 100, y: 100, width: 120, height: 80)
        for handle in FrozenSelectionHandle.allCases {
            let point = CGPoint(x: 390, y: 290)
            let rect = ScreenshotSelectionSizing.dragged(original, handle: handle, to: point, ratio: .tall, context: context)
            XCTAssertGreaterThan(rect.width, 0); XCTAssertGreaterThan(rect.height, 0)
            XCTAssertEqual(rect.width / rect.height, 9.0 / 16, accuracy: 0.0001)
            XCTAssertTrue(CGRect(origin: .zero, size: context.screenFrame.size).contains(rect))
            XCTAssertEqual(ScreenshotSelectionSizing.dragged(original, handle: handle, to: point, ratio: .free, context: context),
                           FrozenSelectionGeometry.resized(original, handle: handle, to: point, within: context.screenFrame.size))
        }
        let nonuniform = try sizingContext(scaleX: 2, scaleY: 3)
        let rect = ScreenshotSelectionSizing.dragged(original, handle: .topRight, to: CGPoint(x: 350, y: 250), ratio: .wide, context: nonuniform)
        let pixels = ScreenshotSelectionSizing.pixelSize(rect, context: nonuniform)
        XCTAssertEqual(pixels.width / pixels.height, 16.0 / 9, accuracy: 0.01)
    }

    func testExportIgnoresOldLineOpacityAndHighlighterKeepsTextVisible() throws {
        let base = NSImage(size: CGSize(width: 240, height: 120), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor.black.setFill(); CGRect(x: 80, y: 55, width: 10, height: 10).fill(); return true
        }
        for tool in [ScreenshotEditorTool.line, .arrow] {
            for style in ScreenshotArrowStyle.allCases {
                var mark = ScreenshotEditorStroke(id: UUID(), tool: tool, start: CGPoint(x: 20, y: 60), end: CGPoint(x: 210, y: 60), color: .red, width: 4, opacity: 0.1)
                mark.arrowStyle = style
                let faded = try XCTUnwrap(ScreenshotEditorRenderer.image(base: base, strokes: [mark]).tiffRepresentation)
                mark.opacity = 1
                XCTAssertEqual(ScreenshotEditorRenderer.image(base: base, strokes: [mark]).tiffRepresentation, faded)
            }
        }
        var mark = ScreenshotEditorStroke(id: UUID(), tool: .pencil, start: CGPoint(x: 20, y: 60), end: CGPoint(x: 210, y: 60), color: .red, width: 20, opacity: 1)
        mark.pencilMode = .highlighter; mark.opacity = Design.ScreenshotEditor.highlighterOpacity
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(ScreenshotEditorRenderer.image(base: base, strokes: [mark]).tiffRepresentation)))
        let sample = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(sample.redComponent, 1, accuracy: 0.02)
        // Color management alters blended channel values; verify translucency and text contrast without tying to a display color profile.
        XCTAssertGreaterThan(sample.greenComponent, 0.2)
        XCTAssertLessThan(sample.greenComponent, 0.95)
        let text = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * 85 / 240, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        XCTAssertLessThan(text.greenComponent, sample.greenComponent - 0.2)
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1, time: TimeInterval = 10) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: time,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
    }

    func testOnlyTwoCompletedBlankClicksWithinTheIntervalExport() throws {
        let blank = CGPoint(x: 150, y: 100)
        let object = CGPoint(x: 50, y: 50)
        let interval = NSEvent.doubleClickInterval
        for scenario in ["inherited", "drag", "object", "stale", "blank"] {
            let canvas = ScreenshotEditorCanvas(image: NSImage(size: CGSize(width: 200, height: 120)))
            var exports = 0
            var drags = 0
            canvas.onEmptyDoubleClick = { exports += 1; return true }
            canvas.onRegionDragBegan = { _ in }
            canvas.onRegionDragged = { _ in drags += 1 }
            func click(_ point: CGPoint, count: Int = 1, time: TimeInterval = 10) throws {
                canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, clicks: count, time: time))
                canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, clicks: count, time: time + 0.001))
            }
            if scenario == "object" {
                var mark = stroke(end: CGPoint(x: 80, y: 80))
                mark.start = CGPoint(x: 20, y: 20)
                canvas.document.commit(mark)
                try click(object)
            } else if scenario == "drag" {
                canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 70)))
                canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: blank))
                canvas.mouseUp(with: try mouse(.leftMouseUp, at: blank))
                XCTAssertEqual(drags, 1)
            } else if scenario != "inherited" {
                try click(blank)
            }
            XCTAssertEqual(exports, 0, scenario)
            try click(blank, count: 2, time: 10 + (scenario == "stale" ? interval + 1 : interval / 4))
            XCTAssertEqual(exports, scenario == "blank" ? 1 : 0, scenario)
        }
    }

    func testAnnotationCompositionCommitsOnlyConfirmedText() throws {
        let canvas = ScreenshotEditorCanvas(image: NSImage(size: CGSize(width: 400, height: 300)))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.close() }
        canvas.tool = .text
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 80, y: 130)))
        let editor = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        let automaticRange = NSRange(location: NSNotFound, length: 0)
        editor.insertText("如果", replacementRange: automaticRange)
        let composition = "quandui"
        editor.setMarkedText(composition, selectedRange: NSRange(location: composition.utf16.count, length: 0),
                             replacementRange: automaticRange)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.markedRange().length, composition.utf16.count)
        XCTAssertTrue(canvas.document.history.isEmpty)
        editor.insertText("全对", replacementRange: automaticRange)
        XCTAssertFalse(editor.hasMarkedText())
        canvas.commitText()
        XCTAssertEqual(canvas.document.history.count, 1)
        XCTAssertEqual(canvas.document.visible.map(\.text), ["如果全对"])
    }

    func testHighlighterLocksRecognizedHeightAndHonorsManualOverride() async throws {
        let image = NSImage(size: CGSize(width: 400, height: 300), flipped: false) { _ in true }
        let line = CGRect(x: 0.1, y: 0.4, width: 0.6, height: 0.1)
        let canvas = ScreenshotEditorCanvas(image: image, lineRecognizer: EditorLineRecognizer(line: line))
        defer { canvas.cancelHighlighterRecognition() }
        canvas.tool = .pencil
        canvas.pencilMode = .highlighter
        canvas.width = 8
        let start = CGPoint(x: 100, y: 130)
        let end = CGPoint(x: 250, y: 240)
        let down = try mouse(.leftMouseDown, at: start)
        let height = line.height * image.size.height + 2 * Design.ScreenshotEditor.highlighterTextPadding
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        repeat {
            canvas.mouseDown(with: down)
            if canvas.document.preview?.width == height { break }
            try await Task.sleep(for: .milliseconds(5))
        } while ContinuousClock.now < deadline
        XCTAssertEqual(canvas.document.preview?.width, height)
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end))
        let automatic = try XCTUnwrap(canvas.document.visible.last)
        XCTAssertEqual(automatic.width, height)
        XCTAssertEqual(automatic.start.y, automatic.end.y)
        canvas.highlighterManualHeight = true
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 50, y: 130)))
        XCTAssertEqual(canvas.document.preview?.width, 8)
    }

    func testAuxiliaryEditorIsReleasedAfterItsCloseCallback() async throws {
        let closed = expectation(description: "editor close cleanup")
        weak var retained: ScreenshotEditorWindowController?
        var window: NSWindow?
        autoreleasepool {
            let editor = makeScreenshotEditorForTesting(image: NSImage(size: CGSize(width: 200, height: 120)),
                                                        preferences: ScreenshotToolPreferences(defaults: nil))
            retained = editor
            window = editor.window
            ScreenshotAuxiliaryWindows.show(editor, activateApplication: false) { closed.fulfill() }
        }
        XCTAssertNotNil(retained)
        try XCTUnwrap(window).close()
        await fulfillment(of: [closed], timeout: 1)
        XCTAssertNil(retained)
    }

    func testPlacingAnnotationPreviewIgnoresToolbarShortcutsUntilPlacedOrCancelled() throws {
        let editor = makeScreenshotEditorForTesting(image: NSImage(size: CGSize(width: 300, height: 200)),
                                                    preferences: ScreenshotToolPreferences(defaults: nil))
        defer { editor.close() }
        let window = try XCTUnwrap(editor.window)
        let canvas = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(window.contentView)).compactMap { $0 as? ScreenshotEditorCanvas }.first)
        canvas.tool = .text
        canvas.marker = .number
        let point = canvas.convert(CGPoint(x: 80, y: 100), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        canvas.mouseDown(with: down)
        canvas.mouseUp(with: up)
        XCTAssertTrue(canvas.placingAnnotation)

        func key(_ chars: String, code: UInt16 = 0) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }

        let rectangleKey = try key(try XCTUnwrap(ScreenshotToolbarAction.rectangle.defaultKey))
        XCTAssertFalse(editor.performShortcut(rectangleKey))
        XCTAssertEqual(canvas.tool, .text)
        XCTAssertTrue(canvas.placingAnnotation)

        let numberKey = try key("1", code: 18)
        XCTAssertFalse(editor.performShortcut(numberKey))
        XCTAssertEqual(canvas.tool, .text)
        XCTAssertTrue(canvas.placingAnnotation)

        let esc = try key("\u{1b}", code: 53)
        XCTAssertTrue(editor.performShortcut(esc))
        XCTAssertFalse(canvas.placingAnnotation)
        XCTAssertTrue(editor.performShortcut(rectangleKey))
        XCTAssertEqual(canvas.tool, .rectangle)
    }

    func testPlacingAnnotationPreviewStillAllowsCommandCopy() throws {
        var copied = false
        let editor = ScreenshotEditorWindowController(
            image: NSImage(size: CGSize(width: 300, height: 200)),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: ScreenshotToolPreferences(defaults: nil),
            toolbarPreferences: ScreenshotToolbarPreferences(),
            clipboardWriter: { _ in copied = true; return true },
            soundPlayer: {}
        )
        defer { editor.close() }
        let window = try XCTUnwrap(editor.window)
        let canvas = try XCTUnwrap(screenshotDescendants(of: try XCTUnwrap(window.contentView)).compactMap { $0 as? ScreenshotEditorCanvas }.first)
        canvas.tool = .text
        canvas.marker = .number
        let point = canvas.convert(CGPoint(x: 80, y: 100), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        canvas.mouseDown(with: down)
        canvas.mouseUp(with: up)
        XCTAssertTrue(canvas.placingAnnotation)

        let cmdC = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        XCTAssertTrue(editor.performShortcut(cmdC))
        XCTAssertTrue(copied)
    }
}

private struct EditorLineRecognizer: ScreenshotTextLineRecognizing {
    let line: CGRect
    func lines(in image: CGImage) async throws -> [CGRect] { [line] }
}
