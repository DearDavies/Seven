import AppKit
import XCTest
@testable import Seven

@MainActor final class ScreenshotToolPreferencesTests: XCTestCase {
    func testEveryToolRoundTripsOptionsIndependently() throws {
        let suite = "SevenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(isolatedDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ScreenshotToolPreferences(defaults: defaults)
        var expected: [Int: ScreenshotToolOptions] = [:]
        for tool in ScreenshotEditorTool.toolbarCases {
            var options = ScreenshotToolOptions(tool: tool)
            options.size = Double(tool.sizeRange.lowerBound + tool.rawValue)
            options.color = [0.2, 0.4, 0.6, 1]; options.opacity = 0.7
            options.filled = true; options.fillHasBorder = true; options.rounded = true; options.cornerRadius = 23
            options.dashed = true; options.blurred = true; options.curved = true; options.focusIsEllipse = true
            options.arrowStyle = ScreenshotArrowStyle.openHead.rawValue; options.pencilMode = ScreenshotPencilMode.highlighter.rawValue
            options.marker = ScreenshotAnnotationMarker.number.rawValue; options.textStyle = ScreenshotEditorTextStyle.plain.rawValue
            store.save(options, for: tool); expected[tool.rawValue] = options
        }
        let reopened = ScreenshotToolPreferences(defaults: defaults)
        for tool in ScreenshotEditorTool.toolbarCases { XCTAssertEqual(reopened.options(for: tool), expected[tool.rawValue]) }
    }

    func testArrowStyleRestoresTheFilledHeadAndFallsBackForRemovedStyles() {
        let canvas = ScreenshotEditorCanvas(image: NSImage(size: CGSize(width: 10, height: 10)))
        canvas.arrowStyle = .filledHead
        var options = ScreenshotToolOptions(canvas: canvas, tool: .arrow)
        canvas.arrowStyle = .openHead
        options.apply(to: canvas, tool: .arrow)
        XCTAssertEqual(canvas.arrowStyle, .filledHead)
        options.arrowStyle = 0
        options.apply(to: canvas, tool: .arrow)
        XCTAssertEqual(canvas.arrowStyle, .solid)
    }

    func testFocusReadsExistingToolOptionsFromSlotEight() throws {
        let suite = "SevenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(isolatedDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var focus = ScreenshotToolOptions(tool: .highlight)
        focus.opacity = 0.32
        focus.focusIsEllipse = true
        var oldNumber = ScreenshotToolOptions(tool: .text)
        oldNumber.opacity = 0.75
        defaults.set(try JSONEncoder().encode(focus), forKey: "screenshotToolOptions.v1.8")
        defaults.set(try JSONEncoder().encode(oldNumber), forKey: "screenshotToolOptions.v1.7")

        let store = ScreenshotToolPreferences(defaults: defaults)
        XCTAssertEqual(store.options(for: .highlight), focus)
    }

    func testSpotlightDefaultIsDarkerThanSelectionOutsideAndRefreshesLegacyDefault() throws {
        let suite = "SevenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(isolatedDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ScreenshotToolPreferences(defaults: defaults)
        let initial = store.options(for: .highlight).opacity
        XCTAssertGreaterThan(initial, Double(Design.ScreenshotCapture.maskFill.alphaComponent))

        var legacy = ScreenshotToolOptions(tool: .highlight)
        legacy.opacity = 0.5
        legacy.focusIsEllipse = true
        defaults.set(try JSONEncoder().encode(legacy), forKey: "screenshotToolOptions.v1.8")
        let refreshed = store.options(for: .highlight)
        XCTAssertEqual(refreshed.opacity, initial)
        XCTAssertTrue(refreshed.focusIsEllipse)

        store.save(legacy, for: .highlight)
        XCTAssertEqual(ScreenshotToolPreferences(defaults: defaults).options(for: .highlight), legacy,
                       "Keep an opacity deliberately saved after the default changed.")
    }

    func testSpotlightOpacityControlUpdatesSharedMaskWithEarlierFrameSelected() throws {
        let image = NSImage(size: CGSize(width: 220, height: 160))
        let editor = makeScreenshotEditorForTesting(image: image, preferences: ScreenshotToolPreferences())
        defer { editor.close() }
        let views = try screenshotEditorTestSubviews(editor)
        let canvas = try XCTUnwrap(views.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        let slider = try XCTUnwrap(views.compactMap { $0 as? NSSlider }.first {
            $0.action == NSSelectorFromString("changeOpacity:")
        })
        let first = ScreenshotEditorStroke(id: UUID(), tool: .highlight, start: CGPoint(x: 10, y: 10),
                                           end: CGPoint(x: 60, y: 70), color: .black, width: 3, opacity: 0.6)
        let second = ScreenshotEditorStroke(id: UUID(), tool: .highlight, start: CGPoint(x: 120, y: 20),
                                            end: CGPoint(x: 175, y: 75), color: .black, width: 3, opacity: 0.6)
        canvas.document.commit(first)
        canvas.document.commit(second)
        canvas.tool = .highlight
        canvas.selected = first.id
        slider.doubleValue = 0.8
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(slider.action), to: slider.target, from: slider))
        XCTAssertEqual(canvas.selected, first.id)
        XCTAssertEqual(canvas.visibleSpotlightOpacity, 0.8, accuracy: 0.001)
        canvas.undoEdit()
        XCTAssertEqual(canvas.visibleSpotlightOpacity, 0.6, accuracy: 0.001)
    }

    func testActualRectangleCircleAndArrowActionsRestoreAcrossNewWindow() throws {
        let suite = "SevenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(isolatedDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let image = NSImage(size: CGSize(width: 800, height: 500))
        func controls(_ controller: ScreenshotEditorWindowController) throws -> [NSView] { try screenshotEditorTestSubviews(controller) }
        func choose(_ tool: ScreenshotEditorTool, in views: [NSView]) throws {
            try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == tool.title }).performClick(nil)
        }
        let first = makeScreenshotEditorForTesting(image: image, preferences: ScreenshotToolPreferences(defaults: defaults))
        let views = try controls(first)
        let width = try XCTUnwrap(views.compactMap { $0 as? NSSlider }.first { $0.action == NSSelectorFromString("changeWidth:") })
        let color = try XCTUnwrap(views.compactMap { $0 as? NSColorWell }.first)
        let mode = try XCTUnwrap(views.compactMap { $0 as? NSSegmentedControl }.first { $0.action == NSSelectorFromString("changeShapeMode:") })
        for (tool, value) in [(ScreenshotEditorTool.rectangle, 12.0), (.ellipse, 7.0), (.arrow, 9.0)] {
            try choose(tool, in: views)
            width.doubleValue = value; NSApp.sendAction(try XCTUnwrap(width.action), to: width.target, from: width)
            color.color = NSColor(srgbRed: value / 20, green: 0.3, blue: 0.7, alpha: 1)
            if tool == .rectangle {
                let corner = try XCTUnwrap(views.compactMap { $0 as? NSSlider }.first { $0.action == NSSelectorFromString("changeCorner:") })
                corner.doubleValue = 23; NSApp.sendAction(try XCTUnwrap(corner.action), to: corner.target, from: corner)
                mode.selectedSegment = ScreenshotShapeMode.fill.rawValue; NSApp.sendAction(try XCTUnwrap(mode.action), to: mode.target, from: mode)
                let opacity = try XCTUnwrap(views.compactMap { $0 as? NSSlider }.first { $0.action == NSSelectorFromString("changeOpacity:") })
                opacity.doubleValue = 0.42; NSApp.sendAction(try XCTUnwrap(opacity.action), to: opacity.target, from: opacity)
                mode.selectedSegment = ScreenshotShapeMode.solid.rawValue; NSApp.sendAction(try XCTUnwrap(mode.action), to: mode.target, from: mode)
                mode.selectedSegment = ScreenshotShapeMode.fill.rawValue; NSApp.sendAction(try XCTUnwrap(mode.action), to: mode.target, from: mode)
                XCTAssertEqual(opacity.doubleValue, 0.42, accuracy: 0.001)
            }
            if tool == .arrow {
                let curved = try XCTUnwrap(views.compactMap { $0 as? NSSegmentedControl }.first { $0.action == NSSelectorFromString("changeArrowPath:") })
                curved.selectedSegment = 1; NSApp.sendAction(try XCTUnwrap(curved.action), to: curved.target, from: curved)
            }
        }
        first.close()
        let second = makeScreenshotEditorForTesting(image: image, preferences: ScreenshotToolPreferences(defaults: defaults))
        defer { second.close() }
        second.showWindow(nil)
        let restored = try controls(second)
        let canvas = try XCTUnwrap(restored.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        XCTAssertNil(canvas.tool)
        for (tool, value) in [(ScreenshotEditorTool.rectangle, 12.0), (.ellipse, 7.0), (.arrow, 9.0)] {
            try choose(tool, in: restored)
            XCTAssertEqual(canvas.width, value)
            XCTAssertEqual(try XCTUnwrap(canvas.color.usingColorSpace(.sRGB)).redComponent, value / 20, accuracy: 0.001)
            if tool == .rectangle {
                XCTAssertEqual(canvas.opacity, 0.42, accuracy: 0.001)
                XCTAssertEqual(canvas.cornerRadius, 23)
                XCTAssertTrue(canvas.rounded)
                let opacity = try XCTUnwrap(restored.compactMap { $0 as? NSSlider }.first { $0.action == NSSelectorFromString("changeOpacity:") })
                let corner = try XCTUnwrap(restored.compactMap { $0 as? NSSlider }.first { $0.action == NSSelectorFromString("changeCorner:") })
                XCTAssertEqual(opacity.doubleValue, 0.42, accuracy: 0.001)
                XCTAssertEqual(corner.doubleValue, 23)
            }
            XCTAssertEqual(canvas.filled, tool == .rectangle)
            XCTAssertEqual(canvas.curved, tool == .arrow)
        }
    }

    func testTextPlacementCommitsAndDeselectsOnOutsideClick() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let canvas = ScreenshotEditorCanvas(image: NSImage(cgImage: try XCTUnwrap(rep.cgImage), size: CGSize(width: 400, height: 300)))
        canvas.tool = .text; canvas.width = 18; canvas.marker = .dot; canvas.textStyle = .plain
        func click(_ p: CGPoint) throws { canvas.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))) }
        try click(CGPoint(x: 20, y: 100))
        let preview = try XCTUnwrap(canvas.document.preview)
        XCTAssertTrue(preview.isPlacementPreview)
        try click(CGPoint(x: 150, y: 100))
        let fixed = try XCTUnwrap(canvas.document.preview)
        XCTAssertFalse(fixed.isPlacementPreview); XCTAssertTrue(fixed.isEditingPreview)
        let editor = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        editor.string = "你好"; canvas.textDidChange(Notification(name: NSText.didChangeNotification))
        try click(CGPoint(x: 350, y: 240))
        XCTAssertNil(canvas.selected)
        XCTAssertEqual(canvas.document.visible.map(\.text), ["你好"])
    }

    func testAutomaticGrowthFitsRegionWhileManualMoveAndResizeRemainFree() throws {
        var text = ScreenshotEditorStroke(id: UUID(), tool: .text, start: CGPoint(x: 350, y: 5), end: .zero, color: .black, width: 18, opacity: 1)
        text.textLayoutBounds = CGRect(x: 0, y: 0, width: 400, height: 200); text.textMaximumWidth = 40
        text.layoutText("你好世界")
        XCTAssertTrue(try XCTUnwrap(text.textLayoutBounds).contains(text.textEditorFrame))
        text.translateText(to: CGPoint(x: 500, y: 400))
        XCTAssertGreaterThan(text.rect.maxX, 400)
        text.textWidthIsManual = true; text.textBoxWidth = 500; text.layoutText("你好世界")
        XCTAssertGreaterThan(text.textEditorFrame.width, 400)
    }
}
