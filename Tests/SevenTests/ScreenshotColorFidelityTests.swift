import AppKit
import ImageIO
import XCTest
@testable import Seven

/// Screenshots keep the display's own pixel values and profile instead of being clipped to device RGB.
@MainActor final class ScreenshotColorFidelityTests: XCTestCase {
    private let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// A Display P3 image whose left half is P3 pure green, a color sRGB cannot hold.
    private func makeP3Image(width: Int = 64, height: Int = 48) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: displayP3,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(colorSpace: displayP3, components: [0, 1, 0, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(colorSpace: displayP3, components: [0.8, 0.3, 0.1, 1])!)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func encode(_ image: ScreenshotBandImage) throws -> Data {
        try ScreenshotPNGFile.withTemporaryFile {
            try ScreenshotStreamingPNG.write(image, to: $0)
            return try Data(contentsOf: $0)
        }
    }

    /// Decodes `data` and returns its first pixel converted into Display P3, plus whether the file says sRGB.
    private func firstPixelInP3(_ data: Data) throws -> (pixel: [UInt8], profile: Data?, sRGBIntent: Bool) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let png = properties?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: displayP3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        // Draw the image so that its top-left pixel lands on the single destination pixel.
        context.draw(image, in: CGRect(x: 0, y: 1 - image.height, width: image.width, height: image.height))
        return (pixel, image.colorSpace?.copyICCData() as Data?, png?[kCGImagePropertyPNGsRGBIntent] != nil)
    }

    func testBandedExportKeepsTheDisplayP3PixelsAndProfile() throws {
        let raster = try makeP3Image()
        let base = NSImage(cgImage: raster, size: NSSize(width: raster.width / 2, height: raster.height / 2))
        let output = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(base: base, strokes: [], effects: ScreenshotEditorEffects(base: base),
                                                                      effectOrigin: .zero, cornerRadiusPixels: 0, forceBands: true))
        let bands = try XCTUnwrap(output.screenshotBands)
        let decoded = try firstPixelInP3(try encode(bands))
        XCTAssertEqual(decoded.pixel, [0, 255, 0, 255], "P3 pure green survives export instead of being clipped to sRGB")
        XCTAssertEqual(decoded.profile, displayP3.copyICCData() as Data?, "The PNG embeds the capture's profile")
    }

    func testSRGBBandsWriteTheSRGBChunkRatherThanAProfile() throws {
        let bands = ScreenshotBandImage(width: 8, height: 8, size: CGSize(width: 8, height: 8), colorSpace: ScreenshotColorSpace.sRGB,
                                        rendersOffMainActor: true) { $0.setFillColor(gray: 0.5, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        let data = try encode(bands)
        XCTAssertTrue(try firstPixelInP3(data).sRGBIntent)
        XCTAssertNil(data.range(of: Data("iCCP".utf8)), "sRGB needs only the one-byte chunk")
    }

    func testOutputSpaceKeepsDisplaySpacesAndReplacesOnesAnEightBitContextCannotHold() {
        XCTAssertTrue(ScreenshotColorSpace.output(for: displayP3) === displayP3)
        XCTAssertEqual(ScreenshotColorSpace.output(for: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)).name, CGColorSpace.displayP3)
        XCTAssertEqual(ScreenshotColorSpace.output(for: CGColorSpace(name: CGColorSpace.linearSRGB)).name, CGColorSpace.sRGB)
        XCTAssertEqual(ScreenshotColorSpace.output(for: CGColorSpaceCreateDeviceGray()).name, CGColorSpace.sRGB)
        // HDR transfer functions would band and look washed out in 8-bit output; they keep their gamut in Display P3.
        for name in [CGColorSpace.displayP3_PQ, CGColorSpace.displayP3_HLG, CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_HLG] {
            XCTAssertEqual(ScreenshotColorSpace.output(for: CGColorSpace(name: name)).name, CGColorSpace.displayP3, "\(name)")
        }
        XCTAssertEqual(ScreenshotColorSpace.output(for: nil as CGColorSpace?).name, CGColorSpace.sRGB)
    }

    /// The top-left pixel of `image` converted into Display P3.
    private func topLeftInP3(_ image: CGImage) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: displayP3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 1 - image.height, width: image.width, height: image.height))
        return pixel
    }

    private func raster(_ image: NSImage) throws -> CGImage {
        try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    func testEditorExportKeepsDisplayP3UnderAnnotationsAndMosaic() throws {
        let source = try makeP3Image()
        let base = NSImage(cgImage: source, size: NSSize(width: 32, height: 24))
        let rectangle = ScreenshotEditorStroke(id: UUID(), tool: .rectangle, start: CGPoint(x: 20, y: 4), end: CGPoint(x: 30, y: 20),
                                               color: .systemRed, width: 2, opacity: 1)
        let mosaic = ScreenshotEditorStroke(id: UUID(), tool: .mosaic, start: .zero, end: CGPoint(x: 12, y: 24),
                                            color: .black, width: 4, opacity: 1)
        for strokes in [[], [rectangle], [rectangle, mosaic]] {
            let output = try raster(ScreenshotEditorRenderer.image(base: base, strokes: strokes))
            XCTAssertEqual(try topLeftInP3(output), [0, 255, 0, 255], "\(strokes.count) strokes keep P3 pure green")
            XCTAssertEqual(output.colorSpace?.copyICCData() as Data?, displayP3.copyICCData() as Data?)
        }
    }

    func testShadowWindowCompositionAndJPEGFlatteningKeepDisplayP3() throws {
        let source = try makeP3Image()
        let image = NSImage(cgImage: source, size: NSSize(width: 32, height: 24))
        let shadowed = try raster(ScreenshotShadowRendering.image(image, style: ScreenshotShadowStyle(enabled: true, opacity: 0.4, rgb: 0)))
        let window = try raster(XCTUnwrap(FrozenMultiWindowComposition.image(
            candidates: [FrozenWindowCandidate(id: 1, frame: CGRect(x: 0, y: 0, width: 32, height: 24))], images: [image],
            screenFrame: CGRect(x: 0, y: 0, width: 100, height: 100))))
        let flattened = try XCTUnwrap(ScreenshotImageEncoding.flatten(source, onto: CGColor(gray: 1, alpha: 1)))
        for (name, output) in [("shadow", shadowed), ("window", window), ("JPEG", flattened)] {
            XCTAssertEqual(output.colorSpace?.copyICCData() as Data?, displayP3.copyICCData() as Data?, name)
        }
        XCTAssertEqual(try topLeftInP3(window), [0, 255, 0, 255])
        XCTAssertEqual(try topLeftInP3(flattened), [0, 255, 0, 255])
    }
}

/// Opaque screenshots are written as RGB PNG, which drops the constant alpha byte without changing a pixel.
@MainActor final class ScreenshotOpaquePNGTests: XCTestCase {
    private func raster(width: Int = 40, height: Int = 30, transparentRow: Int? = nil, bgra: Bool = false) throws -> CGImage {
        let info = bgra ? CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                        : CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: ScreenshotColorSpace.sRGB, bitmapInfo: info))
        for y in 0..<height {
            context.setFillColor(red: CGFloat(y) / CGFloat(height), green: 0.4, blue: CGFloat(y % 7) / 7, alpha: 1)
            context.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        if let transparentRow { context.clear(CGRect(x: 3, y: height - 1 - transparentRow, width: 5, height: 1)) }
        return try XCTUnwrap(context.makeImage())
    }

    private func encode(_ image: CGImage, declaredOpaque: Bool) throws -> (colorType: UInt8, pixels: [UInt8]) {
        let bands = ScreenshotBandImage(width: image.width, height: image.height, size: CGSize(width: image.width, height: image.height),
                                        colorSpace: ScreenshotColorSpace.sRGB, isOpaque: declaredOpaque, rendersOffMainActor: true) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let data = try ScreenshotPNGFile.withTemporaryFile { url -> Data in
            try ScreenshotStreamingPNG.write(bands, to: url, bandHeight: 7)
            return try Data(contentsOf: url)
        }
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)), 0, nil))
        return (data[25], try ScreenshotScrollFrame(image: decoded).pixels)
    }

    func testOpaqueImagesWriteRGBWithIdenticalPixels() throws {
        let image = try raster()
        XCTAssertTrue(ScreenshotStreamingPNG.isOpaque(image))
        XCTAssertTrue(ScreenshotStreamingPNG.isOpaque(try raster(bgra: true)))
        let rgb = try encode(image, declaredOpaque: true), rgba = try encode(image, declaredOpaque: false)
        XCTAssertEqual(rgb.colorType, 2)
        XCTAssertEqual(rgba.colorType, 6)
        XCTAssertEqual(rgb.pixels, rgba.pixels)
    }

    func testAWrongOpaqueClaimRestartsWithAlphaAndKeepsTransparency() throws {
        let image = try raster(transparentRow: 20)
        XCTAssertFalse(ScreenshotStreamingPNG.isOpaque(image))
        XCTAssertFalse(ScreenshotStreamingPNG.isOpaque(try raster(transparentRow: 0, bgra: true)))
        let claimed = try encode(image, declaredOpaque: true), honest = try encode(image, declaredOpaque: false)
        XCTAssertEqual(claimed.colorType, 6, "Transparency found mid-file rewrites it as RGBA")
        XCTAssertEqual(claimed.pixels, honest.pixels)
    }

    func testTransparencyFoundAfterSeveralWrittenBatchesRewritesTheFileAndThumbnail() throws {
        let image = try raster(width: 40, height: 400, transparentRow: 380)
        func encode(declaredOpaque: Bool) throws -> (pixels: [UInt8], thumbnail: [UInt8], batches: Int) {
            let bands = ScreenshotBandImage(width: image.width, height: image.height, size: CGSize(width: image.width, height: image.height),
                                            colorSpace: ScreenshotColorSpace.sRGB, isOpaque: declaredOpaque, rendersOffMainActor: true) {
                $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return try ScreenshotPNGFile.withTemporaryFile { url in
                let writer = try ScreenshotStreamingPNG.Writer(bands, to: url, bandHeight: 7, thumbnailSide: 64)
                var batches = 1
                while try writer.writeNextBand() { batches += 1 }
                try writer.finish()
                let data = try Data(contentsOf: url)
                let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)), 0, nil))
                XCTAssertEqual(data[25], 6)
                let thumbnail = try ScreenshotScrollFrame(image: XCTUnwrap(writer.thumbnail?.makeImage())).pixels
                return (try ScreenshotScrollFrame(image: decoded).pixels, thumbnail, batches)
            }
        }
        let claimed = try encode(declaredOpaque: true), honest = try encode(declaredOpaque: false)
        XCTAssertGreaterThan(honest.batches, 2, "The transparent row must arrive after earlier batches were written")
        XCTAssertEqual(claimed.pixels, honest.pixels)
        XCTAssertEqual(claimed.thumbnail, honest.thumbnail)
    }
}
