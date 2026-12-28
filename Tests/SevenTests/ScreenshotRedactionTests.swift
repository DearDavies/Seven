import AppKit
import XCTest
@testable import Seven

final class ScreenshotRedactionTests: XCTestCase {
    func testRecognizesCredentialEmailAndInternationalPhoneRanges() {
        let rules = ScreenshotRedactionRules()
        let header = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let jwt = [header, "sampleBody", "sampleSignature"].joined(separator: ".")
        let apiValue = "sk-proj-" + String(repeating: "Az07", count: 7)
        let appToken = "ghp_" + String(repeating: "R4xx", count: 9)
        let value = "Bearer " + String(repeating: "b2c3", count: 8)
        let samples = [
            "Mail: team+demo@example.org", apiValue, appToken, jwt, value,
            "US +1 (202) 555-0146", "UK +44 20 7946 0958", "日本 +81 3 1234 5678",
            "FR +33 1 42 68 53 00", "Tel: 020 7946 0958", "Telefon: 030 12345678",
            "téléphone : 01.42.68.53.00", "携帯: 090-1234-5678", "휴대폰: 010-1234-5678"
        ]
        for sample in samples {
            let matches = rules.ranges(in: sample)
            XCTAssertEqual(matches.count, 1, sample)
            if let match = matches.first { XCTAssertFalse(sample[match].isEmpty) }
        }

        let mixed = "💬 Send to team+demo@example.org today."
        XCTAssertEqual(rules.ranges(in: mixed).map { String(mixed[$0]) }, ["team+demo@example.org"])
        let privateLabel = "EC PRIVATE KEY"
        XCTAssertEqual(rules.privateKeyRow("-----BEGIN \(privateLabel)-----"), .begin(privateLabel))
        XCTAssertEqual(rules.privateKeyRow("-----END \(privateLabel)-----"), .end(privateLabel))
        XCTAssertNil(rules.privateKeyRow("-----BEGIN PUBLIC KEY-----"))
    }

    func testModernGitHubAppInstallationTokenMasksTheWholeValue() {
        let rules = ScreenshotRedactionRules()
        let jwt = ["eyJhbGciCToiSFMyNTYifQ", "eyB9", "aBcDe9xyzXz"].joined(separator: ".")
        let value = "ghs_1234567_" + jwt
        let input = "Installation: \(value)"
        XCTAssertEqual(rules.ranges(in: input).map { String(input[$0]) }, [value])
        XCTAssertTrue(rules.ranges(in: "Installation: ghs_1234567_example.text").isEmpty)
    }

    func testQuotedAssignmentsStillMaskOnlyTheCredential() {
        let rules = ScreenshotRedactionRules()
        let value = "DemoTest7Sample3Private5Value"
        for input in ["\"ACCESS_TOKEN\"                = \"\(value)\"",
                      "'access-token': '\(value)'",
                      "\"API_KEY\": \"\(value)\""] {
            XCTAssertEqual(rules.ranges(in: input).map { String(input[$0]) }, [value])
        }
        let nested = "proxy/" + "ghp_" + String(repeating: "Az07", count: 9)
        let nestedInput = "\"ACCESS_TOKEN\": \"\(nested)\""
        XCTAssertEqual(rules.ranges(in: nestedInput).map { String(nestedInput[$0]) }, [nested])
        XCTAssertTrue(rules.ranges(in: "\"PUBLIC_LABEL\": \"\(value)\"").isEmpty)
    }

    func testEmailMasksEntireValueWithAdjacentHanAndOCRWhitespace() {
        let rules = ScreenshotRedactionRules()
        let cases = [
            ("邮箱qa.team@example.org已确认", "qa.team@example.org"),
            (#"{"email": "dev. team@example.org", "retry":3}"#, "dev. team@example.org"),
            (#"{"email": "dev.team @ example.org", "retry":3}"#, "dev.team @ example.org"),
            (#"{"email": "dev.team @ example . org", "retry":3}"#, "dev.team @ example . org"),
            ("邮箱qa.teamCexample.org已确认", "qa.teamCexample.org"),
        ]
        for (input, value) in cases {
            XCTAssertEqual(rules.ranges(in: input).map { String(input[$0]) }, [value])
        }
        XCTAssertTrue(rules.ranges(in: "Website: qa.teamCexample.org").isEmpty)
        let prose = "Contact dev. team@example.org if needed."
        XCTAssertEqual(rules.ranges(in: prose).map { String(prose[$0]) }, ["team@example.org"])
    }

    func testLowConfidenceEmailRecoveryRequiresKnownFieldAndCompleteShape() {
        let rules = ScreenshotRedactionRules()
        let input = "邮箱qa.teamCexample.org 已确认"
        XCTAssertEqual(rules.ranges(in: input, confidence: 0.3).map { String(input[$0]) }, ["qa.teamCexample.org"])
        XCTAssertTrue(rules.ranges(in: input, confidence: 0.24).isEmpty)
        XCTAssertTrue(rules.ranges(in: "Website: qa.teamCexample.org", confidence: 0.3).isEmpty)
        XCTAssertTrue(rules.ranges(in: "qa.team@example.org", confidence: 0.3).isEmpty)
    }

    func testWrappedCredentialDoesNotSkipAnInterveningLineOrCrossColumns() throws {
        let headBox = CGRect(x: 65, y: 119, width: 160, height: 18)
        let tailBox = CGRect(x: 65, y: 66, width: 190, height: 18)
        let prefix = "ghp_" + "A7Z9DemoOnlyBr"
        let suffix = "Q4xY2cF6vT9uW8pL5jM8qN"
        let head = ScreenshotRedactionFragment(kind: .tokenStart, value: prefix, box: headBox, line: headBox)
        let tail = ScreenshotRedactionFragment(kind: .tokenContinuation, value: suffix, box: tailBox, line: tailBox)
        XCTAssertEqual(try ScreenshotRedactionFragment.joinedBoxes([head, tail], lines: [headBox, tailBox]),
                       [headBox, tailBox])

        let interruption = CGRect(x: 65, y: 92, width: 120, height: 18)
        XCTAssertTrue(try ScreenshotRedactionFragment.joinedBoxes([head, tail],
                                                                 lines: [headBox, interruption, tailBox]).isEmpty)

        let differentColumn = tailBox.offsetBy(dx: 450, dy: 0)
        let unrelated = ScreenshotRedactionFragment(kind: .tokenContinuation, value: suffix,
                                                    box: differentColumn, line: differentColumn)
        XCTAssertTrue(try ScreenshotRedactionFragment.joinedBoxes([head, unrelated],
                                                                 lines: [headBox, differentColumn]).isEmpty)
    }

    func testAdjacentOCRFragmentsRestoreAnEmailAndAnAlignedAssignment() throws {
        let rows: [(ScreenshotRedactionFragment.Kind, String, CGRect)] = [
            (.emailStart, "dev.", CGRect(x: 70, y: 120, width: 31, height: 18)),
            (.emailContinuation, "team@example.org", CGRect(x: 118, y: 120, width: 140, height: 18)),
            (.assignmentLabel(hasSeparator: false), "ACCESS_TOKEN", CGRect(x: 30, y: 65, width: 110, height: 18)),
            (.assignmentValue(hasSeparator: true), "DemoTest7Sample3Private5Value", CGRect(x: 350, y: 66, width: 200, height: 18))
        ]
        let fragments = rows.map { ScreenshotRedactionFragment(kind: $0.0, value: $0.1, box: $0.2, line: $0.2) }
        XCTAssertEqual(try ScreenshotRedactionFragment.joinedBoxes(fragments, lines: rows.map(\.2)),
                       [rows[0].2, rows[1].2, rows[3].2])
    }

    func testPrivateKeyPayloadAcceptsOCRLookAlikes() {
        let rules = ScreenshotRedactionRules()
        XCTAssertEqual(rules.privateKeyRow("АbCd7mQzХk2n9Pw4AbCd7mQzXk2n9Pw4"), .payload)
        XCTAssertNil(rules.privateKeyRow("Status: demo only"))
    }

    func testPrivateKeyBoundarySurvivesDroppedAndLongDashes() {
        let rules = ScreenshotRedactionRules()
        let label = "EC PRIVATE KEY"
        XCTAssertEqual(rules.privateKeyRow("----BEGIN \(label)-----"), .begin(label))
        XCTAssertEqual(rules.privateKeyRow("-----END \(label)-———-"), .end(label))
        XCTAssertNil(rules.privateKeyRow("BEGIN \(label)"))
    }

    func testPrivateKeyMaskKeepsSpacedColumnsIndependent() {
        typealias Row = ScreenshotRedactionRules.PrivateKeyRow
        let left = "EC PRIVATE KEY"
        let right = "RSA PRIVATE KEY"
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: width, height: height)
        }
        let leftRows: [(Row, CGRect)] = [
            (.begin(left), box(52, 275, 334, 17)),
            (.payload, box(52, 203, 595, 14)),
            (.payload, box(52, 165, 316, 13)),
            (.end(left), box(52, 110, 310, 16))
        ]
        let rightRows: [(Row, CGRect)] = [
            (.begin(right), box(719, 275, 346, 16)),
            (.payload, box(719, 219, 595, 14)),
            (.payload, box(719, 165, 316, 13)),
            (.end(right), box(721, 110, 322, 16))
        ]
        func byPosition(_ boxes: [CGRect]) -> [CGRect] {
            boxes.sorted { ($0.minX, $0.minY) < ($1.minX, $1.minY) }
        }
        XCTAssertEqual(byPosition(ScreenshotRedactionScanner.privateKeyBoxes(leftRows)), byPosition(leftRows.map(\.1)))
        XCTAssertEqual(byPosition(ScreenshotRedactionScanner.privateKeyBoxes(rightRows)), byPosition(rightRows.map(\.1)))
        XCTAssertEqual(byPosition(ScreenshotRedactionScanner.privateKeyBoxes(leftRows + rightRows)),
                       byPosition((leftRows + rightRows).map(\.1)))
    }

    func testPrivateKeyMaskDoesNotTakePayloadFromAnotherColumnOrDistantBlock() {
        let label = "PRIVATE KEY"
        let start = CGRect(x: 30, y: 320, width: 220, height: 12)
        let otherColumn = CGRect(x: 420, y: 286, width: 290, height: 12)
        let distant = CGRect(x: 30, y: 120, width: 290, height: 12)
        let end = CGRect(x: 30, y: 91, width: 210, height: 12)
        XCTAssertTrue(ScreenshotRedactionScanner.privateKeyBoxes([
            (.begin(label), start), (.payload, otherColumn), (.payload, distant), (.end(label), end)
        ]).isEmpty)
    }

    func testExplicitJWTLabelCoversTheOriginalRangeWithOCRErrors() {
        let rules = ScreenshotRedactionRules()
        let samples = [
            ["eyJhbGci0iJIUzI1NiJ9", "ZGVtbw", "c2FtcGx1U21n"].joined(separator: "."),
            ["eyJhbGciCToiSFMyNТYifQ", "ey9", "aВcDe9хyzХz"].joined(separator: ".")
        ]
        for value in samples {
            let text = "JWT: \(value)"
            XCTAssertEqual(rules.ranges(in: text).map { String(text[$0]) }, [value])
            XCTAssertTrue(rules.ranges(in: "Example: \(value)").isEmpty)
        }
    }

    func testValidLabeledJWTIsReturnedOnlyOnce() {
        let rules = ScreenshotRedactionRules()
        let header = Data(#"{"alg":"HS256"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let value = [header, "e30", "sampleSignature"].joined(separator: ".")
        let text = "JWT: \(value)"
        XCTAssertEqual(rules.ranges(in: text).map { String(text[$0]) }, [value])
        XCTAssertEqual(rules.ranges(in: value).map { String(value[$0]) }, [value])
    }

    func testExplicitJWTLabelAloneDoesNotMaskUnrelatedText() {
        let rules = ScreenshotRedactionRules()
        for text in ["JWT: example.com/path", "JWT: disabled", "JWT: eyExample.claim", "JWT: other.sample.suffix"] {
            XCTAssertTrue(rules.ranges(in: text).isEmpty, text)
        }
    }

    func testRejectsDatesVersionsShortNumbersAndCommonNumericIdentifiers() {
        let rules = ScreenshotRedactionRules()
        for sample in [
            "version 10.22.301", "2026-11-05 13:23:27", "date 05/11/2026", "11:23:49.505",
            "timestamp 1735735000000", "order 245-555-0146", "width: 12345678px", "font-size: 12.5px", "size 800",
            "label 12345", "SHA 01f915845de9e5fc39ad3219821b1120", "word..test@example.org", "a.a.a",
            "notAHeader.sampleBody.sampleSignature", "api_key=placeholderABC123456"
        ] {
            XCTAssertTrue(rules.ranges(in: sample).isEmpty, sample)
        }
    }

    func testTileCoordinatesUseBottomOriginAndPixelsBeforeMappingToPoints() {
        let tile = ScreenshotRedactionTile(columns: 120..<520, rows: 200..<500)
        let pixels = tile.pixelBox(CGRect(x: 0.25, y: 0.5, width: 0.25, height: 0.2), imageHeight: 1_000)
        XCTAssertEqual(pixels, CGRect(x: 220, y: 650, width: 100, height: 60))
        let points = ScreenshotRedactionTile.documentBox(pixels, pixels: CGSize(width: 800, height: 1000),
                                                         points: CGSize(width: 400, height: 500))
        XCTAssertEqual(points, CGRect(x: 106, y: 321, width: 58, height: 38))
        let clipped = ScreenshotRedactionTile.documentBox(CGRect(x: 0, y: 0, width: 10, height: 10),
                                                          pixels: CGSize(width: 800, height: 1000),
                                                          points: CGSize(width: 400, height: 500))
        XCTAssertEqual(clipped.origin, .zero)
    }

    func testExtremeTilesAreBoundedAndReachBothImageEdges() {
        let tiles = ScreenshotRedactionTile.make(width: 10_000, height: 6_001, pixelBudget: 900_000)
        XCTAssertGreaterThan(tiles.count, 1)
        XCTAssertTrue(tiles.allSatisfy { $0.columns.count * $0.rows.count <= 900_000 })
        XCTAssertEqual(tiles.first?.columns.lowerBound, 0)
        XCTAssertEqual(tiles.first?.rows.lowerBound, 0)
        XCTAssertEqual(tiles.last?.columns.upperBound, 10_000)
        XCTAssertEqual(tiles.last?.rows.upperBound, 6_001)
        XCTAssertGreaterThan(tiles[0].columns.upperBound, tiles[1].columns.lowerBound)
    }

    @MainActor func testGrayRasterCanBeCroppedIntoAnRGBBandForRedaction() throws {
        let gray = try XCTUnwrap(CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8,
                                           bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue))
        gray.setFillColor(gray: 0.5, alpha: 1)
        gray.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        let raster = try XCTUnwrap(gray.makeImage())
        let image = NSImage(cgImage: raster, size: CGSize(width: 8, height: 6))
        XCTAssertEqual(ScreenshotSaving.cgImage(image)?.colorSpace?.model, .monochrome)

        let source = try XCTUnwrap(ScreenshotBandImage.rasterSource(image, minimumPixels: 0))
        let crop = try XCTUnwrap(source.bitmap(rows: 1..<4, columns: 2..<6))
        XCTAssertEqual(crop.width, 4)
        XCTAssertEqual(crop.height, 3)
        XCTAssertEqual(crop.colorSpace?.model, .rgb)
        let pixels = try XCTUnwrap(crop.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(pixels[0], 0)
        XCTAssertEqual(pixels[0], pixels[1])
        XCTAssertEqual(pixels[1], pixels[2])
        XCTAssertEqual(pixels[3], 255)
    }

    @MainActor func testBandCropRendersOnlyTheRequestedTopRightPixels() throws {
        let source = ScreenshotBandImage(width: 4, height: 4, size: CGSize(width: 4, height: 4)) { context in
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            context.fill(CGRect(x: 2, y: 2, width: 2, height: 2))
        }
        let crop = try XCTUnwrap(source.bitmap(rows: 0..<2, columns: 2..<4))
        XCTAssertEqual(crop.width, 2)
        XCTAssertEqual(crop.height, 2)
        let data = try XCTUnwrap(crop.data)
        let pixels = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 16))
        XCTAssertEqual(pixels, Array(repeating: [UInt8(0), 255, 0, 255], count: 4).flatMap { $0 })
    }

    @MainActor func testDetectedBatchRespectsMosaicStyleDeduplicatesAndUndoesAsOne() {
        let canvas = ScreenshotEditorCanvas(image: NSImage(size: CGSize(width: 100, height: 80)))
        canvas.tool = .mosaic
        canvas.width = 7
        canvas.blurred = true
        let first = CGRect(x: 10, y: 10, width: 40, height: 10)
        let second = CGRect(x: 10, y: 40, width: 40, height: 10)
        canvas.addDetectedRedactions([first, second, first.offsetBy(dx: 0, dy: 1)])
        let strokes = canvas.document.visible
        XCTAssertEqual(strokes.count, 2)
        XCTAssertTrue(strokes.allSatisfy { $0.tool == .mosaic && $0.width == 7 && $0.blurred })
        canvas.addDetectedRedactions([first, second])
        XCTAssertEqual(canvas.document.visible.map(\.id), strokes.map(\.id))
        canvas.undoEdit()
        XCTAssertTrue(canvas.document.visible.isEmpty)
        canvas.redoEdit()
        XCTAssertEqual(canvas.document.visible, strokes)
        if let firstStroke = strokes.first { canvas.selected = firstStroke.id }
        XCTAssertTrue(canvas.deleteSelected())
        XCTAssertEqual(canvas.document.visible.count, 1)
        canvas.undoEdit()
        XCTAssertEqual(canvas.document.visible, strokes)
        canvas.undoEdit()
        XCTAssertTrue(canvas.document.visible.isEmpty)
    }

    @MainActor func testVisionReturnsADocumentBoxForAnEmailInRenderedPixels() async throws {
        let size = CGSize(width: 640, height: 320)
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            NSAttributedString(string: "demo@example.org", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 34, weight: .regular),
                .foregroundColor: NSColor.black
            ]).draw(at: CGPoint(x: 90, y: 205))
            return true
        }

        let boxes = try await ScreenshotRedactionScanner.scan(image, worker: OCRWorkerClient.testing)
        let box = try XCTUnwrap(boxes.first)
        XCTAssertEqual(boxes.count, 1)
        XCTAssertTrue(box.contains(CGPoint(x: 150, y: 223)))
        XCTAssertGreaterThan(box.minY, 185)
        XCTAssertLessThan(box.maxY, 260)
    }

    @MainActor func testVisionMasksBothRowsOfWrappedStandaloneGitHubToken() async throws {
        let size = CGSize(width: 940, height: 225)
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 24, weight: .regular),
                .foregroundColor: NSColor.black
            ]
            let prefix = "GitHub token: ghp_" + "A7Z9DemoOnlyBr"
            NSAttributedString(string: prefix, attributes: attributes).draw(at: CGPoint(x: 50, y: 150))
            NSAttributedString(string: "Q4xY2cF6vT9uW8pL5jM8qN", attributes: attributes)
                .draw(at: CGPoint(x: 243, y: 113))
            NSAttributedString(string: "Audit status: ready", attributes: attributes)
                .draw(at: CGPoint(x: 50, y: 51))
            return true
        }
        let boxes = try await ScreenshotRedactionScanner.scan(image, worker: OCRWorkerClient.testing)
        XCTAssertEqual(boxes.count, 2)
        XCTAssertTrue(boxes.contains { $0.contains(CGPoint(x: 350, y: 165)) })
        XCTAssertTrue(boxes.contains { $0.contains(CGPoint(x: 350, y: 128)) })
        XCTAssertFalse(boxes.contains { $0.contains(CGPoint(x: 120, y: 65)) })
    }

    @MainActor func testClosingEditorDiscardsLateScan() async throws {
        _ = NSApplication.shared
        let editor = makeScreenshotEditorForTesting(image: NSImage(size: CGSize(width: 100, height: 80)),
                                                    preferences: ScreenshotToolPreferences())
        let content = try XCTUnwrap(editor.window?.contentView)
        let canvas = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? ScreenshotEditorCanvas }.first)
        canvas.tool = .mosaic
        editor.allowsOneClickRedaction = true
        let started = expectation(description: "redaction recognizer started")
        let returned = expectation(description: "late recognizer result returned")
        var releaseScan: CheckedContinuation<[CGRect], Never>?
        var cancelled = false
        editor.recognizeSensitiveRegions = { _ in
            let result = await withCheckedContinuation { continuation in
                releaseScan = continuation
                started.fulfill()
            }
            cancelled = Task.isCancelled
            returned.fulfill()
            return result
        }
        editor.redactSensitiveRegions()
        await fulfillment(of: [started], timeout: 1)
        editor.close()
        releaseScan?.resume(returning: [CGRect(x: 10, y: 10, width: 16, height: 8)])
        await fulfillment(of: [returned], timeout: 1)
        XCTAssertTrue(cancelled)
        XCTAssertTrue(canvas.document.visible.isEmpty)
    }
}
