import CoreGraphics
import ScrollRegistrationCore
import XCTest
@testable import Seven

/// Frames read in place must give the matcher exactly what the rendered RGBA copy gave it.
final class ScreenshotScrollFrameTests: XCTestCase {
    private let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// A capture-style BGRX frame with row padding and an arbitrary fourth byte; `offset` scrolls a varied page.
    private func capture(offset: Int, width: Int = 777, height: Int = 90, padding: Int = 64, fourth: UInt8 = 0,
                         space: CGColorSpace? = nil, info: UInt32? = nil) throws -> CGImage {
        let bytesPerRow = width * 4 + padding
        var bytes = [UInt8](repeating: 0xA5, count: bytesPerRow * height)
        for y in 0..<height {
            let row = y + offset
            for x in 0..<width {
                let mixed = (row &* 31 &+ x &* 67) ^ (row &* x &* 13)
                let index = y * bytesPerRow + x * 4
                bytes[index] = UInt8(truncatingIfNeeded: 20 + abs(mixed % 210))
                bytes[index + 1] = UInt8(truncatingIfNeeded: 255 - abs(mixed % 199))
                bytes[index + 2] = UInt8(truncatingIfNeeded: abs((mixed / 7) % 256))
                bytes[index + 3] = fourth
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let bitmapInfo = info ?? (CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                                     space: space ?? displayP3, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// The grayscale the matcher computed before frames were read in place: render RGBA, then convert.
    private func renderedGray(_ frame: ScreenshotScrollFrame) -> [UInt8] {
        let pixels = frame.pixels
        var gray = [UInt8](repeating: 0, count: frame.grayWidth * frame.height)
        pixels.withUnsafeBufferPointer { source in
            gray.withUnsafeMutableBufferPointer { destination in
                seven_scroll_grayscale(source.baseAddress, destination.baseAddress, Int32(frame.width), Int32(frame.grayWidth), Int32(frame.height))
            }
        }
        return gray
    }

    /// The same pixels re-encoded as premultiplied-first, a layout the frame does not read in place.
    private func renderedLayout(_ image: CGImage) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: try XCTUnwrap(image.colorSpace),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try XCTUnwrap(context.makeImage())
    }

    func testInPlaceGrayscaleEqualsTheRenderedCopyAcrossLayoutsAndSpaces() throws {
        let spaces: [CGColorSpace] = [displayP3, ScreenshotColorSpace.sRGB, CGColorSpace(name: CGColorSpace.adobeRGB1998)!]
        for space in spaces {
            for (width, fourth) in [(17, 0), (512, 127), (777, 255), (1_025, 1)] {
                let image = try capture(offset: width, width: width, fourth: UInt8(fourth), space: space)
                let frame = try ScreenshotScrollFrame(image: image)
                XCTAssertTrue(frame.readsInPlace)
                XCTAssertEqual(frame.gray, renderedGray(frame), "\(space.name ?? "" as CFString) width \(width)")
                XCTAssertEqual(frame.gray, try ScreenshotScrollFrame(image: renderedLayout(image)).gray)
            }
        }
        let cropped = try XCTUnwrap(try capture(offset: 3).cropping(to: CGRect(x: 5, y: 7, width: 600, height: 70)))
        let frame = try ScreenshotScrollFrame(image: cropped)
        XCTAssertTrue(frame.readsInPlace)
        XCTAssertEqual(frame.gray, renderedGray(frame), "A cropped frame stops at its own last row")
        let linear = try capture(offset: 0, space: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!)
        let converted = try ScreenshotScrollFrame(image: linear)
        XCTAssertFalse(converted.readsInPlace)
        XCTAssertEqual(converted.gray, renderedGray(converted), "A space that needs conversion keeps the rendered path")
    }

    func testIdentityIgnoresPaddingAndTheUnusedByteButNotColor() throws {
        let frame = try ScreenshotScrollFrame(image: capture(offset: 0, padding: 64, fourth: 0))
        XCTAssertTrue(frame.isIdentical(to: try ScreenshotScrollFrame(image: capture(offset: 0, padding: 16, fourth: 200))))
        XCTAssertTrue(frame.isIdentical(to: try ScreenshotScrollFrame(image: renderedLayout(capture(offset: 0)))))
        XCTAssertFalse(frame.isIdentical(to: try ScreenshotScrollFrame(image: capture(offset: 1))))
        // Two frames whose colors differ while their grayscale agrees are not identical.
        let red = try ScreenshotScrollFrame(image: solid([0, 0, 200, 0])), shifted = try ScreenshotScrollFrame(image: solid([1, 0, 200, 0]))
        XCTAssertEqual(red.gray, shifted.gray)
        XCTAssertNotEqual(red.pixels, shifted.pixels)
        XCTAssertFalse(red.isIdentical(to: shifted))
    }

    private func solid(_ bgrx: [UInt8]) throws -> CGImage {
        let width = 40, height = 20
        let bytes = Array((0..<(width * height)).map { _ in bgrx }.joined())
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                     space: displayP3,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    func testStitchingInPlaceFramesMatchesTheRenderedPathStepByStep() throws {
        let offsets = [0, 0, 12, 12, 40, 33, 70, 70, 110, 96, 150]
        var direct = ScreenshotScrollMatcher(initial: try ScreenshotScrollFrame(image: capture(offset: 0, height: 120)))
        var rendered = ScreenshotScrollMatcher(initial: try ScreenshotScrollFrame(image: renderedLayout(capture(offset: 0, height: 120))))
        for (step, offset) in offsets.enumerated() {
            let image = try capture(offset: offset, height: 120, fourth: UInt8(step * 23))
            XCTAssertTrue(try ScreenshotScrollFrame(image: image).readsInPlace)
            let a = direct.consume(try ScreenshotScrollFrame(image: image), directionHint: 1)
            let b = rendered.consume(try ScreenshotScrollFrame(image: renderedLayout(image)), directionHint: 1)
            XCTAssertEqual(a, b, "step \(step)")
            XCTAssertEqual(direct.matchInfo.reason, rendered.matchInfo.reason, "step \(step)")
            XCTAssertEqual(direct.matchInfo.displacement, rendered.matchInfo.displacement, "step \(step)")
            XCTAssertEqual([direct.position, direct.lower, direct.upper], [rendered.position, rendered.lower, rendered.upper], "step \(step)")
        }
        XCTAssertGreaterThan(direct.outputHeight, 120)
        XCTAssertEqual(try ScreenshotScrollFrame(image: XCTUnwrap(direct.image)).pixels,
                       try ScreenshotScrollFrame(image: XCTUnwrap(rendered.image)).pixels)
    }
}
