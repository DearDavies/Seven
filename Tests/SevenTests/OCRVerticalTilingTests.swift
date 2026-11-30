import CoreGraphics
import XCTest
@testable import Seven

final class OCRVerticalTilingTests: XCTestCase {
    func testLongAndDenseThresholdsKeepOrdinaryImagesOnSinglePass() throws {
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(width: 2_000, height: 3_000)), .long)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(width: 2_001, height: 3_000)), .whole)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(width: 900, height: 2_999)), .whole)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(height: 1_800, rows: 120, pitch: 15)), .dense)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(height: 1_799, rows: 120, pitch: 14)), .whole)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(height: 1_980, rows: 112, pitch: 16, dark: true)), .whole)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(height: 2_200, rows: 128, pitch: 16)), .whole)
        XCTAssertEqual(try OCRVerticalTiling.strategy(for: raster(height: 1_800, rows: 119, pitch: 14)), .whole)
    }

    func testSlicePlanKeepsOverlapAndCoversBottomWithinBudget() {
        XCTAssertEqual(OCRVerticalTiling.slices(for: .whole, height: 2_200), [0..<2_200])
        XCTAssertEqual(OCRVerticalTiling.slices(for: .long, height: 3_000), [0..<1_280, 1_184..<2_464, 2_368..<3_000])
        XCTAssertEqual(OCRVerticalTiling.slices(for: .dense, height: 2_228), [0..<768, 672..<1_440, 1_344..<2_112, 2_016..<2_228])
        let slices = OCRVerticalTiling.slices(for: .long, height: 150_000)
        XCTAssertEqual(slices.count, OCRVerticalTiling.maximumTileCount)
        XCTAssertEqual(slices.first?.lowerBound, 0)
        XCTAssertEqual(slices.last?.upperBound, 150_000)
        for (a, b) in zip(slices, slices.dropFirst()) { XCTAssertEqual(a.upperBound - b.lowerBound, 96) }
    }

    func testOriginalBoxUsesBottomLeftAndPreservesUnscaledHorizontalCoordinates() {
        let frame = CGRect(x: 0.2, y: 0.25, width: 0.4, height: 0.10)
        let mapped = OCRVerticalTiling.originalBox(frame, slice: 672..<1_440, height: 2_000)
        XCTAssertEqual(mapped.minX, frame.minX, accuracy: 1e-10)
        XCTAssertEqual(mapped.width, frame.width, accuracy: 1e-10)
        XCTAssertEqual(mapped.minY, 0.376, accuracy: 1e-10)
        XCTAssertEqual(mapped.height, 0.0384, accuracy: 1e-10)
        let top = OCRVerticalTiling.originalBox(CGRect(x: 0, y: 0, width: 1, height: 1),
                                                slice: 0..<768, height: 2_000)
        XCTAssertEqual(top.maxY, 1, accuracy: 1e-10)
        let bottom = OCRVerticalTiling.originalBox(CGRect(x: 0, y: 0, width: 1, height: 1),
                                                   slice: 1_440..<2_000, height: 2_000)
        XCTAssertEqual(bottom.minY, 0, accuracy: 1e-10)
    }

    func testSeamChoosesCompleteCandidateAndKeepsFragmentsAndRepeatedRows() {
        let upper = 0..<768, lower = 672..<1_300
        let a = [
            line("Repeated", top: 710, slice: upper),
            line("Repeated", top: 726, slice: upper),
            line("Left", x: 0.10, width: 0.22, top: 742, slice: upper),
            line("Edqe", width: 0.24, top: 760, height: 8, slice: upper, confidence: 1)
        ]
        let b = [
            line("Repeated", top: 710, slice: lower),
            line("Repeated", top: 726, slice: lower),
            line("Right", x: 0.35, width: 0.20, top: 743, slice: lower),
            line("Edge intact", width: 0.26, top: 759, height: 11, slice: lower, confidence: 0.3),
            line("Repeated", top: 810, slice: lower)
        ]
        let kept = OCRVerticalTiling.merge([a, b], slices: [upper, lower], height: 1_300)
        XCTAssertEqual(kept.map(\.text), ["Repeated", "Repeated", "Left", "Right", "Edge intact", "Repeated"])
        XCTAssertEqual(kept[4].boundingBox.midY, 1 - 764.5 / 1_300, accuracy: 1e-10)
    }

    func testSeamMatchesEachCandidateOnceAndUsesConfidenceForEqualGeometry() {
        let a = 0..<768, b = 672..<1_440
        let upper = [line("wrong", top: 715, slice: a, confidence: 0.3)]
        let lower = [line("correct", top: 715, slice: b, confidence: 0.8),
                     line("neighbor", top: 715, slice: b, xOffset: 0.38)]
        let kept = OCRVerticalTiling.merge([upper, lower], slices: [a, b], height: 1_440)
        XCTAssertEqual(kept.map(\.text), ["correct", "neighbor"])
    }

    func testCancellationDuringSliceStopsBeforeStartingNextSlice() async throws {
        let image = try raster(height: 1_800)
        let plan = OCRVerticalTiling.slices(for: .dense, height: image.height)
        let gate = SliceGate()
        let task = Task {
            try await OCRVerticalTiling.recognize(in: image, slices: plan) { _ in await gate.read() }
        }
        await gate.waitForFirstSlice()
        task.cancel()
        await gate.releaseFirstSlice()
        do {
            _ = try await task.value
            XCTFail("Cancelled slices must not return text")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
    }

    func testSmallTextRetrySkipsOrdinaryImagesAndCompleteFirstPass() async throws {
        for image in [
            try raster(width: 479, height: 900, rows: 70, pitch: 12),
            try raster(width: 480, height: 899, rows: 70, pitch: 12),
            try raster(width: 480, height: 1_800, rows: 70, pitch: 12),
            try raster(width: 480, height: 900, rows: 69, pitch: 12),
            try raster(width: 480, height: 1_000, rows: 70, pitch: 13),
            try raster(width: 480, height: 900, rows: 70, pitch: 12, glyphHeight: 10)
        ] {
            let result = try await OCRVerticalTiling.retrySmallText(in: image, firstPass: []) { _ in
                XCTFail("Ordinary image must only use the first request")
                return []
            }
            XCTAssertEqual(result.retry, .none)
        }
        let image = try raster(width: 480, height: 900, rows: 70, pitch: 12)
        let original = smallTextLines(in: 0..<900, rows: 0..<60)
        let result = try await OCRVerticalTiling.retrySmallText(in: image, firstPass: original) { _ in
            XCTFail("Enough bands were already recognized")
            return []
        }
        XCTAssertEqual(result.retry, .none)
        XCTAssertEqual(result.lines, original)
    }

    func testSmallTextRetryUsesScaledTilesButReturnsSourceCoordinates() async throws {
        let image = try raster(width: 480, height: 900, rows: 70, pitch: 12)
        let original = smallTextLines(in: 0..<900, rows: 0..<50)
        let plan = OCRVerticalTiling.slices(for: .dense, height: 900)
        var calls = 0
        let result = try await OCRVerticalTiling.retrySmallText(in: image, firstPass: original) { scaled in
            let slice = plan[calls]
            calls += 1
            XCTAssertEqual(scaled.width, 720)
            XCTAssertEqual(scaled.height, Int(Double(slice.count) * 1.5))
            return smallTextLines(in: slice, rows: 0..<70)
        }
        XCTAssertEqual(result.retry, .accepted)
        XCTAssertEqual(result.tileCount, 2)
        XCTAssertEqual(result.lines.count, 70)
        let recovered = try XCTUnwrap(result.lines.first(where: { $0.text == "Row 65" }))
        let expected = try XCTUnwrap(smallTextLines(in: 0..<900, rows: 65..<66).first)
        XCTAssertEqual(recovered.boundingBox.midY, expected.boundingBox.midY, accuracy: 1e-10)
        XCTAssertEqual(recovered.boundingBox.height, expected.boundingBox.height, accuracy: 1e-10)
    }

    func testSmallTextRetryKeepsFirstPassWhenMoreFragmentsDoNotIncreaseCoverage() async throws {
        let image = try raster(width: 480, height: 900, rows: 70, pitch: 12)
        let original = smallTextLines(in: 0..<900, rows: 0..<50)
        let plan = OCRVerticalTiling.slices(for: .dense, height: 900)
        var calls = 0
        let result = try await OCRVerticalTiling.retrySmallText(in: image, firstPass: original) { _ in
            let slice = plan[calls]
            calls += 1
            let lines = smallTextLines(in: slice, rows: 0..<53)
            return lines + lines
        }
        XCTAssertEqual(result.retry, .keptFirstPass)
        XCTAssertEqual(result.tileCount, 2)
        XCTAssertEqual(result.lines, original)
    }

    func testSmallTextRetryCancelsWithoutReturningFirstPassOrStartingNextTile() async throws {
        let image = try raster(width: 480, height: 900, rows: 70, pitch: 12)
        let original = smallTextLines(in: 0..<900, rows: 0..<45)
        let gate = SliceGate()
        let task = Task {
            try await OCRVerticalTiling.retrySmallText(in: image, firstPass: original) { _ in await gate.read() }
        }
        await gate.waitForFirstSlice()
        task.cancel()
        await gate.releaseFirstSlice()
        do {
            _ = try await task.value
            XCTFail("Cancelled retry must not return a result")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
    }

    private func smallTextLines(in slice: Range<Int>, rows: Range<Int>) -> [OCRTextLine] {
        rows.compactMap { row in
            let top = 900 - row * 12 - 8
            guard top >= slice.lowerBound, top + 7 <= slice.upperBound else { return nil }
            return line("Row \(row)", top: top, height: 7, slice: slice)
        }
    }

    private func line(_ text: String, x: CGFloat = 0.10, width: CGFloat = 0.32, top: Int, height: Int = 10,
                      slice: Range<Int>, confidence: Float = 1, xOffset: CGFloat = 0) -> OCRTextLine {
        OCRTextLine(text: text, boundingBox: CGRect(x: x + xOffset, y: CGFloat(slice.upperBound - top - height) / CGFloat(slice.count),
                                                   width: width, height: CGFloat(height) / CGFloat(slice.count)),
                    confidence: confidence)
    }

    private func raster(width: Int = 256, height: Int, rows: Int = 0, pitch: Int = 15, dark: Bool = false,
                        glyphHeight: Int = 7) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: dark ? 0.15 : 0.98, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: dark ? 0.85 : 0.25, alpha: 1)
        for row in 0..<rows {
            for glyph in 0..<8 {
                context.fill(CGRect(x: 12 + glyph * 12, y: row * pitch + 1, width: 6, height: glyphHeight))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }
}

private actor SliceGate {
    private(set) var calls = 0
    private var firstSlice: CheckedContinuation<Void, Never>?
    private var begun: CheckedContinuation<Void, Never>?

    func read() async -> [OCRTextLine] {
        calls += 1
        if calls == 1 {
            await withCheckedContinuation { continuation in
                firstSlice = continuation
                begun?.resume()
                begun = nil
            }
        }
        return []
    }

    func waitForFirstSlice() async {
        if calls == 0 { await withCheckedContinuation { begun = $0 } }
    }

    func releaseFirstSlice() {
        firstSlice?.resume()
        firstSlice = nil
    }
}
