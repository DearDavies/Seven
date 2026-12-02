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
