import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import XCTest
@testable import Seven

@MainActor private final class ScrollEventMock: ScreenshotScrollEventMonitoring {
    var global: [UUID: (NSEvent.EventTypeMask, (NSEvent) -> Void)] = [:]
    var local: [UUID: (NSEvent.EventTypeMask, (NSEvent) -> NSEvent?)] = [:]
    var removed: [UUID] = []
    func addGlobal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        let id = UUID(); global[id] = (mask, handler); return id
    }
    func addLocal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
        let id = UUID(); local[id] = (mask, handler); return id
    }
    func remove(_ monitor: Any) {
        guard let id = monitor as? UUID else { return }
        removed.append(id); global[id] = nil; local[id] = nil
    }
    func emitGlobal(_ event: NSEvent) {
        let mask = NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue)
        for (types, handler) in Array(global.values) where types.contains(mask) { handler(event) }
    }
}

@MainActor private final class ScrollFrameSourceMock: ScreenshotScrollFrameSource {
    let onStart: (ScreenshotScrollFrameBuffer) -> Void
    private(set) var stops = 0

    init(onStart: @escaping (ScreenshotScrollFrameBuffer) -> Void) { self.onStart = onStart }
    func start(deliveringTo buffer: ScreenshotScrollFrameBuffer) async throws { onStart(buffer) }
    func stop() async { stops += 1 }
}

@MainActor private final class ScrollScreenFixtureView: NSView {
    let document: CGImage
    let scale: CGFloat
    var offset: CGFloat = 0 { didSet { needsDisplay = true } }

    init(frame: CGRect, document: CGImage, scale: CGFloat) {
        self.document = document
        self.scale = scale
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let context = NSGraphicsContext.current?.cgContext
        context?.interpolationQuality = .none
        let height = CGFloat(document.height) / scale
        context?.draw(document, in: CGRect(x: 0, y: bounds.height - height + offset, width: bounds.width, height: height))
    }
}

final class ScreenshotScrollTests: XCTestCase {
    private func frame(offset: Int, height: Int = 80, width: Int = 100, top: Int = 0, bottom: Int = 0, bright: Bool = false, rowPeriod: Int? = nil, scrollbar: Bool = false,
                       space: CGColorSpace = CGColorSpaceCreateDeviceRGB(), colored: Bool = false) throws -> ScreenshotScrollFrame {
        var bytes = [UInt8]()
        for y in 0..<height {
            let original = y < top ? y : y >= height - bottom ? 900 + y : y + offset
            let absolute = rowPeriod.map { original % $0 } ?? original
            for x in 0..<width {
                // Each row has unique horizontal features without relying on natural language content or system screenshots.
                let mixed = (absolute &* 31 &+ x &* 67) ^ (absolute &* x &* 13)
                let value = bright ? 230 + abs(mixed % 20) : 20 + abs(mixed % 210)
                let byte = scrollbar && x >= width-3 && y >= 2 && y < height-2 ? UInt8(110) : UInt8(value)
                bytes += colored ? [byte, 255 - byte, byte / 3, 255] : [byte, byte, byte, 255]
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                         space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try ScreenshotScrollFrame(image: image)
    }

    private func readyMatcher(initial: ScreenshotScrollFrame) -> ScreenshotScrollMatcher {
        var matcher = ScreenshotScrollMatcher(initial: initial)
        XCTAssertEqual(matcher.consume(initial), .unchanged)
        return matcher
    }

    @MainActor func testExternalEscapeWithoutToolbarFocusStopsCaptureAndRemovesMonitors() throws {
        let events = ScrollEventMock(), image = try frame(offset: 0).image
        var outputs = 0
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 100, y: 100, width: 100, height: 80),
            capture: { _, _ in image }, events: events, completed: { _ in outputs += 1 })
        defer { controller.close() }
        controller.showWindow(nil)
        let root = try XCTUnwrap(controller.window), panels = root.childWindows ?? []
        let original = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 80), styleMask: .titled, backing: .buffered, defer: false)
        original.isReleasedWhenClosed = false
        defer { original.close() }
        original.makeKeyAndOrderFront(nil)
        XCTAssertFalse(panels.contains { $0.isKeyWindow })
        XCTAssertTrue(controller.isCapturing)
        let installed = Set(events.global.keys).union(events.local.keys)
        XCTAssertFalse(installed.isEmpty)
        let reset = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
        events.emitGlobal(reset)
        XCTAssertTrue(controller.isCapturing)
        XCTAssertEqual(Set(events.global.keys).union(events.local.keys), installed, "原应用的工具键不能改变采集输入会话")
        let modifiedEscape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        events.emitGlobal(modifiedEscape)
        XCTAssertTrue(controller.isCapturing, "不能拦截原应用的带修饰键组合")
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        events.emitGlobal(escape) // Simulates the original app holding focus without sending local or real global keyboard events.
        XCTAssertFalse(controller.isCapturing)
        XCTAssertFalse(root.isVisible)
        XCTAssertTrue(panels.allSatisfy { !$0.isVisible })
        XCTAssertTrue(events.global.isEmpty); XCTAssertTrue(events.local.isEmpty)
        XCTAssertEqual(Set(events.removed), installed)
        XCTAssertEqual(events.removed.count, installed.count)
        XCTAssertNil(controller.sampling); XCTAssertEqual(outputs, 0)
        controller.close()
        XCTAssertEqual(events.removed.count, installed.count, "重复关闭不能重复注销")
    }

    func testFirstAndRepeatedScrollCommitsPreserveSourcePixels() throws {
        var matcher = ScreenshotScrollMatcher(initial: try frame(offset: 0))
        for offset in [8, 16, 24] {
            XCTAssertEqual(matcher.consume(try frame(offset: offset)), .addedPixels(8))
            let rendered = try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image))
            XCTAssertEqual(rendered.height, 80 + offset)
            XCTAssertEqual(rendered.pixels, try frame(offset: 0, height: 80 + offset).pixels)
        }
    }

    func testWideGamutCaptureStitchesAndExportsInTheDisplaySpace() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var matcher = ScreenshotScrollMatcher(initial: try frame(offset: 0, space: p3, colored: true))
        XCTAssertEqual(matcher.consume(try frame(offset: 24, space: p3, colored: true)), .addedPixels(24))
        let stitched = try XCTUnwrap(matcher.image)
        XCTAssertEqual(stitched.colorSpace?.copyICCData() as Data?, p3.copyICCData() as Data?)
        XCTAssertEqual(try ScreenshotScrollFrame(image: stitched).pixels,
                       try frame(offset: 0, height: 104, space: p3, colored: true).pixels, "Stitched rows keep the captured values")
        let png = try ScreenshotPNGFile.withTemporaryFile { url -> Data in
            try ScreenshotStreamingPNG.write(ScreenshotBandImage(matcher.preview, scale: 2), to: url)
            return try Data(contentsOf: url)
        }
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil)), 0, nil))
        XCTAssertEqual(decoded.colorSpace?.copyICCData() as Data?, p3.copyICCData() as Data?, "The long screenshot PNG embeds the display profile")
    }

    func testUpwardCapturePrependsAndRevisitingDoesNotDuplicateRows() throws {
        var matcher = readyMatcher(initial: try frame(offset: 0))
        XCTAssertEqual(matcher.consume(try frame(offset: -8), directionHint: -1), .addedPixels(8))
        XCTAssertEqual(matcher.position,-8); XCTAssertEqual(matcher.lower,-8)
        XCTAssertEqual(matcher.consume(try frame(offset: 0), directionHint: 1), .movedWithinRange)
        XCTAssertEqual(matcher.consume(try frame(offset: 16), directionHint: 1), .addedPixels(16))
        XCTAssertEqual(matcher.consume(try frame(offset: -4), directionHint: -1), .movedWithinRange)
        XCTAssertEqual(matcher.outputHeight,104)
        XCTAssertEqual(try ScreenshotScrollFrame(image:XCTUnwrap(matcher.image)).pixels,try frame(offset:-8,height:104).pixels)
    }

    func testJumpAcrossCollectedContentRelocatesWithoutDuplicatingPixels() throws {
        var matcher=readyMatcher(initial:try frame(offset:0))
        for position in [30,60,90] {XCTAssertEqual(matcher.consume(try frame(offset:position),directionHint:1),.addedPixels(30))}
        let before=try ScreenshotScrollFrame(image:XCTUnwrap(matcher.image)).pixels
        XCTAssertEqual(matcher.consume(try frame(offset:10),directionHint:-1),.movedWithinRange)
        XCTAssertEqual(matcher.position,10)
        XCTAssertEqual(matcher.matchInfo.reference,.collectedViewport)
        XCTAssertEqual(try ScreenshotScrollFrame(image:XCTUnwrap(matcher.image)).pixels,before)
        XCTAssertEqual(matcher.consume(try frame(offset:70),directionHint:-1),.movedWithinRange)
        XCTAssertEqual(matcher.outputHeight,170)
    }

    func testRevisitingBothEndsAndExtendingAfterRelocationKeepsPixelExactOutput() throws {
        var matcher = readyMatcher(initial: try frame(offset: 0, top: 6, bottom: 5))
        for position in stride(from: 30, through: 300, by: 30) {
            XCTAssertEqual(matcher.consume(try frame(offset: position, top: 6, bottom: 5)), .addedPixels(30))
        }
        let before = try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels
        for position in [10, 290, 60, 240, 0, 300] {
            XCTAssertEqual(matcher.consume(try frame(offset: position, top: 6, bottom: 5)), .movedWithinRange)
            XCTAssertEqual(matcher.position, position)
            XCTAssertEqual(matcher.outputHeight, 380)
            XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels, before)
        }
        XCTAssertEqual(matcher.consume(try frame(offset: 320, top: 6, bottom: 5)), .addedPixels(20))
        XCTAssertEqual(matcher.consume(try frame(offset: 0, top: 6, bottom: 5)), .movedWithinRange)
        XCTAssertEqual(matcher.consume(try frame(offset: -20, top: 6, bottom: 5)), .addedPixels(20))
        XCTAssertEqual(matcher.outputHeight, 420)
    }

    func testSmallScrollStepsKeepInteriorReferencesAndLatestEndpoints() throws {
        var matcher = readyMatcher(initial: try frame(offset: 0))
        for position in stride(from: 8, through: 240, by: 8) {
            XCTAssertEqual(matcher.consume(try frame(offset: position)), .addedPixels(8))
        }
        XCTAssertGreaterThan(matcher.referenceCount, 5)
        for position in [0, 240, 80, 160, 0, 240] {
            XCTAssertEqual(matcher.consume(try frame(offset: position)), .movedWithinRange)
            XCTAssertEqual(matcher.position, position)
            XCTAssertEqual(matcher.outputHeight, 320)
        }
    }

    func testReferenceMemoryIsBoundedAndKeepsCollectedEndpoints() throws {
        var matcher = readyMatcher(initial: try frame(offset: 0))
        for position in stride(from: 30, through: 2400, by: 30) {
            XCTAssertEqual(matcher.consume(try frame(offset: position)), .addedPixels(30))
        }
        XCTAssertLessThanOrEqual(matcher.referenceCount, 64)
        XCTAssertEqual(matcher.consume(try frame(offset: 0)), .movedWithinRange)
        XCTAssertEqual(matcher.position, 0)
        XCTAssertEqual(matcher.consume(try frame(offset: 2400)), .movedWithinRange)
        XCTAssertEqual(matcher.position, 2400)
    }

    func testAlternatingDirectionsKeepFixedHeaderFooterOnceAndBodyContinuous() throws {
        let initial = try frame(offset:40,top:6,bottom:5)
        var matcher = readyMatcher(initial:initial)
        for position in [32,24,48,64,40] {
            let result = matcher.consume(try frame(offset:position,top:6,bottom:5),directionHint:position<40 ? -1:1)
            XCTAssertNotEqual(result,.noMatch)
        }
        XCTAssertEqual(matcher.outputHeight,120)
        let output = try ScreenshotScrollFrame(image:XCTUnwrap(matcher.image))
        let content = try frame(offset:24,height:120)
        let rowBytes = content.width*4
        let expected = Array(initial.pixels[..<(6*rowBytes)]) + Array(content.pixels[(6*rowBytes)..<(115*rowBytes)]) + Array(initial.pixels[(75*rowBytes)...])
        XCTAssertEqual(output.pixels,expected)
    }

    func testBrightContentUsesTheSameVerifiedMatchingAsOtherApplications() throws {
        let first = try frame(offset: 0, bright: true)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 8, bright: true)), .addedPixels(8))
    }

    func testFastScrollReplayMatchesSourcePixelsInBothDirections() throws {
        let height = 200, width = 112
        let trajectories = [
            [0, 101, 221, 381, 557, 570],
            [600, 424, 264, 144, 43, 30],
            [200, 320, 496, 320, 200, 40, 0, 160, 320, 496, 644],
            [0, 160, 320, 480, 640, 800] // 4,800 px/s with every third 90 Hz frame delivered.
        ]
        for trajectory in trajectories {
            let start = try XCTUnwrap(trajectory.first)
            let lower = try XCTUnwrap(trajectory.min())
            let upper = try XCTUnwrap(trajectory.max())
            for (top, bottom) in [(0, 0), (12, 10)] {
                // The last trajectory leaves at least 18 px of scrolling-body overlap.
                let positions = trajectory.map { start + ($0 - start) * (top == 0 ? 100 : 90) / 100 }
                let first = try frame(offset: start, height: height, width: width, top: top, bottom: bottom)
                var matcher = readyMatcher(initial: first)
                for position in positions.dropFirst() {
                    let result = matcher.consume(try frame(offset: position, height: height, width: width, top: top, bottom: bottom))
                    XCTAssertNotEqual(result, .noMatch, "Failed to register viewport at \(position)")
                    XCTAssertEqual(matcher.position, position - start)
                }
                let factor = top == 0 ? 100 : 90
                let outputLower = start + (lower - start) * factor / 100
                let outputUpper = start + (upper - start) * factor / 100
                let outputHeight = height + outputUpper - outputLower
                let source = try frame(offset: outputLower, height: outputHeight, width: width)
                let rowBytes = width * 4
                let expected = Array(first.pixels.prefix(top * rowBytes))
                    + Array(source.pixels[(top * rowBytes)..<((outputHeight - bottom) * rowBytes)])
                    + Array(first.pixels.suffix(bottom * rowBytes))
                let output = try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image))
                XCTAssertEqual(output.height, outputHeight)
                XCTAssertTrue(output.pixels == expected, "Stitched pixels differ from the source")
            }
        }
    }

    func testFastScrollWithoutSharedRowsKeepsTheLastVerifiedSeam() throws {
        let first = try frame(offset: 0, height: 160, width: 132, top: 10, bottom: 8)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 200, height: 160, width: 132, top: 10, bottom: 8)), .noMatch)
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels, first.pixels)
        XCTAssertEqual(matcher.consume(try frame(offset: 105, height: 160, width: 132, top: 10, bottom: 8)), .addedPixels(105))
    }

    func testLostOverlapPreservesPixelsAndRecoversAfterUserScrollsBack() throws {
        let first = try frame(offset: 0)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 8)), .addedPixels(8))
        let before = try XCTUnwrap(matcher.image)
        XCTAssertEqual(matcher.consume(try frame(offset: 500, bright: true)), .noMatch)
        XCTAssertEqual(matcher.outputHeight, 88)
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels, try ScreenshotScrollFrame(image: before).pixels)
        // The recovered frame is still ahead of the last successful frame; do not reject valid overlap solely due to upward wheel direction.
        XCTAssertEqual(matcher.consume(try frame(offset: 16)), .addedPixels(8))
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels, try frame(offset: 0, height: 96).pixels)
    }

    func testNoFeatureCannotTriggerAnInventedTenPixelAppend() throws {
        let first = try frame(offset: 0)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 8, bright: true)), .noMatch)
        XCTAssertEqual(matcher.consume(try frame(offset: 16)), .addedPixels(16))
        XCTAssertEqual(matcher.addedHeight, 16)
    }

    func testPixelBudgetStopsBeforeAllocatingAnOversizedOutput() throws {
        let first = try frame(offset: 0)
        var matcher = ScreenshotScrollMatcher(initial: first, maximumPixels: 8_500)
        XCTAssertEqual(matcher.consume(try frame(offset: 8)), .limitReached)
        XCTAssertEqual(matcher.outputHeight, 80)
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels, first.pixels)
    }

    func testHeightLimitStopsStitchingEvenWhenThePixelBudgetAllowsMore() throws {
        let first = try frame(offset: 0)
        var byHeight = ScreenshotScrollMatcher(initial: first, maximumHeight: 85)
        XCTAssertEqual(byHeight.consume(try frame(offset: 8)), .limitReached)
        XCTAssertEqual(byHeight.matchInfo.reason, .heightLimit)
        XCTAssertEqual(byHeight.outputHeight, 80)
        var byPixels = ScreenshotScrollMatcher(initial: first, maximumPixels: 8_500)
        XCTAssertEqual(byPixels.consume(try frame(offset: 8)), .limitReached)
        XCTAssertEqual(byPixels.matchInfo.reason, .pixelLimit)
        XCTAssertLessThanOrEqual(ScreenshotScrollPolicy.maximumHeight, 65_535, "长截图必须能存成 JPEG")
    }

    @MainActor func testSavingWithoutAFixedFolderAsksWhileCapturePausesAndCancelKeepsCapturing() async throws {
        _ = NSApplication.shared
        let image = try frame(offset: 0).image
        let delivered = expectation(description: "取消保存不能结束长截图")
        delivered.isInverted = true
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 100, y: 100, width: 420, height: 300),
                                                          capture: { _, _ in image }) { _ in delivered.fulfill() }
        defer { controller.close() }
        controller.saveDestination = { (nil, .jpeg) }
        var answer: ((URL?) -> Void)?
        controller.chooseSaveFile = { format, chosen in
            XCTAssertEqual(format, .jpeg)
            answer = chosen
            return {}
        }
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("saveImage"), to: controller, from: nil))
        XCTAssertTrue(controller.isCapturing)
        XCTAssertTrue(controller.sharingServiceActive, "选位置期间暂停采集")
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("copyImage"), to: controller, from: nil))
        XCTAssertTrue(controller.isCapturing, "选位置期间不接受其他输出")
        XCTAssertTrue(NSApp.sendAction(#selector(ScreenshotScrollWindowController.resetCapture), to: controller, from: nil))
        XCTAssertNotEqual(controller.statusTextForTesting, L10n.text("captureResetStitchingWillStartFromThe"), "选位置期间不能重置采集")
        try XCTUnwrap(answer)(nil)
        await fulfillment(of: [delivered], timeout: 0.2)
        XCTAssertTrue(controller.isCapturing)
        XCTAssertFalse(controller.sharingServiceActive)
    }

    @MainActor func testSavingToAChosenFileFinishesWithThatFileAndAFixedFolderNeverAsks() async throws {
        _ = NSApplication.shared
        let image = try frame(offset: 0).image
        let chosen = FileManager.default.temporaryDirectory.appending(path: "Seven-chosen.png")
        for folder in [nil, FileManager.default.temporaryDirectory] as [URL?] {
            let completed = expectation(description: "保存输出长截图")
            let controller = ScreenshotScrollWindowController(rect: CGRect(x: 100, y: 100, width: 420, height: 300),
                                                              capture: { _, _ in image }) { output in
                XCTAssertNotNil(output.screenshotBands)
                completed.fulfill()
            }
            controller.saveDestination = { (folder, .png) }
            controller.chooseSaveFile = { _, answer in
                XCTAssertNil(folder, "有固定文件夹时不弹选位置窗口")
                answer(chosen)
                return {}
            }
            XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("saveImage"), to: controller, from: nil))
            await fulfillment(of: [completed], timeout: 1)
            XCTAssertEqual(controller.outputAction, folder == nil ? .saveTo(chosen) : .save)
            XCTAssertTrue(controller.outputAction.outputsWithoutEditor)
            controller.close()
        }
    }

    func testFixedHeaderAndFooterAppearOnlyOnce() throws {
        let initial = try frame(offset: 0, top: 6, bottom: 5)
        var matcher = readyMatcher(initial: initial)
        for offset in [8, 16, 24, 32] {
            guard case .addedPixels = matcher.consume(try frame(offset: offset, top: 6, bottom: 5)) else {
                return XCTFail("固定头尾不能阻止正文拼接，offset=\(offset)")
            }
        }
        let output = try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image))
        XCTAssertEqual(output.height, 112)
        let fullContent = try frame(offset: 0, height: 112)
        let rowBytes = output.width * 4
        let expected = Array(initial.pixels[..<(6 * rowBytes)])
            + Array(fullContent.pixels[(6 * rowBytes)..<(107 * rowBytes)])
            + Array(initial.pixels[(75 * rowBytes)...])
        XCTAssertEqual(output.pixels, expected)
    }

    func testRepeatingRowsAreValidatedAcrossTheWholeOverlap() throws {
        let first = try frame(offset: 0, rowPeriod: 10)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 4, rowPeriod: 10)), .addedPixels(4))
        XCTAssertEqual(matcher.acceptedFrames, 2)
        XCTAssertEqual(matcher.outputHeight, first.height + 4)
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels,
                       try frame(offset: 0, height: 84, rowPeriod: 10).pixels)
    }

    func testRetinaScaleMatchesPixelsAndPreviewHasSameAspect() throws {
        let first = try frame(offset: 0, height: 100, width: 120)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 12, height: 100, width: 120)), .addedPixels(12))
        XCTAssertEqual(matcher.outputHeight, 112)
        XCTAssertEqual(matcher.preview.size, CGSize(width: 120, height: 112))
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels,
                       try frame(offset: 0, height: 112, width: 120).pixels)
    }

    func testChangedFrameSizeIsRejectedWithoutChangingOutput() throws {
        let first = try frame(offset: 0)
        var matcher = readyMatcher(initial: first)
        XCTAssertEqual(matcher.consume(try frame(offset: 8, width: 120)), .noMatch)
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels, first.pixels)
    }

    @MainActor func testCaptureUsesClickThroughBorderAndSeparateOutsidePreview() async throws {
        _ = NSApplication.shared
        let image = try frame(offset: 0).image
        let rect = CGRect(x: 100, y: 200, width: 400, height: 300)
        let controller = ScreenshotScrollWindowController(rect: rect, capture: { _, _ in image }, completed: { _ in })
        defer { controller.close() }
        let border = try XCTUnwrap(controller.window)
        XCTAssertFalse(border.hidesOnDeactivate, "在原应用滚动时边框不能消失")
        XCTAssertTrue(border.ignoresMouseEvents, "原应用必须仍能收到选区中的滚动")
        controller.sample(); await controller.sampling?.value
        let preview = try XCTUnwrap(previewScroller(in: controller).window)
        XCTAssertFalse(preview.frame.isEmpty)
        XCTAssertFalse(preview.frame.intersects(rect))
    }

    @MainActor func testPreviewViewportHidesOnUncertainLocationAndRestoresOnReturn() async throws {
        _ = NSApplication.shared
        var image = try frame(offset: 0).image
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 100, y: 100, width: 400, height: 300), capture: { _, _ in image }, completed: { _ in })
        defer { controller.close() }
        controller.sample(); await controller.sampling?.value
        let preview = try XCTUnwrap(previewScroller(in: controller).documentView as? ScreenshotScrollPreviewImage)
        XCTAssertEqual(preview.viewport, CGRect(x: 0, y: 0, width: 1, height: 1))
        for position in [30, 60, 90] {
            image = try frame(offset: position).image; controller.sample(); await controller.sampling?.value
        }
        XCTAssertEqual(try XCTUnwrap(preview.viewport).minY, 90.0/170, accuracy: 0.001)
        image = try frame(offset: 500, bright: true).image; controller.sample(); await controller.sampling?.value
        XCTAssertNil(preview.viewport)
        image = try frame(offset: 0).image; controller.sample(); await controller.sampling?.value
        XCTAssertEqual(try XCTUnwrap(preview.viewport).minY, 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(preview.viewportRect).height, preview.bounds.height * 80 / 170, accuracy: 0.001)
    }

    func testStreamBufferThinsInteriorDuringABurstAndDrainsInOrder() throws {
        let image = try frame(offset: 0).image
        let buffer = ScreenshotScrollFrameBuffer(byteBudget: 3 * image.bytesPerRow * image.height)
        for time in [1.0, 2, 3, 4] { buffer.offer(.init(image: image, time: time)) }
        buffer.finish()
        buffer.offer(.init(image: image, time: 5))
        XCTAssertEqual([buffer.pop()?.time, buffer.pop()?.time, buffer.pop()?.time], [1, 3, 4])
        XCTAssertNil(buffer.pop())
    }

    func testResetUsesLatestViewportAndSharingDiscardsFramesUntilResumed() throws {
        let image = try frame(offset: 0).image
        let buffer = ScreenshotScrollFrameBuffer()
        for time in [1.0, 2, 3] { buffer.offer(.init(image: image, time: time)) }
        buffer.restartFromLatest()
        XCTAssertEqual(buffer.pop()?.time, 3)
        XCTAssertNil(buffer.pop())
        buffer.setPaused(true)
        buffer.offer(.init(image: image, time: 4))
        buffer.restartFromLatest()
        XCTAssertNil(buffer.pop())
        buffer.setPaused(false)
        buffer.offer(.init(image: image, time: 5))
        XCTAssertEqual(buffer.pop()?.time, 5)
        buffer.finish(discard: true)
        XCTAssertNil(buffer.pop())
    }

    func testFractionalSelectionOnNegativeOriginDisplayAlignsToPhysicalPixels() {
        let region = ScreenshotScrollCaptureRegion(displayID: 9, viewport: CGRect(x: -221.75, y: -92.75, width: 106.5, height: 120.5),
                                                   displayFrame: CGRect(x: -1280, y: -300, width: 1280, height: 1024))
        XCTAssertEqual(region.sourceRect(pixelScale: 2), CGRect(x: 1058, y: 696, width: 107, height: 121))
    }

    @MainActor func testToolbarAndStatusShadowsPassMouseEventsAndAreExcludedFromCapture() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let source = ScrollFrameSourceMock { _ in }
        var excludedWindows: Set<CGWindowID> = []
        let controller = ScreenshotScrollWindowController(
            rect: CGRect(x: screen.frame.midX - 100, y: screen.frame.midY - 80, width: 200, height: 160),
            capture: { _, _ in XCTFail("Unexpected compatibility capture"); return nil },
            events: ScrollEventMock(), makeFrameSource: { _, windowIDs in
                excludedWindows = windowIDs
                return source
            }, completed: { _ in XCTFail("The cancelled session must not deliver an image") }
        )
        defer { controller.close() }
        controller.showWindow(nil)
        let panels = try XCTUnwrap(controller.window?.childWindows)
        let shadows = try ["scrollingScreenshotToolbar", "scrollingScreenshotStatus"].map { title in
            let panel = try XCTUnwrap(panels.first { $0.title == L10n.text(title) } as? ScreenshotEditorToolsPanel)
            let shadow = try XCTUnwrap(panel.toolbarShadow, title)
            XCTAssertTrue(shadow.ignoresMouseEvents)
            XCTAssertTrue(excludedWindows.contains(CGWindowID(shadow.windowNumber)), title)
            return shadow
        }

        controller.close()
        XCTAssertTrue(shadows.allSatisfy { !$0.isVisible })
    }

    /// CoreGraphics aborts on a corner radius wider than half a bar, so a bar still shrunk during layout must draw safely.
    @MainActor func testToolbarShadowDrawsBarsSmallerThanTheirCornerRadius() throws {
        _ = NSApplication.shared
        let panel = ScreenshotEditorToolsPanel(contentRect: CGRect(x: 100, y: 100, width: 200, height: 80),
                                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        defer { panel.close() }
        panel.installToolbarShadow()
        panel.updateToolbarShadow(bars: [
            ScreenshotToolbarShadowBar(frame: CGRect(x: 10, y: 10, width: 12, height: 40), cornerRadius: Design.ScreenshotEditor.toolbarRadius),
            ScreenshotToolbarShadowBar(frame: CGRect(x: 40, y: 10, width: 0, height: 0), cornerRadius: Design.ScreenshotEditor.toolbarRadius)
        ])
        let view = try XCTUnwrap(panel.toolbarShadow?.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)
    }

    func testRoundedRectRadiiNeverExceedHalfTheRectangle() {
        let cases: [(CGRect, CGSize)] = [
            (CGRect(x: 0, y: 0, width: 12, height: 40), CGSize(width: 14, height: 14)),
            (CGRect(x: 5, y: 5, width: 0, height: 0), CGSize(width: 14, height: 14)),
            (CGRect(x: 0, y: 0, width: 100, height: 40), CGSize(width: -3, height: 7)),
            (CGRect(x: 0, y: 0, width: 0.1 + 0.2, height: 10.3), CGSize(width: 0.15000000000000002, height: 5.15)),
            (CGRect(x: 0, y: 0, width: 100, height: 40), CGSize(width: CGFloat.nan, height: .infinity)),
            (.null, CGSize(width: 4, height: 4))
        ]
        for (rect, requested) in cases {
            let radii = RoundedRectPath.radii(requested, fitting: rect)
            XCTAssertTrue(radii.width >= 0 && radii.height >= 0, "\(rect) \(requested)")
            if !rect.isNull {
                XCTAssertLessThanOrEqual(2 * radii.width, rect.width, "\(rect) \(requested)")
                XCTAssertLessThanOrEqual(2 * radii.height, rect.height, "\(rect) \(requested)")
            }
        }
        XCTAssertEqual(RoundedRectPath.radii(CGSize(width: 7, height: 7), fitting: CGRect(x: 0, y: 0, width: 100, height: 24)),
                       CGSize(width: 7, height: 7))
        for invalid in [CGRect.null, .infinite, CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)] {
            XCTAssertTrue(RoundedRectPath.make(invalid, cornerRadius: 4).isEmpty, "\(invalid)")
        }
    }

    @MainActor func testStreamFinishDrainsPendingFramesAndIncludesTheFinalViewport() async throws {
        _ = NSApplication.shared
        let first = try frame(offset: 0, height: 160).image
        let bridge = try frame(offset: 70, height: 160).image
        let last = try frame(offset: 203, height: 160).image
        let expected = try frame(offset: 0, height: 363).pixels
        let started = expectation(description: "The first stream frames arrived")
        let finished = expectation(description: "Finish drained through the final frame")
        var frames: ScreenshotScrollFrameBuffer?
        let source = ScrollFrameSourceMock { buffer in
            frames = buffer
            buffer.offer(.init(image: first, time: 1))
            buffer.offer(.init(image: bridge, time: 2))
            started.fulfill()
        }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: screen.frame.midX - 50, y: screen.frame.midY - 80, width: 100, height: 160),
            capture: { _, _ in XCTFail("Stream finish must not replace the final streamed viewport"); return nil },
            captureBackground: { _, _ in nil }, events: ScrollEventMock(), makeFrameSource: { _, _ in source }) { output in
                let image = output.cgImage(forProposedRect: nil, context: nil, hints: nil)
                let actual = try? ScreenshotScrollFrame(image: XCTUnwrap(image)).pixels
                XCTAssertTrue(actual == expected)
                finished.fulfill()
            }
        defer { controller.close() }
        controller.showWindow(nil)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        frames?.offer(.init(image: last, time: 3))
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(source.stops, 1)
    }

    @MainActor func testFinishingAfterSharingCancellationAndResetCapturesTheStaticViewport() async throws {
        _ = NSApplication.shared
        let first = try frame(offset: 0).image
        let next = try frame(offset: 8).image
        let fresh = try frame(offset: 40, bright: true)
        let finished = expectation(description: "The current viewport is delivered after reset")
        let source = ScrollFrameSourceMock { buffer in
            buffer.offer(.init(image: first, time: 1))
            buffer.offer(.init(image: next, time: 2))
        }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        var captures = 0
        let controller = ScreenshotScrollWindowController(
            rect: CGRect(x: screen.frame.midX - 50, y: screen.frame.midY - 40, width: 100, height: 80),
            capture: { _, _ in captures += 1; return fresh.image },
            captureBackground: { _, _ in nil }, events: ScrollEventMock(),
            makeFrameSource: { _, _ in source }
        ) { output in
            let image = output.cgImage(forProposedRect: nil, context: nil, hints: nil)
            XCTAssertEqual(try? ScreenshotScrollFrame(image: XCTUnwrap(image)).pixels, fresh.pixels)
            finished.fulfill()
        }
        defer { controller.close() }
        controller.showWindow(nil)
        let status = try statusLabel(in: controller)
        let stitchedSize = "\(first.width) × 88 px"
        for _ in 0..<100 where !status.stringValue.contains(stitchedSize) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(status.stringValue.contains(stitchedSize), status.stringValue)

        controller.setSharingServiceActive(true)
        controller.setSharingServiceActive(false)
        controller.resetCapture()
        XCTAssertEqual(status.stringValue, L10n.text("captureResetStitchingWillStartFromThe"))
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(captures, 1)
    }

    @MainActor func testStreamFallbackKeepsPointSizeWhenCompatibilityFrameHasDifferentResolution() async throws {
        _ = NSApplication.shared
        let streamed = try frame(offset: 0, height: 160, width: 200).image
        let compatibility = try frame(offset: 0, height: 80, width: 100).image
        let fellBack = expectation(description: "The legacy backend took over")
        let finished = expectation(description: "The already captured image was exported")
        var fallbackCaptures = 0
        let source = ScrollFrameSourceMock { buffer in
            buffer.offer(.init(image: streamed, time: 1))
            buffer.finish(failed: true)
        }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: screen.frame.midX - 50, y: screen.frame.midY - 40, width: 100, height: 80),
            capture: { _, _ in
                fallbackCaptures += 1
                if fallbackCaptures == 1 { fellBack.fulfill() }
                return compatibility
            },
            captureBackground: { _, _ in nil }, events: ScrollEventMock(), makeFrameSource: { _, _ in source }) { output in
                XCTAssertEqual(output.size, CGSize(width: 100, height: 80))
                XCTAssertEqual(output.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width, streamed.width)
                finished.fulfill()
            }
        defer { controller.close() }
        controller.showWindow(nil)
        await fulfillment(of: [fellBack], timeout: 2)
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        await fulfillment(of: [finished], timeout: 2)
    }

    @MainActor func testLiveStreamStitchesAnAnimatedWindowWithCapturePanelsVisible() async throws {
        guard ProcessInfo.processInfo.environment["SEVEN_LIVE_SCROLL_TESTS"] == "1" else {
            throw XCTSkip("Enable the synthetic on-screen fixture explicitly with SEVEN_LIVE_SCROLL_TESTS=1")
        }
        _ = NSApplication.shared
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen Recording permission is required for the test runner") }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let backing = screen.backingScaleFactor
        let rect = CGRect(x: (screen.visibleFrame.midX - 240).rounded(), y: (screen.visibleFrame.midY - 130).rounded(), width: 480, height: 260)
        let fixturePixels = try frame(offset: 0, height: Int(800 * backing), width: Int(rect.width * backing)).image
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let document = try XCTUnwrap(fixturePixels.copy(colorSpace: colorSpace))
        let fixture = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        fixture.level = .floating
        fixture.colorSpace = .sRGB
        fixture.animationBehavior = .none
        fixture.contentView = ScrollScreenFixtureView(frame: CGRect(origin: .zero, size: rect.size), document: document, scale: backing)
        let view = try XCTUnwrap(fixture.contentView as? ScrollScreenFixtureView)
        fixture.orderFrontRegardless()

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let trace = try ScreenshotScrollTrace(directory: directory)
        var result: CGImage?
        let complete = expectation(description: "Live stream completed through the last synthetic viewport")
        let controller = ScreenshotScrollWindowController(rect: rect,
            capture: { _, _ in XCTFail("Unexpected switch away from ScreenCaptureKit"); return nil },
            captureBackground: { _, _ in nil }, diagnostics: trace, events: ScrollEventMock(),
            makeFrameSource: { ScreenshotScrollScreenStream(region: $0, excludedWindows: $1) }) { output in
                XCTAssertEqual(output.size, CGSize(width: rect.width, height: rect.height + 500))
                result = output.cgImage(forProposedRect: nil, context: nil, hints: nil)
                complete.fulfill()
            }
        defer {
            controller.close()
            fixture.close()
            try? FileManager.default.removeItem(at: directory)
        }
        try await Task.sleep(for: .milliseconds(200))
        controller.showWindow(nil)
        // Wait for the baseline and start-up, then translate the fixture at 60 updates/s and reverse once.
        try await Task.sleep(for: .milliseconds(450))
        for position in Array(stride(from: 0, through: 500, by: 20)) + Array(stride(from: 480, through: 420, by: -20)) {
            view.offset = CGFloat(position)
            try await Task.sleep(for: .milliseconds(position == 500 ? 85 : 17))
        }
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        await fulfillment(of: [complete], timeout: 4)
        let stitched = try XCTUnwrap(result)
        let available = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screenNumber = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
        let display = try XCTUnwrap(available.displays.first { $0.displayID == screenNumber.uint32Value })
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = ScreenshotScrollCaptureRegion(displayID: display.displayID, viewport: rect, displayFrame: screen.frame)
            .sourceRect(pixelScale: CGFloat(filter.pointPixelScale))
        configuration.captureResolution = .best
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        configuration.width = Int(rect.width * backing)
        configuration.height = Int(rect.height * backing)
        var matchedPixels = 0, comparedPixels = 0
        for position in [0, 250, 500] {
            view.offset = CGFloat(position)
            try await Task.sleep(for: .milliseconds(50))
            let expected = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            let actual = try XCTUnwrap(stitched.cropping(to: CGRect(x: 0, y: Int(CGFloat(position) * backing), width: expected.width, height: expected.height)))
            let captured = try ScreenshotScrollFrame(image: actual)
            let reference = try ScreenshotScrollFrame(image: expected)
            guard captured.width == reference.width, captured.height == reference.height else {
                XCTFail("The stitched image must include the full viewport at \(position)")
                return
            }
            for i in stride(from: 0, to: reference.pixels.count, by: 4) {
                if (0..<3).allSatisfy({ abs(Int(captured.pixels[i + $0]) - Int(reference.pixels[i + $0])) <= 3 }) {
                    matchedPixels += 1
                }
            }
            comparedPixels += reference.width * reference.height
        }
        let agreement = Double(matchedPixels) / Double(comparedPixels)
        XCTAssertGreaterThan(agreement, 0.99)
        print(String(format: "Live scroll: %.3f%% of pixels match the reference screen captures (RGB tolerance 3)", agreement * 100))
        let data = try String(contentsOf: trace.fileURL, encoding: .utf8)
        let entries = try data.split(separator: "\n").map { try JSONDecoder().decode(ScreenshotScrollTrace.Entry.self, from: Data($0.utf8)) }
        let times = entries.filter { $0.kind == .frameReceived }.map(\.time).sorted()
        let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
        let presentations = entries.filter { $0.kind == .previewPresented }.compactMap(\.elapsedMS).sorted()
        XCTAssertGreaterThan(times.count, 14)
        XCTAssertFalse(presentations.isEmpty)
        if !gaps.isEmpty, !presentations.isEmpty {
            func p95(_ values: [Double]) -> Double { values[Int(ceil(Double(values.count) * 0.95)) - 1] }
            let processed = entries.filter { $0.kind == .sampleFinished }.compactMap(\.elapsedMS).sorted()
            let fallbackMatches = entries.compactMap(\.match).filter { ($0.stages ?? 0) > 0 }.count
            print(String(format: "Live scroll: %d frames, %d drops, %d staged matches, p95 frame gap %.1f ms, p95 processed %.1f ms, p95 preview %.1f ms",
                         times.count, entries.compactMap(\.droppedFrames).reduce(0, +), fallbackMatches, p95(gaps), p95(processed), p95(presentations)))
        }
    }

    @MainActor func testFinishingConsumesFinalCaptureBeforeReturningImage() async throws {
        _ = NSApplication.shared
        let image = try frame(offset: 0).image
        var captures = 0
        let finished = expectation(description: "完成后交付最终长图")
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 0, y: 0, width: 100, height: 80), capture: { _, _ in
            captures += 1
            return image
        }) { output in
            XCTAssertEqual(output.size, CGSize(width: 100, height: 80))
            finished.fulfill()
        }
        defer { controller.close() }
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        await fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(captures, 2, "最终内容采样一次，背景另采一次，始终排除采集控件")
    }

    @MainActor func testDeliveryButtonsKeepLongCaptureToolbarAlignedAfterItWidens() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first).frame
        let selection = CGRect(x: screen.minX + screen.width * 0.12, y: screen.minY + screen.height * 0.22,
                               width: screen.width * 0.52, height: screen.height * 0.42).integral
        let bitmap = try frame(offset: 0).image
        let controller = ScreenshotScrollWindowController(rect: selection, capture: { _, _ in bitmap }) { _ in }
        let coordinator = ScreenshotDeliveryCoordinator()
        defer { controller.close(); coordinator.cancel() }
        let toolbar = try XCTUnwrap(controller.window?.childWindows?.first {
            $0.contentView is ScreenshotEditorToolbar
        })
        let original = toolbar.frame
        let targets = (1...3).map { number in
            ScreenshotDeliveryTarget(identity: .init(bundleID: "com.example.app\(number)", pid: pid_t(number), launched: nil),
                                     name: "Example \(number)", icon: NSImage(), isRunning: { true }, activate: {})
        }
        controller.configureDelivery(targets, coordinator: coordinator)

        XCTAssertGreaterThan(toolbar.frame.width, original.width)
        XCTAssertEqual(toolbar.frame.maxX, selection.maxX, accuracy: 0.5)
        XCTAssertEqual(toolbar.frame.maxY, selection.minY - Design.Space.s, accuracy: 0.5)

        let drag = try XCTUnwrap(capturePanelViews(in: controller).compactMap { $0 as? ScreenshotToolbarDragButton }.first)
        drag.onDragBegan?()
        drag.onDrag?(CGSize(width: 60, height: 48))
        drag.onDragEnded?()
        let dragged = toolbar.frame
        XCTAssertNotEqual(dragged.maxX, selection.maxX)
        controller.configureDelivery([], coordinator: coordinator)
        XCTAssertEqual(toolbar.frame.minX, dragged.minX, accuracy: 0.5)
        XCTAssertEqual(toolbar.frame.maxY, dragged.maxY, accuracy: 0.5)
    }

    @MainActor func testDeliveryButtonFinishesLongCaptureWithItsOriginalTarget() async throws {
        _ = NSApplication.shared
        let image = try frame(offset: 0).image
        let coordinator = ScreenshotDeliveryCoordinator()
        let target = ScreenshotDeliveryTarget(
            identity: .init(bundleID: "com.example.destination", pid: 42, launched: nil),
            name: "Example", icon: NSImage(), isRunning: { true }, activate: {}
        )
        let completed = expectation(description: "stitched image is ready for delivery")
        let controller = ScreenshotScrollWindowController(
            rect: CGRect(x: 100, y: 100, width: 420, height: 300), capture: { _, _ in image }
        ) { output in
            XCTAssertNotNil(output.screenshotBands)
            completed.fulfill()
        }
        defer { controller.close(); coordinator.cancel() }
        controller.configureDelivery([target], coordinator: coordinator)
        let group = try XCTUnwrap(capturePanelViews(in: controller).compactMap { $0 as? ScreenshotDeliveryButtons }.first)
        let button = try XCTUnwrap(group.arrangedSubviews.first as? NSButton)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
        await fulfillment(of: [completed], timeout: 1)
        guard case .deliver(let request) = controller.outputAction else {
            return XCTFail("Expected delivery after finishing the captured content")
        }
        XCTAssertEqual(request.target.identity, target.identity)
    }

    @MainActor func testCopyingWithoutAnyCapturedFrameClosesAndReportsTheFailure() async throws {
        _ = NSApplication.shared
        let delivered = expectation(description: "没有帧时不能交付空图")
        delivered.isInverted = true
        let reported = expectation(description: "界面已收起时用提示框报告失败")
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 0, y: 0, width: 100, height: 80), capture: { _, _ in nil }) { _ in
            delivered.fulfill()
        }
        controller.presentUnavailableScreenshot = { reported.fulfill() }
        defer { controller.close() }
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("copyImage"), to: controller, from: nil))
        await fulfillment(of: [reported, delivered], timeout: 1)
        XCTAssertFalse(controller.isCapturing)
    }

    @MainActor func testFinishingWithoutAnyCapturedFrameShowsFailureAndKeepsCancelAvailable() async throws {
        _ = NSApplication.shared
        let delivered = expectation(description: "没有帧时不能交付空图")
        delivered.isInverted = true
        var captures = 0
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 0, y: 0, width: 100, height: 80), capture: { _, _ in
            captures += 1
            return nil
        }) { _ in delivered.fulfill() }
        defer { controller.close() }
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        await fulfillment(of: [delivered], timeout: 0.1)
        let views = capturePanelViews(in: controller)
        XCTAssertEqual(try statusLabel(in: controller).stringValue, L10n.text("noScreenshotIsAvailableExitAndSelect"))
        let buttons = views.compactMap { $0 as? NSButton }
        let copy = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("copyImage") })
        let cancel = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("cancelCapture") })
        XCTAssertFalse(copy.isEnabled)
        XCTAssertTrue(cancel.isEnabled)
        let window = try XCTUnwrap(controller.window)
        window.orderFrontRegardless()
        XCTAssertTrue(window.isVisible)
        cancel.performClick(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(captures, 1)
    }

    @MainActor func testClosingWhileFinishingPreventsLateDelivery() async throws {
        _ = NSApplication.shared
        let image = try frame(offset: 0).image
        var captures = 0
        let delivered = expectation(description: "关闭后不再弹出编辑器")
        delivered.isInverted = true
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 0, y: 0, width: 100, height: 80), capture: { _, _ in
            captures += 1
            return image
        }) { _ in delivered.fulfill() }
        defer { controller.close() }
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        await fulfillment(of: [delivered], timeout: 0.1)
        XCTAssertEqual(captures, 0, "取消完成任务后不能再捕获屏幕")
    }

    func testStatusIsAnchoredTopLeftAndPreviewAvoidsBothPanels() throws {
        let screen = CGRect(x: -1200, y: 100, width: 1200, height: 900)
        let selection = CGRect(x: -1000, y: 300, width: 600, height: 450)
        let size = CGSize(width: 250, height: Design.ScreenshotEditor.sizeToolbarHeight)
        let status = ScreenshotScrollLayout.statusRect(size: size, selection: selection, screen: screen)
        XCTAssertEqual(status.minX, selection.minX)
        XCTAssertEqual(status.minY, selection.maxY + Design.Space.s)
        let topSelection = CGRect(x: -1000, y: 300, width: 600, height: 690)
        let inside = ScreenshotScrollLayout.statusRect(size: size, selection: topSelection, screen: screen)
        XCTAssertEqual(inside.maxY, topSelection.maxY - Design.Space.s)
        XCTAssertTrue(screen.contains(inside))
        let tool = CGRect(x: -700, y: 250, width: 300, height: 40)
        let space = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: selection, screen: screen, visibleScreen: screen, avoiding: tool, alsoAvoiding: status))
        XCTAssertFalse(space.intersects(status)); XCTAssertFalse(space.intersects(tool))
    }

    func testPreviewHeightUsesSelectionOnlyWhenItExceedsTheOldLimit() throws {
        let screen = CGRect(x: -1400, y: 100, width: 1440, height: 1100)
        let shortSelection = CGRect(x: -1320, y: 400, width: 800, height: 450)
        let tallSelection = CGRect(x: -1320, y: 200, width: 800, height: 840)
        let oldLimit = Design.ScreenshotScroll.previewHeight + 2 * Design.Space.s

        let shortSpace = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: shortSelection, screen: screen, visibleScreen: screen))
        let tallSpace = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: tallSelection, screen: screen, visibleScreen: screen))
        XCTAssertEqual(shortSpace.height, oldLimit)
        XCTAssertEqual(tallSpace.height, tallSelection.height)
        XCTAssertEqual(tallSpace.minX, tallSelection.maxX + Design.Space.s)

        let tallImage = CGSize(width: 200, height: 3000)
        let panel = try XCTUnwrap(ScreenshotScrollLayout.previewRect(imageSize: tallImage, within: tallSpace, beside: tallSelection))
        XCTAssertEqual(panel.height, tallSelection.height, "预览框不超过选区高度")

        let lessRoom = CGRect(x: -1400, y: 100, width: 1440, height: 780)
        let constrainedSpace = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: tallSelection, screen: lessRoom, visibleScreen: lessRoom))
        XCTAssertTrue(lessRoom.contains(constrainedSpace))
        XCTAssertLessThan(constrainedSpace.height, tallSelection.height)
    }

    func testRightPreviewKeepsTopEdgeAlignedAsItGrows() throws {
        let screen = CGRect(x: -1440, y: 100, width: 1440, height: 1000)
        let selection = CGRect(x: -1360, y: 260, width: 800, height: 840)
        let visibleScreen = CGRect(x: screen.minX, y: screen.minY + 70, width: screen.width, height: screen.height - 100)
        let space = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: selection, screen: screen, visibleScreen: visibleScreen))
        let short = try XCTUnwrap(ScreenshotScrollLayout.previewRect(
            imageSize: CGSize(width: 200, height: 120), within: space, beside: selection
        ))
        let tall = try XCTUnwrap(ScreenshotScrollLayout.previewRect(
            imageSize: CGSize(width: 200, height: 3000), within: space, beside: selection
        ))

        XCTAssertEqual(short.minX, selection.maxX + Design.Space.s)
        XCTAssertEqual(short.maxY, selection.maxY)
        XCTAssertEqual(tall.maxY, selection.maxY)
        XCTAssertEqual(tall.minY, selection.minY)
        XCTAssertLessThan(short.height, tall.height)
    }

    func testRightPreviewStopsAtDisplayBottomWithoutMovingItsTopEdge() throws {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 1000)
        let selection = CGRect(x: 80, y: 80, width: 800, height: 270)
        let visibleScreen = CGRect(x: screen.minX, y: screen.minY + 70, width: screen.width, height: screen.height - 100)
        let space = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: selection, screen: screen, visibleScreen: visibleScreen))
        let panel = try XCTUnwrap(ScreenshotScrollLayout.previewRect(
            imageSize: CGSize(width: 200, height: 3000), within: space, beside: selection
        ))

        XCTAssertEqual(panel.minX, selection.maxX + Design.Space.s)
        XCTAssertEqual(panel.maxY, selection.maxY)
        XCTAssertEqual(panel.minY, screen.minY)
    }

    @MainActor func testEditorKeepsItsOverlayUntilScrollCaptureIsVisible() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let selection = CGRect(x: screen.visibleFrame.midX - 50, y: screen.visibleFrame.midY - 40, width: 100, height: 80)
        let image = NSImage(cgImage: try frame(offset: 0).image, size: selection.size)
        let editor = ScreenshotEditorWindowController(
            image: image, context: .centered(.init(screenFrame: screen.frame, background: nil, placement: selection)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        let app = AppDelegate()
        defer { app.scrollCapture?.close(); editor.close() }
        app.configureScreenshotEditor(editor, source: .screenshot, captureRect: selection)
        app.presentScreenshotEditor(editor)
        let editorWindow = try XCTUnwrap(editor.window)
        XCTAssertTrue(editorWindow.isVisible)
        var captureVisibleWhenEditingEnded = false
        editor.onEditingEnded = {
            captureVisibleWhenEditingEnded = app.scrollCapture?.window?.isVisible == true
        }

        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("scrollImage"), to: editor, from: nil))
        XCTAssertTrue(captureVisibleWhenEditingEnded, "编辑覆盖层退出时，长截图覆盖层必须已经显示")
        XCTAssertFalse(editorWindow.isVisible)
        XCTAssertTrue(app.scrollCapture?.window?.isVisible == true)
    }

    @MainActor func testIncompleteScrollCaptureHandoffClosesTheReplacementAndKeepsEditor() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let selection = CGRect(x: screen.visibleFrame.midX - 50, y: screen.visibleFrame.midY - 40, width: 100, height: 80)
        let image = NSImage(cgImage: try frame(offset: 0).image, size: selection.size)
        let editor = ScreenshotEditorWindowController(
            image: image, context: .centered(.init(screenFrame: screen.frame, background: nil, placement: selection)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        let capture = ScreenshotScrollWindowController(rect: selection, capture: { _, _ in nil }, completed: { _ in })
        let app = AppDelegate()
        defer { capture.close(); editor.close() }
        app.presentScreenshotEditor(editor)
        app.scrollCapture = capture
        XCTAssertFalse(try XCTUnwrap(capture.window).isVisible)

        app.completeScrollCaptureHandoff(from: editor)

        XCTAssertNil(app.scrollCapture)
        XCTAssertFalse(capture.isCapturing)
        XCTAssertTrue(try XCTUnwrap(editor.window).isVisible)
    }

    func testPreviewFitsOutsideSelectionOnOffsetDisplay() throws {
        let screen = CGRect(x: -1200, y: 300, width: 1200, height: 900)
        for region in [CGRect(x: -1100, y: 500, width: 700, height: 500), CGRect(x: -800, y: 500, width: 700, height: 500)] {
            let preview = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: region, screen: screen, visibleScreen: screen))
            XCTAssertTrue(screen.contains(preview)); XCTAssertFalse(region.intersects(preview))
        }
        let inside = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside:screen,screen:screen, visibleScreen: screen))
        XCTAssertTrue(screen.contains(inside), "全屏选区没有外部空间时，预览贴入选区并限制在屏幕内")
    }

    @MainActor func testLongImageEditsCenteredInOverlayWithoutLosingOutputPixels() throws {
        _ = NSApplication.shared
        let cg = try frame(offset: 0, height: 1800, width: 200).image
        let image = NSImage(cgImage: cg, size: CGSize(width: 100, height: 900))
        let screen = CGRect(x: -1200, y: 300, width: 1200, height: 800)
        let editor = ScreenshotEditorWindowController(image: image, context: .centered(.init(screenFrame: screen, background: nil)), preferences: ScreenshotToolPreferences())
        defer { editor.close() }
        let window = try XCTUnwrap(editor.window)
        let canvas = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        XCTAssertEqual(window.frame, screen)
        XCTAssertEqual(canvas.frame.midX, screen.width/2, accuracy: 0.01)
        XCTAssertEqual(canvas.frame.midY, screen.height/2, accuracy: 0.01)
        XCTAssertLessThan(canvas.frame.height, screen.height)
        let output = try XCTUnwrap(canvas.renderedImage().cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(output.width, 200); XCTAssertEqual(output.height, 1800)
    }
    @MainActor func testResetReplacesAccumulatedImageAndThumbnailWithoutOldWrites() async throws {
        _ = NSApplication.shared
        var current = try frame(offset: 0).image
        let fresh = try frame(offset: 40, bright: true).image
        let done = expectation(description: "重置后交付当前新画面")
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 0, y: 0, width: 100, height: 80), capture: { _, _ in current }, captureBackground: { _, _ in nil }) { output in
            let image = output.cgImage(forProposedRect: nil, context: nil, hints: nil)
            XCTAssertEqual(try? ScreenshotScrollFrame(image: XCTUnwrap(image)).pixels, try? ScreenshotScrollFrame(image: fresh).pixels)
            done.fulfill()
        }
        defer { controller.close() }
        controller.sample(); await controller.sampling?.value
        current = try frame(offset: 8).image
        controller.sample(); await controller.sampling?.value
        let thumbnail = try XCTUnwrap(previewScroller(in: controller).documentView as? ScreenshotScrollPreviewImage)
        let previousSize = try XCTUnwrap(thumbnail.content).size
        current = fresh
        controller.resetCapture(); await controller.sampling?.value
        let resetSize = try XCTUnwrap(thumbnail.content).size
        XCTAssertGreaterThan(previousSize.height, resetSize.height)
        XCTAssertEqual(resetSize, CGSize(width: fresh.width, height: fresh.height))
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("editImage"), to: controller, from: nil))
        await fulfillment(of: [done], timeout: 2)
    }

    @MainActor func testReturningToExactLastGoodFrameClearsRecoveryMessage() async throws {
        _ = NSApplication.shared
        let first = try frame(offset: 0).image
        var current = first
        let controller = ScreenshotScrollWindowController(rect: CGRect(x: 0, y: 0, width: 100, height: 80), capture: { _, _ in current }, completed: { _ in })
        defer { controller.close() }
        controller.sample(); await controller.sampling?.value
        current = try frame(offset: 500, bright: true).image
        controller.sample(); await controller.sampling?.value
        let preview = try XCTUnwrap(previewScroller(in: controller).documentView as? ScreenshotScrollPreviewImage)
        let label = try statusLabel(in: controller)
        XCTAssertNil(preview.viewport)
        XCTAssertEqual(label.stringValue, L10n.text("findingTheOverlapYourCaptureIsSafe"))
        current = first; controller.sample(); await controller.sampling?.value
        XCTAssertNotNil(preview.viewport)
        XCTAssertEqual(label.stringValue, L10n.text("foundTheSeamYouCanContinueScrolling"))
    }
    func testFadingScrollbarDoesNotHideTheRealOverlapBelowStickyHeader() throws {
        let first = try frame(offset: 0, height: 160, width: 160, top: 32, bottom: 10)
        var matcher = ScreenshotScrollMatcher(initial: first)
        let next = try frame(offset: 12, height: 160, width: 160, top: 32, bottom: 10, scrollbar: true)
        XCTAssertEqual(matcher.consume(next), .addedPixels(12))
        XCTAssertEqual(matcher.outputHeight, 172)
    }

    func testPreviewDrawsAVisibleRangeAcrossStitchedStrips() throws {
        let width = 100, height = 80
        var matcher = ScreenshotScrollMatcher(initial: try frame(offset: 0, height: height, width: width))
        for offset in [24, 48, 72] {
            XCTAssertEqual(matcher.consume(try frame(offset: offset, height: height, width: width)), .addedPixels(24))
        }
        let clipTop = 61, clipHeight = 38
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: clipHeight, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(clipTop + clipHeight - matcher.outputHeight))
        matcher.preview.draw(in: context, rows: CGFloat(clipTop)..<CGFloat(clipTop + clipHeight))
        let visible = try ScreenshotScrollFrame(image: XCTUnwrap(context.makeImage()))
        XCTAssertEqual(visible.pixels, try frame(offset: clipTop, height: clipHeight, width: width).pixels)
    }

    func testPreviewChangesAspectAndStaysInsideEveryScreenEdgeAndAwayFromToolbar() throws {
        let screen = CGRect(x: -1400, y: -500, width: 1400, height: 900)
        let selections = [
            CGRect(x: -1380,y: -480,width: 800,height: 500),
            CGRect(x: -820,y: -480,width: 800,height: 500),
            CGRect(x: -1100,y: -150,width: 800,height: 500),
            CGRect(x: -1100,y: -480,width: 800,height: 500)
        ]
        for selection in selections {
            let toolbar = CGRect(x: selection.maxX-300,y: selection.minY-70,width: 300,height: 60)
            let space = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: selection, screen: screen, visibleScreen: screen, avoiding: toolbar))
            for size in [CGSize(width: 200,height: 100),CGSize(width: 200,height: 400),CGSize(width: 200,height: 3000)] {
                let panel = try XCTUnwrap(ScreenshotScrollLayout.previewRect(imageSize: size, within: space, beside: selection))
                XCTAssertTrue(screen.contains(panel)); XCTAssertFalse(selection.intersects(panel))
                XCTAssertFalse(toolbar.intersects(panel))
                let content = panel.insetBy(dx: Design.Space.s,dy: Design.Space.s)
                XCTAssertLessThanOrEqual(content.height,content.width*size.height/size.width+0.001)
            }
        }
        let selection = selections[0]
        let space = try XCTUnwrap(ScreenshotScrollLayout.previewSpace(outside: selection, screen: screen, visibleScreen: screen))
        let first = try XCTUnwrap(ScreenshotScrollLayout.previewRect(imageSize: CGSize(width: 200,height: 100),within:space,beside:selection))
        let longer = try XCTUnwrap(ScreenshotScrollLayout.previewRect(imageSize: CGSize(width: 200,height: 300),within:space,beside:selection))
        XCTAssertGreaterThan(longer.height,first.height)
        let tallest = try XCTUnwrap(ScreenshotScrollLayout.previewRect(imageSize: CGSize(width: 200,height: 3000),within:space,beside:selection))
        XCTAssertTrue(space.contains(tallest))
    }

    @MainActor func testSamplingPreservesFullScreenPreviewReadingPosition() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first).frame
        let tall = try frame(offset:0,height:2400,width:100).image
        let controller = ScreenshotScrollWindowController(rect:screen,capture:{_,_ in tall},completed:{_ in})
        defer {controller.close()}
        controller.sample(); await controller.sampling?.value
        let scroller = try previewScroller(in: controller)
        let panel = try XCTUnwrap(scroller.window)
        let document = try XCTUnwrap(scroller.documentView)
        XCTAssertTrue(screen.contains(panel.frame))
        XCTAssertGreaterThan(document.frame.height,scroller.contentSize.height)
        XCTAssertFalse(panel.ignoresMouseEvents, "预览必须能单独滚动查看")
        scroller.contentView.scroll(to:CGPoint(x:0,y:200))
        controller.sample(); await controller.sampling?.value
        XCTAssertEqual(scroller.contentView.bounds.minY,200,accuracy:0.01, "静止采样不能反复抢回用户预览位置")
        let tools = try XCTUnwrap(controller.window?.childWindows?.first { $0.contentView is ScreenshotEditorToolbar })
        XCTAssertFalse(panel.frame.intersects(tools.frame))
    }

    @MainActor
    private func capturePanelViews(in controller: ScreenshotScrollWindowController) -> [NSView] {
        (controller.window?.childWindows ?? []).compactMap(\.contentView).flatMap { [$0] + screenshotDescendants(of: $0) }
    }

    @MainActor
    private func previewScroller(in controller: ScreenshotScrollWindowController) throws -> NSScrollView {
        try XCTUnwrap(capturePanelViews(in: controller).compactMap { $0 as? NSScrollView }
            .first { $0.documentView is ScreenshotScrollPreviewImage })
    }

    @MainActor
    private func statusLabel(in controller: ScreenshotScrollWindowController) throws -> NSTextField {
        try XCTUnwrap(capturePanelViews(in: controller).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityLabel() == L10n.text("scrollingScreenshotStatus") })
    }
}
