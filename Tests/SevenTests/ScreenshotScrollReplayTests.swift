import CoreGraphics
import XCTest
@testable import Seven

final class ScreenshotScrollReplayTests: XCTestCase {
    func testVariedFastScrollTrajectoriesMatchKnownDocumentPixels() throws {
        let width = 120, viewport = 160, header = 12, footer = 8
        let rowBytes = width * 4
        for fixture in Fixture.allCases {
            let document = fixture.document(width: width, height: 820)
            func image(_ position: Int, height: Int) throws -> ScreenshotScrollFrame {
                let start = (position + header) * rowBytes
                let end = (position + height - footer) * rowBytes
                let bytes = document.prefix(header * rowBytes) + document[start..<end] + document.suffix(footer * rowBytes)
                let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
                let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(alpha: .premultipliedLast, byteOrder: .order32Big),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
                return try ScreenshotScrollFrame(image: image)
            }

            // Deterministic offsets exercise reversals, uneven frame delivery and three speeds.
            for seed in 0..<40 {
                let origin = 175 + (seed * 11 % 90)
                let step = 44 + (seed * 19 % 67)
                let limit = origin + 2 * step + 10
                let lower = origin - step + 7
                let positions = [origin, origin + step, limit, origin + step, origin + 11, lower]
                var matcher = ScreenshotScrollMatcher(initial: try image(origin, height: viewport))
                for position in positions.dropFirst() {
                    _ = matcher.consume(try image(position, height: viewport))
                    XCTAssertEqual(matcher.position, position - origin, "\(fixture), trajectory \(seed), viewport \(position)")
                }
                let expected = try image(lower, height: limit - lower + viewport)
                let output = try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image))
                XCTAssertEqual(output.height, expected.height, "\(fixture), trajectory \(seed)")
                XCTAssertTrue(output.pixels == expected.pixels, "\(fixture), trajectory \(seed) differs from the reference")
            }
        }
    }

    func testFastFeedUsesStableTextOverAnimatingCardsAndStickySidebars() throws {
        let feed = FeedFixture()
        for positions in [[0, 34, 119, 266, 388, 453], [520, 381, 259, 108, 37], [90, 237, 349, 236, 120, 274, 432]] {
            let origin = try XCTUnwrap(positions.first)
            var matcher = ScreenshotScrollMatcher(initial: try feed.frame(at: origin, tick: 0))
            for (tick, position) in positions.dropFirst().enumerated() {
                let result = matcher.consume(try feed.frame(at: position, tick: tick + 1))
                XCTAssertNotEqual(result, .noMatch, "Could not locate feed row \(position)")
                XCTAssertEqual(matcher.position, position - origin)
            }
            try feed.assertTextMatches(matcher.image, lower: XCTUnwrap(positions.min()), upper: XCTUnwrap(positions.max()))
        }
    }

    func testFastFeedKeepsItsPositionWhenBrowserRepaintsText() throws {
        let feed = FeedFixture()
        var matcher = ScreenshotScrollMatcher(initial: try feed.frame(at: 0, tick: 0, repaintText: true))
        for (tick, offset) in [54, 193, 332, 215, 71, 226, 365].enumerated() {
            _ = matcher.consume(try feed.frame(at: offset, tick: tick + 1, repaintText: true))
            XCTAssertEqual(matcher.position, offset)
        }
        try feed.assertTextMatches(matcher.image, lower: 0, upper: 365, tolerance: 5)
    }

    func testFastFeedKeepsItsRowsAcrossFractionalBrowserRasterization() throws {
        let feed = FeedFixture()
        var matcher = ScreenshotScrollMatcher(initial: try feed.frame(at: 0, tick: 0))
        for (tick, offset) in [40, 158, 277, 163, 44, 171, 303].enumerated() {
            _ = matcher.consume(try feed.frame(at: offset, tick: tick + 1, softenText: tick.isMultiple(of: 2)))
            XCTAssertEqual(matcher.position, offset)
        }
        XCTAssertEqual(matcher.outputHeight, feed.viewport + 303)
    }

    func testChangingFeedMediaAloneDoesNotExtendAndAnUnseenGapMustStillBeRejected() throws {
        let feed = FeedFixture()
        var matcher = ScreenshotScrollMatcher(initial: try feed.frame(at: 0, tick: 0))
        for tick in 1...4 {
            let result = matcher.consume(try feed.frame(at: 0, tick: tick))
            if case .addedPixels = result { XCTFail("Media changes are not scroll evidence") }
            XCTAssertEqual(matcher.position, 0)
        }
        let before = try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels
        XCTAssertEqual(matcher.consume(try feed.frame(at: 320, tick: 5)), .noMatch)
        XCTAssertTrue(try ScreenshotScrollFrame(image: XCTUnwrap(matcher.image)).pixels == before)
        XCTAssertEqual(matcher.consume(try feed.frame(at: 112, tick: 6)), .addedPixels(112))
        try feed.assertTextMatches(matcher.image, lower: 0, upper: 112)
    }

    private struct FeedFixture {
        let width = 384, viewport = 270, header = 14, footer = 12
        let text = 136..<188

        func frame(at position: Int, tick: Int, repaintText: Bool = false, softenText: Bool = false) throws -> ScreenshotScrollFrame {
            var pixels = [UInt8](repeating: 255, count: width * viewport * 4)
            for y in 0..<viewport {
                for x in 0..<width {
                    let value: UInt8
                    if y < header || y >= viewport - footer {
                        value = shade(x, y + 2500, 0)
                    } else if text.contains(x) {
                        let delta = repaintText ? ((tick * 3) % 9) - 4 + (x + y + tick) % 2 : 0
                        let original = Int(label(x, y + position))
                        let adjacent = Int(label(x, y + position + 1))
                        value = UInt8((softenText ? (original * 3 + adjacent + 2) / 4 : original) + delta)
                    } else if x >= 188 && x < 284 && (y + position) % 155 >= 23 {
                        value = shade(x, y + position, tick)
                    } else if x >= 300 && x < 374 && y % 39 > 5 {
                        value = shade(x, y, y < 156 ? tick : 0)
                    } else if x >= 16 && x < 101 && y % 34 < 20 {
                        value = shade(x, y, 0)
                    } else {
                        value = 248
                    }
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

        func assertTextMatches(_ image: CGImage?, lower: Int, upper: Int, tolerance: Int = 0, file: StaticString = #filePath, line: UInt = #line) throws {
            let output = try ScreenshotScrollFrame(image: XCTUnwrap(image, file: file, line: line))
            XCTAssertEqual(output.height, viewport + upper - lower, file: file, line: line)
            var wrongPixels = 0
            let pixels = output.pixels
            for y in header..<(output.height - footer) {
                for x in text where abs(Int(pixels[(y * width + x) * 4]) - Int(label(x, lower + y))) > tolerance { wrongPixels += 1 }
            }
            XCTAssertEqual(wrongPixels, 0, "Stable feed pixels must retain their exact document rows", file: file, line: line)
        }

        private func label(_ x: Int, _ y: Int) -> UInt8 {
            if y % 17 < 6 || x >= 188 - (y / 17 % 3) * 6 { return 248 }
            return shade(x / 2, y, 0)
        }

        private func shade(_ x: Int, _ y: Int, _ tick: Int) -> UInt8 {
            var seed = UInt32(x * 29_239 + y * 19_901 + tick * 10_873)
            seed = (seed ^ (seed >> 13)) &* 2_654_435_761
            return UInt8(25 + ((seed >> 24) % 192))
        }
    }

    private enum Fixture: CaseIterable {
        case dense, sparse, repeatingTable

        func document(width: Int, height: Int) -> Data {
            var data = Data(capacity: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let seed = UInt32(y * 61_037 + x * 12_317)
                    let mixed = (seed ^ (seed >> 13)) &* 1_274_126_177
                    let shade = UInt8(30 + ((mixed >> 24) % 160))
                    let value: UInt8
                    switch self {
                    case .dense:
                        value = shade
                    case .sparse:
                        let line = y % 19 < 6 && x >= 18 && x < 92 - (y / 19 % 4) * 7
                        value = line && x % 9 < 6 ? shade : 250
                    case .repeatingTable:
                        let dataCell = y % 17 > 5 && x > 14 && x < 104 && x % 12 < 6
                        value = dataCell ? shade : (y % 17 == 0 || x % 24 == 0 ? 200 : 250)
                    }
                    data.append(contentsOf: [value, value, value, 255])
                }
            }
            return data
        }
    }
}
