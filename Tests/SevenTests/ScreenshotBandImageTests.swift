import AppKit
import CryptoKit
import ImageIO
import XCTest
import zlib
@testable import Seven

@MainActor final class ScreenshotBandImageTests: XCTestCase {
    private func makeFixture() throws -> (ScreenshotBandImage, NSImage) {
        let width = 96, height = 144
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 8) {
                context.setFillColor(red: CGFloat((y * 11 + x) % 255) / 255,
                                     green: CGFloat(y % 51) / 51, blue: CGFloat(x % 43) / 43,
                                     alpha: x < 16 ? 0.57 : 1)
                context.fill(CGRect(x: x, y: y, width: 8, height: 1))
            }
        }
        let image = try XCTUnwrap(context.makeImage())
        let ranges = [0..<47, 47..<91, 91..<height]
        let tiles = try ranges.map { rows in
            ScreenshotScrollPreviewContent.Tile(origin: rows.lowerBound - 31, image: try XCTUnwrap(
                image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count))))
        }
        let content = ScreenshotScrollPreviewContent(size: CGSize(width: width, height: height), origin: -31, tiles: tiles)
        return (ScreenshotBandImage(content, scale: 2),
                NSImage(cgImage: image, size: CGSize(width: width / 2, height: height / 2)))
    }

    private func pixels(_ data: Data) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try ScreenshotScrollFrame(image: image).pixels
    }

    private func encode(_ image: ScreenshotBandImage, bandHeight: Int) throws -> Data {
        try ScreenshotPNGFile.withTemporaryFile {
            try ScreenshotStreamingPNG.write(image, to: $0, bandHeight: bandHeight)
            return try Data(contentsOf: $0)
        }
    }

    func testPNGDecodedPixelsMatchFlatRendererForAnnotationsAndMosaicAcrossTiles() throws {
        let (bands, flat) = try makeFixture()
        let size = bands.size
        let line = ScreenshotEditorStroke(id: UUID(), tool: .line, start: CGPoint(x: 5, y: 9), end: CGPoint(x: 42, y: 65),
                                         color: .orange, width: 3, opacity: 1)
        let mosaic = ScreenshotEditorStroke(id: UUID(), tool: .mosaic, start: CGPoint(x: 12, y: 16), end: CGPoint(x: 35, y: 59),
                                           color: .black, width: 4, opacity: 1)
        let flatOutput = ScreenshotEditorRenderer.image(base: flat, strokes: [line, mosaic], cornerRadiusPixels: 9)
        let tiled = bands.makeImage()
        let renderedImage = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(base: tiled, strokes: [line, mosaic],
            effects: ScreenshotEditorEffects(base: tiled), effectOrigin: .zero, cornerRadiusPixels: 9))
        let renderedBands = try XCTUnwrap(renderedImage.screenshotBands)
        XCTAssertEqual(renderedBands.size, size)
        let reference = try pixels(XCTUnwrap(ScreenshotSaving.data(flatOutput, format: .png)))
        let output = try pixels(encode(renderedBands, bandHeight: 17))
        XCTAssertEqual(SHA256.hash(data: Data(output)), SHA256.hash(data: Data(reference)),
                       "First differing byte: \(zip(output, reference).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1)")
    }

    /// Segments are deflated separately and concatenated, so the IDAT stream must still be one strict zlib stream with a
    /// correct Adler-32, and translucent edges must survive the round trip to straight alpha exactly as ImageIO writes them.
    func testParallelSegmentsFormOneZlibStreamWithImageIOPixels() throws {
        let width = 37, height = 53
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for y in 0..<height {
            for x in 0..<width {
                context.setFillColor(red: CGFloat((x * 7 + y) % 256) / 255, green: CGFloat(y * 5 % 256) / 255,
                                     blue: CGFloat(x * y % 256) / 255, alpha: CGFloat((x + y) % 4 == 0 ? 255 : (x * 9 + y) % 256) / 255)
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let raster = try XCTUnwrap(context.makeImage())
        let bands = ScreenshotBandImage(width: width, height: height, size: CGSize(width: width, height: height),
                                        rendersOffMainActor: true) { $0.draw(raster, in: CGRect(x: 0, y: 0, width: width, height: height)) }
        for bandHeight in [1, 5, 53] {
            let png = try encode(bands, bandHeight: bandHeight)
            var stream = Data(), offset = 8
            while offset < png.count {
                let length = png[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
                if String(decoding: png[offset + 4..<offset + 8], as: UTF8.self) == "IDAT" {
                    stream.append(png[offset + 8..<offset + 8 + length])
                }
                offset += 12 + length
            }
            var inflated = Data(count: height * (width * 4 + 1))
            var inflatedLength = uLongf(inflated.count)
            let status = inflated.withUnsafeMutableBytes { output in
                stream.withUnsafeBytes { input in
                    uncompress(output.bindMemory(to: UInt8.self).baseAddress, &inflatedLength,
                               input.bindMemory(to: UInt8.self).baseAddress, uLong(stream.count))
                }
            }
            XCTAssertEqual(status, Z_OK, "band height \(bandHeight)")
            XCTAssertEqual(Int(inflatedLength), height * (width * 4 + 1))
            let reference = try XCTUnwrap(NSBitmapImageRep(cgImage: raster).representation(using: .png, properties: [:]))
            func straight(_ data: Data) throws -> Data {
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil)), 0, nil))
                return try XCTUnwrap(image.dataProvider?.data) as Data
            }
            XCTAssertEqual(try straight(png), try straight(reference), "band height \(bandHeight)")
        }
    }

    func testResamplingSkipsAnEmptyDestination() throws {
        var drewSource = false
        let image = ScreenshotBandImage(width: 8, height: 8, size: CGSize(width: 8, height: 8)) { _ in
            drewSource = true
        }
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        image.drawResampled(in: context, to: CGRect(x: 0, y: 0, width: 0, height: 8))
        image.drawResampled(in: context, to: CGRect(x: 0, y: 0, width: 8, height: 0))
        XCTAssertFalse(drewSource)
    }

    func testScaledLongScreenshotPreviewAndEditorKeepTileSeamsOpaque() throws {
        _ = NSApplication.shared
        let width = 960
        let tileHeight = 37
        let tileCount = 36
        let height = tileHeight * tileCount
        let strip = try makeRaster(width: width, height: tileHeight)
        let origin = -tileHeight
        let content = ScreenshotScrollPreviewContent(size: CGSize(width: width, height: height), origin: origin,
            tiles: (0..<tileCount).map { .init(origin: origin + $0 * tileHeight, image: strip) })
        let image = ScreenshotBandImage(content, scale: 2)

        func render(_ view: NSView, pixelWidth: Int) throws -> CGContext {
            let scale = CGFloat(pixelWidth) / view.bounds.width
            let pixelHeight = Int((view.bounds.height * scale).rounded(.down))
            let context = try XCTUnwrap(CGContext(data: nil, width: pixelWidth, height: pixelHeight,
                bitsPerComponent: 8, bytesPerRow: pixelWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let top = view.isFlipped ? CGFloat(pixelHeight) : 0
            context.translateBy(x: 0, y: top + 0.375)
            context.scaleBy(x: scale, y: view.isFlipped ? -scale : scale)
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: view.isFlipped)
            defer { NSGraphicsContext.current = previous }
            view.draw(view.bounds)
            return context
        }

        func minimumInteriorAlpha(_ context: CGContext) throws -> UInt8 {
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let center = context.width / 2 * 4 + 3
            return try XCTUnwrap((1..<(context.height - 1)).map { data[$0 * context.bytesPerRow + center] }.min())
        }

        let previewWidth: CGFloat = 200
        let preview = ScreenshotScrollPreviewImage(frame: CGRect(x: 0, y: 0, width: previewWidth,
            height: previewWidth * content.size.height / content.size.width))
        preview.content = content
        let editor = ScreenshotEditorCanvas(image: image.makeImage())

        let native = try XCTUnwrap(image.bitmap(rows: 0..<height))
        XCTAssertEqual(try minimumInteriorAlpha(native), 255, "Original-size output stays opaque")
        XCTAssertEqual(try minimumInteriorAlpha(render(preview, pixelWidth: 400)), 255,
                       "The live preview cannot expose the background at a tile join")
        XCTAssertEqual(try minimumInteriorAlpha(render(editor, pixelWidth: 671)), 255,
                       "The editor cannot expose the background at a tile join")
    }

    func testRetinaLongScreenshotMosaicsSampleTheEditedRegion() throws {
        let width = 1_024, height = 1_152
        let size = CGSize(width: width / 2, height: height / 2)
        let bands = ScreenshotBandImage(width: width, height: height, size: size) { context in
            context.setFillColor(red: 0.14, green: 0.64, blue: 0.23, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(red: 0.79, green: 0.19, blue: 0.26, alpha: 1)
            context.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
            context.setFillColor(red: 0.93, green: 0.89, blue: 0.75, alpha: 1)
            for x in stride(from: 0, to: width, by: 16) {
                context.fill(CGRect(x: x, y: 0, width: 5, height: height))
            }
        }
        let raster = try XCTUnwrap(bands.bitmap(rows: 0..<height)?.makeImage())
        let flat = NSImage(cgImage: raster, size: size)
        let source = bands.makeImage()
        let strokes = [false, true].enumerated().map { index, blurred in
            let start = CGPoint(x: 325 + index * 62, y: 350 + index * 70)
            var stroke = ScreenshotEditorStroke(id: UUID(), tool: .mosaic, start: start,
                                               end: CGPoint(x: start.x + 52, y: start.y + 48),
                                               color: .black, width: 5, opacity: 1)
            stroke.blurred = blurred
            return stroke
        }
        let expectedImage = ScreenshotEditorRenderer.image(base: flat, strokes: strokes)
        let expected = try pixels(XCTUnwrap(ScreenshotSaving.data(expectedImage, format: .png)))
        let rendered = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(base: source, strokes: strokes,
            effects: ScreenshotEditorEffects(base: source), effectOrigin: .zero, cornerRadiusPixels: 0)?.screenshotBands)
        let actual = try pixels(encode(rendered, bandHeight: 128))
        let original = try ScreenshotScrollFrame(image: raster).pixels
        let canvas = ScreenshotEditorCanvas(image: source)
        canvas.document.commitBatch(strokes)
        let sampleSide = 24

        for stroke in strokes {
            let startX = Int(stroke.rect.midX * 2) - sampleSide / 2
            let startY = Int(stroke.rect.midY * 2) - sampleSide / 2
            let viewport = try XCTUnwrap(CGContext(data: nil, width: sampleSide, height: sampleSide,
                bitsPerComponent: 8, bytesPerRow: sampleSide * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            viewport.translateBy(x: -CGFloat(startX), y: -CGFloat(startY))
            viewport.scaleBy(x: 2, y: 2)
            do {
                let previous = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: viewport, flipped: false)
                defer { NSGraphicsContext.current = previous }
                canvas.draw(viewport.boundingBoxOfClipPath)
            }
            let preview = try ScreenshotScrollFrame(image: XCTUnwrap(viewport.makeImage())).pixels
            var previewDifference = 0
            var exportDifference = 0
            var changedPixels = 0
            for row in 0..<sampleSide {
                for column in 0..<sampleSide {
                    let previewPixel = (row * sampleSide + column) * 4
                    let outputPixel = ((height - startY - sampleSide + row) * width + startX + column) * 4
                    for channel in 0..<3 {
                        let reference = Int(expected[outputPixel + channel])
                        previewDifference = max(previewDifference, abs(Int(preview[previewPixel + channel]) - reference))
                        exportDifference = max(exportDifference, abs(Int(actual[outputPixel + channel]) - reference))
                    }
                    if (0..<3).contains(where: { abs(Int(actual[outputPixel + $0]) - Int(original[outputPixel + $0])) > 10 }) {
                        changedPixels += 1
                    }
                }
            }
            XCTAssertLessThanOrEqual(previewDifference, 3, "The editor must draw the same effect as the flat renderer")
            XCTAssertLessThanOrEqual(exportDifference, 3, "The export must sample the same region as the flat renderer")
            XCTAssertGreaterThan(changedPixels, 100, "The export must actually apply the effect")
        }
    }

    func testSpotlightUnionMatchesFlatPNGAcrossBands() throws {
        let width = 160, height = 1_024, size = CGSize(width: width, height: height)
        let bands = ScreenshotBandImage(width: width, height: height, size: size) { context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
        }
        let flat = NSImage(cgImage: try XCTUnwrap(bands.bitmap(rows: 0..<height)?.makeImage()), size: size)
        let tiled = bands.makeImage()
        let rects = [CGRect(x: 12, y: 120, width: 66, height: 440),
                     CGRect(x: 40, y: 260, width: 68, height: 410),
                     CGRect(x: 115, y: 340, width: 35, height: 400)]
        let frames = rects.map { rect -> ScreenshotEditorStroke in
            var stroke = ScreenshotEditorStroke(id: UUID(), tool: .highlight, start: rect.origin,
                                                end: CGPoint(x: rect.maxX, y: rect.maxY), color: .black, width: 3, opacity: 0.7)
            stroke.cornerRadius = 0
            return stroke
        }
        let flatPNG = try XCTUnwrap(ScreenshotSaving.data(ScreenshotEditorRenderer.image(base: flat, strokes: frames), format: .png))
        let output = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(base: tiled, strokes: frames,
            effects: ScreenshotEditorEffects(base: tiled), effectOrigin: .zero, cornerRadiusPixels: 0)?.screenshotBands)
        let rendered = try pixels(encode(output, bandHeight: 64))
        XCTAssertEqual(SHA256.hash(data: Data(rendered)), SHA256.hash(data: Data(try pixels(flatPNG))))
        func brightness(_ x: Int, _ y: Int) -> UInt8 { rendered[((height - 1 - y) * width + x) * 4] }
        XCTAssertEqual(brightness(24, 400), 255)
        XCTAssertEqual(brightness(50, 400), 255)
        XCTAssertEqual(brightness(130, 400), 255)
        XCTAssertEqual(Double(brightness(4, 400)), 76, accuracy: 1)
    }

    func testPasteboardWaitsForReadAndRetainsSnapshotAfterEditorCloses() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var draws = 0
        var image: NSImage? = ScreenshotBandImage(width: 21, height: 27, size: CGSize(width: 21, height: 27)) { context in
            draws += 1
            context.setFillColor(gray: 0.8, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 21, height: 27))
        }.makeImage()
        XCTAssertTrue(ScreenshotPasteboard.copy(try XCTUnwrap(image), to: pasteboard))
        image = nil
        XCTAssertEqual(draws, 0)
        let bytes = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(try pixels(bytes).count, 21 * 27 * 4)
        XCTAssertEqual(draws, 1)
        XCTAssertEqual(pasteboard.data(forType: .png), bytes)
        XCTAssertEqual(draws, 1)
    }

    func testPasteboardReplacementAndQuitReleaseSnapshots() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        final class Lifetime {}
        var sentinel: Lifetime? = Lifetime()
        weak let retained = sentinel
        var image: NSImage? = ScreenshotBandImage(width: 12, height: 12, size: CGSize(width: 12, height: 12)) { [sentinel] _ in
            withExtendedLifetime(sentinel) {}
        }.makeImage()
        XCTAssertTrue(ScreenshotPasteboard.copy(try XCTUnwrap(image), to: pasteboard))
        image = nil
        sentinel = nil
        XCTAssertNotNil(retained)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("replacement", forType: .string))
        for _ in 0..<60 where retained != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(retained)
        ScreenshotPasteboard.finishOwnedCopy(on: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "replacement")

        var draws = 0
        let promised = ScreenshotBandImage(width: 14, height: 10, size: CGSize(width: 14, height: 10)) { context in
            draws += 1
            context.setFillColor(gray: 0.1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 14, height: 10))
        }.makeImage()
        XCTAssertTrue(ScreenshotPasteboard.copy(promised, to: pasteboard))
        XCTAssertEqual(draws, 0)
        ScreenshotPasteboard.finishOwnedCopy(on: pasteboard)
        XCTAssertEqual(draws, 1)
        XCTAssertEqual(try pixels(XCTUnwrap(pasteboard.data(forType: .png))).count, 14 * 10 * 4)
        XCTAssertEqual(draws, 1)
    }

    func testClosingDocumentReleasesTilesWhenNoSnapshotRemains() throws {
        var content: ScreenshotScrollPreviewContent?
        weak var tile: CGImage?
        try autoreleasepool {
            let context = try XCTUnwrap(CGContext(data: nil, width: 12, height: 18, bitsPerComponent: 8,
                bytesPerRow: 48, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let image = try XCTUnwrap(context.makeImage())
            tile = image
            content = .init(size: CGSize(width: 12, height: 18), origin: 0, tiles: [.init(origin: 0, image: image)])
        }
        try autoreleasepool {
            var snapshot: NSImage? = ScreenshotBandImage(try XCTUnwrap(content), scale: 1).makeImage()
            content = nil
            XCTAssertNotNil(snapshot?.screenshotBands)
            XCTAssertNotNil(tile)
            snapshot = nil
        }
        XCTAssertNil(tile)
    }

    private func makeRaster(width: Int, height: Int, red: CGFloat = 0.2, green: CGFloat = 0.6, blue: CGFloat = 0.9) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testRasterPasteboardUsesLazyProviderAndProducesRetinaPNG() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let raster = try makeRaster(width: 64, height: 48)
        let backing = ScreenshotClipboardBacking(raster: raster, size: CGSize(width: 32, height: 24), compactionDelay: nil)
        XCTAssertTrue(ScreenshotPasteboard.copy(backing, to: pasteboard))
        XCTAssertTrue(backing.hasRawRaster)
        XCTAssertFalse(backing.hasCompactedPNG)
        XCTAssertEqual(pasteboard.pasteboardItems?.first?.types, [.png])

        let data = try XCTUnwrap(pasteboard.data(forType: .png))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 64)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 48)
        XCTAssertEqual(properties[kCGImagePropertyDPIWidth] as? Double ?? 0, 144, accuracy: 0.5)
        XCTAssertEqual(properties[kCGImagePropertyDPIHeight] as? Double ?? 0, 144, accuracy: 0.5)
        // The editor renders device RGB from sRGB captures; the PNG keeps marking those pixels as sRGB.
        let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        XCTAssertNotNil(png?[kCGImagePropertyPNGsRGBIntent], "An untagged raster is written with an sRGB chunk")
        XCTAssertFalse(backing.hasRawRaster)
        XCTAssertTrue(backing.hasCompactedPNG)
    }

    func testRasterPasteboardCompactsToPNGAfterIdleDelayAndDropsRawBitmap() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let raster = try makeRaster(width: 40, height: 30)
        let backing = ScreenshotClipboardBacking(raster: raster, size: CGSize(width: 20, height: 15),
                                                 compactionDelay: .milliseconds(25))
        XCTAssertTrue(ScreenshotPasteboard.copy(backing, to: pasteboard))
        XCTAssertTrue(backing.hasRawRaster)

        for _ in 0..<300 where backing.hasRawRaster {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(backing.hasRawRaster)
        XCTAssertTrue(backing.hasCompactedPNG)

        let bytes = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(try pixels(bytes).count, 40 * 30 * 4)
    }

    func testRasterPasteboardReleasesBackingOnOwnershipChangeAndCommitsOnQuit() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        weak var weakBacking: ScreenshotClipboardBacking?
        do {
            let backing = ScreenshotClipboardBacking(raster: try makeRaster(width: 32, height: 24),
                                                     size: CGSize(width: 16, height: 12), compactionDelay: nil)
            weakBacking = backing
            XCTAssertTrue(ScreenshotPasteboard.copy(backing, to: pasteboard))
        }
        XCTAssertNotNil(weakBacking)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("other", forType: .string))
        for _ in 0..<300 where weakBacking != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(weakBacking)

        let image = NSImage(cgImage: try makeRaster(width: 28, height: 20), size: CGSize(width: 14, height: 10))
        XCTAssertTrue(ScreenshotPasteboard.copy(image, to: pasteboard, compactionDelay: nil))
        ScreenshotPasteboard.finishOwnedCopy(on: pasteboard)
        let bytes = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(try pixels(bytes).count, 28 * 20 * 4)
    }

    func testSharedBackingBetweenPasteboardAndShelfCompactsOnce() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let directory = FileManager.default.temporaryDirectory.appending(path: "Seven-ShelfBacking-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ScreenshotShelfStore(directory: directory, freeBytes: { _ in 10 * 1_024 * 1_024 * 1_024 })
        let backing = ScreenshotClipboardBacking(raster: try makeRaster(width: 48, height: 36),
                                                 size: CGSize(width: 24, height: 18), compactionDelay: nil)
        XCTAssertTrue(ScreenshotPasteboard.copy(backing, to: pasteboard))
        store.enqueue(backing)
        await store.waitForWrites()

        XCTAssertEqual(store.entries.count, 1)
        XCTAssertFalse(backing.hasRawRaster)
        XCTAssertTrue(backing.hasCompactedPNG)
        let entryID = try XCTUnwrap(store.entries.first?.id)
        let archivedBytes = try Data(contentsOf: directory.appending(path: entryID.uuidString).appending(path: "Image.png"))
        let pastedBytes = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(pastedBytes, archivedBytes)
    }

    func testBandedCopySharesOneEncodeWithShelfAndKeepsExactPixels() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let directory = FileManager.default.temporaryDirectory.appending(path: "Seven-ShelfBands-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ScreenshotShelfStore(directory: directory, freeBytes: { _ in 10 * 1_024 * 1_024 * 1_024 })
        let (bands, _) = try makeFixture()
        XCTAssertTrue(bands.rendersOffMainActor)

        let result = ScreenshotPasteboard.copyWithBacking(bands.makeImage(), to: pasteboard)
        XCTAssertTrue(result.copied)
        let backing = try XCTUnwrap(result.backing, "Captured bands must share one encode between the pasteboard and the shelf")
        store.enqueue(backing)
        await store.waitForWrites()

        XCTAssertEqual(store.entries.count, 1)
        XCTAssertNotNil(backing.encodedThumbnail)
        let entryID = try XCTUnwrap(store.entries.first?.id)
        let record = directory.appending(path: entryID.uuidString)
        let archivedBytes = try Data(contentsOf: record.appending(path: "Image.png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.appending(path: "Thumbnail.png").path))
        let pastedBytes = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(pastedBytes, archivedBytes)
        XCTAssertEqual(SHA256.hash(data: Data(try pixels(pastedBytes))),
                       SHA256.hash(data: Data(try pixels(encode(bands, bandHeight: 17)))))
    }

    func testAnnotatedBandsStayOnTheMainActorExportPath() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let (bands, _) = try makeFixture()
        let tiled = bands.makeImage()
        let line = ScreenshotEditorStroke(id: UUID(), tool: .line, start: CGPoint(x: 5, y: 9), end: CGPoint(x: 42, y: 65),
                                         color: .orange, width: 3, opacity: 1)
        let annotated = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(base: tiled, strokes: [line],
            effects: ScreenshotEditorEffects(base: tiled), effectOrigin: .zero, cornerRadiusPixels: 0))
        let annotatedBands = try XCTUnwrap(annotated.screenshotBands)
        XCTAssertFalse(annotatedBands.rendersOffMainActor)
        let plain = try XCTUnwrap(ScreenshotEditorRenderer.bandImage(base: tiled, strokes: [],
            effects: ScreenshotEditorEffects(base: tiled), effectOrigin: .zero, cornerRadiusPixels: 9)?.screenshotBands)
        XCTAssertTrue(plain.rendersOffMainActor)

        let result = ScreenshotPasteboard.copyWithBacking(annotated, to: pasteboard)
        XCTAssertTrue(result.copied)
        XCTAssertNil(result.backing)
        let pastedBytes = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(SHA256.hash(data: Data(try pixels(pastedBytes))),
                       SHA256.hash(data: Data(try pixels(encode(annotatedBands, bandHeight: 17)))))
    }

    func testConcurrentReadersReceiveTheSamePNG() async throws {
        let backing = ScreenshotClipboardBacking(raster: try makeRaster(width: 640, height: 480),
                                                 size: CGSize(width: 320, height: 240), compactionDelay: .zero)
        let results = await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<8 { group.addTask { backing.obtainPNGData() } }
            var collected: [Data?] = []
            for await data in group { collected.append(data) }
            return collected
        }
        let first = try XCTUnwrap(results.first ?? nil)
        XCTAssertEqual(results.count, 8)
        XCTAssertTrue(results.allSatisfy { $0 == first })
        XCTAssertFalse(backing.hasRawRaster)
        XCTAssertEqual(try pixels(first).count, 640 * 480 * 4)
    }

    func testCancelledReaderStillCompletesTheSharedBandedEncode() async throws {
        let (bands, _) = try makeFixture()
        let backing = try XCTUnwrap(ScreenshotClipboardBacking(bands: bands, compactionDelay: nil))
        let reader = Task.detached { () -> Data? in
            withUnsafeCurrentTask { $0?.cancel() }
            return backing.obtainPNGData()
        }
        let cancelledResult = await reader.value
        XCTAssertNotNil(cancelledResult, "A cancelled shelf write must not abort the encode the pasteboard also waits for")
        XCTAssertEqual(backing.obtainPNGData(), cancelledResult)
        XCTAssertEqual(SHA256.hash(data: Data(try pixels(try XCTUnwrap(cancelledResult)))),
                       SHA256.hash(data: Data(try pixels(encode(bands, bandHeight: 17)))))
    }
}
