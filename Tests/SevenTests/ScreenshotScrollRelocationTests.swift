import CoreGraphics
import XCTest
@testable import Seven

/// Feeds repeat the same avatar and action rows on every card, so an unrelated viewport can share a few rows with a collected one.
final class ScreenshotScrollRelocationTests: XCTestCase {
    func testAnUnseenViewportThatSharesOnlyACardBarIsNotTakenForACollectedOne() throws {
        let feed = Feed()
        var matcher = try feed.capture(through: 900)
        // Content the capture has never seen, with the same card bar at several places in the viewport.
        for row in [150, 16, 40, 230, 260] {
            let unseen = try feed.frame { x, y in y >= row && y < row + feed.barHeight ? feed.bar(x, y - row) : feed.text(x, y + 40_000) }
            XCTAssertEqual(matcher.consume(unseen), .noMatch, "card bar at row \(row)")
            XCTAssertEqual(matcher.position, 900)
        }
        XCTAssertEqual(matcher.outputHeight, feed.viewport + 900)
        XCTAssertEqual(matcher.consume(try feed.frame(at: 980)), .addedPixels(80))
        try feed.assertMatchesDocument(matcher.image, through: 980)
    }

    func testReturningToACollectedViewportStillRelocatesWithAndWithoutPlayingMedia() throws {
        let feed = Feed()
        for (target, media) in [(130, false), (130, true), (520, true), (60, false)] {
            var matcher = try feed.capture(through: 900)
            let frame = try feed.frame(at: target, media: media ? 100..<235 : nil, tick: 1)
            XCTAssertEqual(matcher.consume(frame), .movedWithinRange, "target \(target), media \(media)")
            XCTAssertEqual(matcher.position, target, "target \(target), media \(media)")
            XCTAssertEqual(matcher.outputHeight, feed.viewport + 900)
        }
    }

    func testMediaPlayingInAStillFeedIsNotScrollingAndDoesNotRelocate() throws {
        let feed = Feed()
        var matcher = try feed.capture(through: 900)
        for tick in 1...4 {
            XCTAssertEqual(matcher.consume(try feed.frame(at: 900, media: 60..<210, tick: tick)), .unchanged, "tick \(tick)")
            XCTAssertEqual(matcher.position, 900)
        }
        var previous = 900
        for (index, offset) in [960, 1_040, 1_120].enumerated() {
            let shift = offset - 900
            let media = max(0, 60 - shift)..<max(0, 210 - shift)
            XCTAssertEqual(matcher.consume(try feed.frame(at: offset, media: media, tick: 5 + index)), .addedPixels(offset - previous), "offset \(offset)")
            previous = offset
        }
        XCTAssertEqual(matcher.position, 1_120)
        XCTAssertEqual(matcher.outputHeight, feed.viewport + 1_120)
    }

    func testRowsWithoutTextureOrTooFewOfThemAreNoEvidenceOfACollectedViewport() {
        let width = 64, height = 96
        let blank = [UInt8](repeating: 250, count: width * height)
        XCTAssertFalse(ScreenshotScrollAgreement(old: blank, new: blank, width: width, height: height, offset: 12, margins: (0, 0)).accepted)
        var sparse = blank
        for y in [30, 31, 32] { for x in 0..<width { sparse[y * width + x] = UInt8(40 + x * 3) } }
        var shifted = blank
        for y in [42, 43, 44] { for x in 0..<width { shifted[y * width + x] = UInt8(40 + x * 3) } }
        XCTAssertFalse(ScreenshotScrollAgreement(old: sparse, new: shifted, width: width, height: height, offset: 12, margins: (0, 0)).accepted)
    }

    func testACardBarAtTheEdgeOfAShortOverlapIsNotEnoughEvidence() throws {
        let feed = Feed()
        let collected = try feed.frame(at: 200), live = try feed.frame(at: 900)
        let row = 260
        let unseen = try feed.frame { x, y in y >= row && y < row + feed.barHeight ? feed.bar(x, y - row) : feed.text(x, y + 40_000) }
        let margins = ScreenshotScrollAgreement.fixedMargins(live.gray, unseen.gray, width: live.grayWidth, height: live.height)
        // Viewport 200 shows the bar at rows 50..<90; the unseen frame shows it at 260..<300.
        let agreement = ScreenshotScrollAgreement(old: collected.gray, new: unseen.gray, width: live.grayWidth, height: live.height,
                                                  offset: 210, margins: margins)
        XCTAssertFalse(agreement.accepted)
    }

    func testReturningToACollectedViewportBesideAFixedSidebarStillRelocates() throws {
        let feed = Feed(sidebar: true)
        for target in [130, 470] {
            var matcher = try feed.capture(through: 900)
            XCTAssertEqual(matcher.consume(try feed.frame(at: target)), .movedWithinRange, "target \(target)")
            XCTAssertEqual(matcher.position, target)
        }
    }

    func testAJumpPastUncollectedContentBelowABarThatOnceScrolledIsNotTakenForPlayingMedia() throws {
        let feed = Feed(sparse: true, bar: 60)
        // The bar changes while the page starts scrolling, then stays put, as a header that shrinks on scroll does.
        var matcher = ScreenshotScrollMatcher(initial: try feed.frame(at: 0, barStyle: 0))
        XCTAssertEqual(matcher.consume(try feed.frame(at: 100, barStyle: 1)), .addedPixels(100))
        for offset in stride(from: 200, through: 900, by: 100) {
            XCTAssertEqual(matcher.consume(try feed.frame(at: offset, barStyle: 1)), .addedPixels(100), "offset \(offset)")
        }
        XCTAssertNotEqual(matcher.consume(try feed.frame(at: 3_000, barStyle: 1)), .unchanged)
        XCTAssertNotEqual(matcher.consume(try feed.frame(at: 3_080, barStyle: 1)), .addedPixels(80))
        XCTAssertEqual(matcher.outputHeight, feed.viewport + 900)
    }

    private struct Feed {
        let width = 240, viewport = 300, barHeight = 40
        var header = 16
        /// A fixed sidebar beside the feed, at the left `sidebarWidth` columns.
        var sidebar = false
        let sidebarWidth = 60
        /// Text only on every fifth line, as a sparse page shows.
        var sparse = false

        init(sidebar: Bool = false, sparse: Bool = false, bar: Int = 16) {
            self.sidebar = sidebar; self.sparse = sparse; header = bar
        }
        /// The card bar sits at these document rows; frames after 250 never show it.
        let barRows = 250

        func capture(through end: Int) throws -> ScreenshotScrollMatcher {
            var matcher = ScreenshotScrollMatcher(initial: try frame(at: 0))
            for offset in stride(from: 100, through: end, by: 100) {
                XCTAssertEqual(matcher.consume(try frame(at: offset)), .addedPixels(100), "offset \(offset)")
            }
            return matcher
        }

        func frame(at position: Int, media: Range<Int>? = nil, tick: Int = 0, barStyle: Int = 0) throws -> ScreenshotScrollFrame {
            try frame(barStyle: barStyle) { x, y in
                if let media, media.contains(y), x >= 12, x < 228 { return UInt8(40 + (tick * 53) % 170) }
                return document(x, y + position)
            }
        }

        func frame(barStyle: Int = 0, _ body: (Int, Int) -> UInt8) throws -> ScreenshotScrollFrame {
            var pixels = [UInt8](repeating: 255, count: width * viewport * 4)
            for y in 0..<viewport {
                for x in 0..<width {
                    let value = y < header ? shade(x, y, 7 + barStyle) : sidebar && x < sidebarWidth ? shade(x, y, 11) : body(x, y)
                    let index = (y * width + x) * 4
                    pixels[index] = value
                    pixels[index + 1] = value
                    pixels[index + 2] = value
                }
            }
            let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
            let image = try XCTUnwrap(CGImage(width: width, height: viewport, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(alpha: .premultipliedLast, byteOrder: .order32Big),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            return try ScreenshotScrollFrame(image: image)
        }

        func document(_ x: Int, _ y: Int) -> UInt8 {
            y >= barRows && y < barRows + barHeight ? bar(x, y - barRows) : text(x, y)
        }

        /// The avatar and the action icons are identical on every card.
        func bar(_ x: Int, _ row: Int) -> UInt8 {
            row > 3 && (x < 52 || (x >= 64 && x < 228 && x % 40 < 24)) ? shade(x, row, 1) : 250
        }

        func text(_ x: Int, _ y: Int) -> UInt8 {
            y % 13 < (sparse ? 2 : 8) && x >= 12 && x < 228 - (y / 13 * 11) % 60 ? shade(x / 3, y, 3) : 250
        }

        func assertMatchesDocument(_ image: CGImage?, through end: Int, file: StaticString = #filePath, line: UInt = #line) throws {
            let output = try ScreenshotScrollFrame(image: XCTUnwrap(image, file: file, line: line))
            XCTAssertEqual(output.height, viewport + end, file: file, line: line)
            let pixels = output.pixels
            var wrong = 0
            for y in header..<output.height { for x in (sidebar ? sidebarWidth : 0)..<width where pixels[(y * width + x) * 4] != document(x, y) { wrong += 1 } }
            XCTAssertEqual(wrong, 0, "Stitched rows must come from their own document rows", file: file, line: line)
        }

        private func shade(_ x: Int, _ y: Int, _ salt: Int) -> UInt8 {
            var seed = UInt32(truncatingIfNeeded: x * 29_239 + y * 19_901 + salt * 10_873)
            seed = (seed ^ (seed >> 13)) &* 2_654_435_761
            return UInt8(25 + ((seed >> 24) % 192))
        }
    }
}
