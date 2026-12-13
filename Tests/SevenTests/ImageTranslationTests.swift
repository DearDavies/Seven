import AppKit
import CryptoKit
import ImageIO
import XCTest
@testable import Seven

final class ImageTranslationTests: XCTestCase {
    @MainActor func testUsesLiteralFirstServiceAndSnapshotsItBeforeReordering() async throws {
        let name = "ImageTranslationTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let google = RecordingOnlineTranslator(result: "谷歌")
        let youdao = RecordingOnlineTranslator(result: "有道")
        let model = TranslationModel(youdaoService: youdao, googleService: google,
                                     credentials: EmptyImageTranslationCredentials(), settings: SettingsStore(defaults: defaults))
        model.serviceInstances = [ServiceInstance(provider: .google, enabled: false), ServiceInstance(provider: .youdao)]
        XCTAssertThrowsError(try model.imageTranslationPlan()) { error in
            XCTAssertEqual((error as? TranslationError)?.issue,
                           .key("imageTranslation.disabledService", .text(ServiceProvider.google.title)))
        }
        model.serviceInstances[0].enabled = true
        let plan = try model.imageTranslationPlan()
        model.serviceInstances.reverse()
        XCTAssertEqual(try model.imageTranslationPlan().service, .youdao)
        let outcome = try await plan.translate([line("Network settings", y: 0.7)],
            target: "zh-Hans", source: "en", apple: unexpectedApple)
        XCTAssertEqual(outcome.blocks.first?.translation, "谷歌")
        let googleCalls = await google.calls
        let youdaoCalls = await youdao.calls
        XCTAssertEqual(googleCalls, ["Network settings"])
        XCTAssertEqual(youdaoCalls, [])
        XCTAssertTrue(model.serviceResults.isEmpty)
    }

    @MainActor func testExplicitServiceChoiceDoesNotChangeTheDefaultOrder() throws {
        let name = "ImageTranslationTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = TranslationModel(credentials: EmptyImageTranslationCredentials(), settings: SettingsStore(defaults: defaults))
        model.serviceInstances = [ServiceInstance(provider: .google), ServiceInstance(provider: .youdao)]
        XCTAssertEqual(try model.imageTranslationPlan(using: .youdao).service, .youdao)
        XCTAssertEqual(try model.imageTranslationPlan().service, .google)
        model.serviceInstances.removeLast()
        XCTAssertThrowsError(try model.imageTranslationPlan(using: .youdao))
    }

    @MainActor func testSkipsDamagedTextAndKeepsFailureAtItsOwnCoordinates() async throws {
        let recorder = RecordingOnlineTranslator(result: "网络设置", failOn: "Connect now")
        let plan = testPlan(recorder)
        let outcome = try await plan.translate([
            line("Network settings", y: 0.85),
            line("Connect now", y: 0.65),
            line("Network settings", y: 0.45),
            line("1920 × 1080", y: 0.25),
            line("Un\u{FFFD}clear", y: 0.05, confidence: 0.2)
        ], apple: unexpectedApple)
        XCTAssertEqual(outcome.blocks.map(\.translation), ["网络设置", nil, "网络设置", nil, nil])
        XCTAssertEqual(outcome.blocks.map(\.issue), [nil, .translationFailed(TranslationError.empty.issue), nil, nil, .uncertainRecognition])
        XCTAssertEqual(outcome.blocks[1].rect.minY, 0.65, accuracy: 0.0001)
        let calls = await recorder.calls
        XCTAssertEqual(calls.sorted(), ["Connect now", "Network settings"])
    }

    @MainActor func testImageTranslationDistinguishesUnsupportedSourceAndTargetLanguages() async throws {
        let plan = ImageTranslationPlan(service: .youdao, serviceName: "Youdao", engine: .text { _, _, _ in
            XCTFail("Unsupported languages must be caught before sending a request")
            return ""
        }, source: "en", target: "zh-Hans", primary: "zh-Hans", secondary: "en")
        let lines = [line("Network settings", y: 0.6)]
        let unsupportedTarget = try await plan.translate(lines, target: "sw", apple: unexpectedApple)
        let unsupportedSource = try await plan.translate(lines, source: "sw", apple: unexpectedApple)
        let unsupportedPair = try await plan.translate(lines, target: "pt", apple: unexpectedApple)
        XCTAssertEqual(unsupportedTarget.issue, .key("imageTranslation.unsupportedTarget", .text("Youdao"), .language("sw")))
        XCTAssertEqual(unsupportedSource.issue, .key("imageTranslation.unsupportedSource", .text("Youdao"), .language("sw")))
        XCTAssertEqual(unsupportedPair.issue, .key("imageTranslation.unsupportedPair", .text("Youdao"), .language("en"), .language("pt")))
    }

    @MainActor func testAppleTranslatesASingleShortLabelWithASupportedSourceCandidate() async throws {
        let plan = ImageTranslationPlan(service: .appleTranslation, serviceName: "Apple", engine: .apple(InstalledImageTranslationLanguages()),
            source: LanguageCatalog.automatic, target: "zh-Hans", primary: "zh-Hans", secondary: "en")
        let outcome = try await plan.translate([line("Open", y: 0.5)]) { texts, source, target in
            XCTAssertEqual(texts, ["Open"])
            XCTAssertEqual(source, "en")
            XCTAssertEqual(target, "zh-Hans")
            return ["打开"]
        }
        XCTAssertEqual(outcome.blocks.first?.translation, "打开")
        XCTAssertNil(outcome.issue)
    }

    @MainActor func testAppleMissingPackDuringTranslationAsksForTheDownload() async throws {
        let notInstalled = try XCTUnwrap(appleNotInstalledError() ?? { throw XCTSkip("Installed-only Apple Translation sessions require macOS 26") }())
        let plan = ImageTranslationPlan(service: .appleTranslation, serviceName: "Apple", engine: .apple(InstalledImageTranslationLanguages()),
            source: LanguageCatalog.automatic, target: "zh-Hans", primary: "zh-Hans", secondary: "en")
        let outcome = try await plan.translate([line("Open", y: 0.5)]) { _, _, _ in throw notInstalled }
        XCTAssertNil(outcome.blocks.first?.translation)
        XCTAssertEqual(outcome.issue, .key("downloadTheLanguagePacksToUseApple", .languages(["en", "zh-Hans"])))
    }

    @MainActor func testAmbiguousShortBlockUsesTheImageLanguage() async throws {
        let plan = ImageTranslationPlan(service: .youdao, serviceName: "Youdao", engine: .text { _, source, _ in
            XCTAssertEqual(source, "en")
            return "示例"
        }, source: LanguageCatalog.automatic, target: "zh-Hans", primary: "zh-Hans", secondary: "fr")
        let outcome = try await plan.translate([
            line("Read this document carefully before changing the network preferences on your computer.", y: 0.72),
            line("OK", y: 0.4)
        ], apple: unexpectedApple)
        XCTAssertEqual(outcome.blocks.compactMap(\.translation).count, 2)
        XCTAssertNil(outcome.issue)
    }

    @MainActor func testLowVisionScoreDoesNotSkipAReadableChineseStatusLine() async throws {
        let translator = RecordingOnlineTranslator(result: "Took 6 minutes 24 seconds")
        let plan = testPlan(translator)
        let text = "用时 6 分钟 24 秒"
        let result = try await plan.translate([line(text, y: 0.7, confidence: 0.30)],
            target: "en", source: "zh-Hans", apple: unexpectedApple)
        XCTAssertEqual(result.blocks.first?.translation, "Took 6 minutes 24 seconds")
        XCTAssertNil(result.blocks.first?.issue)
        let sent = await translator.calls
        XCTAssertEqual(sent, [text])
    }

    @MainActor func testTranslationDoesNotSendAccountIdentifiersOrPlayerChrome() async throws {
        let translator = RecordingOnlineTranslator(result: "15 小时前")
        let outcome = try await testPlan(translator).translate([
            line("Blink.new @blinkdotnew", y: 0.83),
            line("15 h", y: 0.68),
            line("01:12 / 01:12 c", y: 0.40),
            line("CC", y: 0.20)
        ], apple: unexpectedApple)
        let sent = await translator.calls
        XCTAssertEqual(sent, ["15 h"])
        XCTAssertEqual(outcome.blocks.map(\.translation), [nil, "15 小时前", nil, nil])
    }

    @MainActor func testImageTranslationPreservesSeparateNamesAndSourceCode() async throws {
        let translator = RecordingOnlineTranslator(result: "已邀请")
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat) -> OCRTextLine {
            OCRTextLine(text: text, boundingBox: CGRect(x: x, y: y, width: 0.10, height: 0.03))
        }
        let outcome = try await testPlan(translator).translate([
            label("Grok", 0.12, 0.84), label("@grok", 0.31, 0.84),
            label("Sam", 0.17, 0.62), label("Fabrica", 0.17, 0.55),
            label("Invite", 0.40, 0.62), label("Added", 0.40, 0.55),
            line("const parsedqty =", y: 0.44),
            line("number (rawqty.replace(/./", y: 0.32),
            line("payload.quantity;", y: 0.20),
            label("English", 0.62, 0.83),
            label("Weiter", 0.62, 0.69),
            line("Visit example.com; then sign in.", y: 0.14),
            line("Quantity:", y: 0.06)
        ], apple: unexpectedApple)
        let calls = await translator.calls
        XCTAssertEqual(calls.sorted(), [
            "Added", "English", "Invite", "Quantity:", "Visit", "Visit [[SEVEN_1]]; then sign in.", "Weiter", "; then sign in."
        ].sorted())
        let preserved = outcome.blocks.filter { $0.translation == nil }.map(\.original)
        XCTAssertTrue(preserved.contains("Grok"))
        XCTAssertTrue(preserved.contains("Fabrica"))
    }

    @MainActor func testAnalyticsIconMisreadAsLettersDoesNotSendTheCount() async throws {
        let translator = RecordingOnlineTranslator(result: "打开面板")
        let outcome = try await testPlan(translator).translate([
            line("lll 516K", y: 0.86),
            line("IıI 515K", y: 0.65),
            line("ili 516K", y: 0.54),
            line("Open the panel", y: 0.44)
        ], apple: unexpectedApple)
        let sent = await translator.calls
        XCTAssertEqual(sent, ["Open the panel"])
        XCTAssertEqual(outcome.blocks.map(\.translation), [nil, nil, nil, "打开面板"])
        XCTAssertTrue(outcome.blocks.allSatisfy { $0.issue == nil })
    }

    func testCommaWrappedBodyKeepsContextAcrossALargerLineGap() {
        let lines = [
            OCRTextLine(text: "Pixel knows who does what, works with the right people, takes initiative,",
                        boundingBox: CGRect(x: 0.12, y: 0.73, width: 0.76, height: 0.027)),
            OCRTextLine(text: "hires other Pixels and delegates work.",
                        boundingBox: CGRect(x: 0.12, y: 0.682, width: 0.40, height: 0.026), confidence: 0.35)
        ]
        let blocks = ImageTranslationBlock.group(lines)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks.first?.sourceLines.map(\.text), lines.map(\.text))
    }

    func testSmallOCRBoxOverlapKeepsNeighborAndPlacesBodyInline() throws {
        let input = try fixture()
        let body = ImageTranslationBlock(original: "Body", rect: CGRect(x: 0.16, y: 0.53, width: 0.65, height: 0.13),
                                         confidence: 1, translation: "这是一段正文")
        let following = ImageTranslationBlock(original: "Next", rect: CGRect(x: 0.16, y: 0.43, width: 0.65, height: 0.108),
                                              confidence: 1)
        let result = try ImageTranslationRenderer.render(input, blocks: [body, following])
        XCTAssertEqual(result.replacedCount, 1)
        XCTAssertEqual(try pixel(in: result.image, x: 120, y: 125), try pixel(in: input, x: 120, y: 125))
    }

    func testWhitePlayerInkIsErasedWithoutPaintingOverThePanelEdge() throws {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8,
            bytesPerRow: 1440, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.63, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 240))
        context.setFillColor(CGColor(gray: 0.11, alpha: 1))
        context.fill(CGRect(x: 65, y: 116, width: 160, height: 41))
        context.setFillColor(CGColor(gray: 0.99, alpha: 1))
        for x in stride(from: 96, through: 204, by: 6) {
            context.fill(CGRect(x: x, y: 130, width: 2, height: 8))
        }
        let original = try XCTUnwrap(context.makeImage())
        let action = ImageTranslationBlock(original: "Watch again", rect: CGRect(x: 0.24, y: 0.51, width: 0.47, height: 0.10),
                                           confidence: 1, translation: "重播")
        let result = try ImageTranslationRenderer.render(original, blocks: [action])
        XCTAssertEqual(result.replacedCount, 1)
        XCTAssertEqual(try pixel(in: result.image, x: 230, y: 134), try pixel(in: original, x: 230, y: 134))
        XCTAssertEqual(try pixel(in: result.image, x: 204, y: 134), try pixel(in: original, x: 204, y: 144))
    }

    @MainActor func testTitleReplacementPreservesAttachedLogoAndErasesTheEntireTitle() throws {
        let (original, bounds) = try bannerFixture()
        let title = ImageTranslationBlock(original: "T PRODUCT TITLE", rect: bounds, confidence: 1, translation: "标题")
        let result = try ImageTranslationRenderer.render(original, blocks: [title])
        XCTAssertEqual(result.replacedCount, 1)
        let glyphBackdrop = try pixel(in: original, x: 325, y: 132)
        XCTAssertEqual(try pixel(in: result.image, x: 306, y: 132), glyphBackdrop)
        let logoRect = CGRect(x: 36, y: 240 - 175, width: 56, height: 77)
        let oldLogo = try XCTUnwrap(original.cropping(to: logoRect))
        let newLogo = try XCTUnwrap(result.image.cropping(to: logoRect))
        let size = CGSize(width: logoRect.width, height: logoRect.height)
        XCTAssertEqual(ScreenshotSaving.data(NSImage(cgImage: newLogo, size: size), format: .png),
                       ScreenshotSaving.data(NSImage(cgImage: oldLogo, size: size), format: .png))
    }

    func testLogoContaminationTriggersLocalOCRDespiteHighConfidence() async throws {
        let (image, bounds) = try bannerFixture()
        let first = OCRTextLine(text: "V ATLAS STUDIO", boundingBox: bounds, confidence: 1)
        let second = OCRTextLine(text: "ATLAS STUDIO", boundingBox: CGRect(x: 0.04, y: 0.15, width: 0.91, height: 0.7), confidence: 1)
        let recognizer = ImageTranslationLocalRecognizer(
            primary: ImageTranslationRecognizer(lines: [first]),
            retry: ImageTranslationRecognizer(lines: [second])
        )
        let result = try await recognizer.recognizeText(in: image)
        let corrected = try XCTUnwrap(result.lines.first)
        XCTAssertEqual(corrected.text, "ATLAS STUDIO")
        XCTAssertGreaterThan(corrected.boundingBox.minX, 0.25)
        XCTAssertEqual(corrected.boundingBox.maxX, first.boundingBox.maxX, accuracy: 0.001)
    }

    func testAntialiasedEdgesDoNotReplaceDarkBodyTextWithGray() throws {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 360, height: 180, bitsPerComponent: 8,
            bytesPerRow: 1440, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 180))
        context.setFillColor(CGColor(srgbRed: 0.75, green: 0.76, blue: 0.77, alpha: 1))
        for x in stride(from: 45, to: 305, by: 10) {
            context.fill(CGRect(x: x, y: 75, width: 6, height: 24))
        }
        context.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.16, alpha: 1))
        for x in stride(from: 47, to: 305, by: 10) {
            context.fill(CGRect(x: x, y: 75, width: 2, height: 24))
        }
        let original = try XCTUnwrap(context.makeImage())
        let block = ImageTranslationBlock(original: "Source text",
            rect: CGRect(x: 40.0 / 360, y: 74.0 / 180, width: 270.0 / 360, height: 27.0 / 180),
            confidence: 1, translation: "Translated text")
        let rendered = try ImageTranslationRenderer.render(original, blocks: [block])
        XCTAssertEqual(rendered.replacedCount, 1)
        let sourceInk = try pixel(in: original, x: 47, y: 85)
        let foreground = try (74..<101).flatMap { y in
            try (42..<150).map { x in try pixel(in: rendered.image, x: x, y: y)[0] }
        }.min()
        XCTAssertLessThanOrEqual(try XCTUnwrap(foreground), sourceInk[0] + 10)
    }

    func testLowContrastTextUsesItsOriginalVisualWeight() throws {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8,
            bytesPerRow: 800, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.04, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.setFillColor(CGColor(gray: 0.13, alpha: 1))
        for x in stride(from: 22, through: 150, by: 8) {
            context.fill(CGRect(x: x, y: 45, width: 4, height: 12))
        }
        let input = try XCTUnwrap(context.makeImage())
        let block = ImageTranslationBlock(original: "Draft", rect: CGRect(x: 0.10, y: 0.40, width: 0.72, height: 0.22),
                                          confidence: 1, translation: "草稿")
        let result = try ImageTranslationRenderer.render(input, blocks: [block])
        XCTAssertEqual(result.replacedCount, 1)
        var maxRed: UInt8 = 0
        for x in 20..<80 {
            for y in 40..<62 {
                maxRed = max(maxRed, try pixel(in: result.image, x: x, y: y)[0])
            }
        }
        let backdrop = try pixel(in: input, x: 20, y: 47)[0]
        let originalInk = try pixel(in: input, x: 23, y: 47)[0]
        XCTAssertGreaterThan(maxRed, backdrop + 10)
        XCTAssertLessThanOrEqual(maxRed, originalInk + 2)
    }

    @MainActor func testProviderDroppingPlaceholdersCannotRewriteALinkOrAccount() async throws {
        var calls: [String] = []
        let plan = ImageTranslationPlan(service: .google, serviceName: "Test", engine: .text { text, _, _ in
            calls.append(text)
            return text == "Visit" ? "访问" : "错误返回"
        }, source: "en", target: "zh-Hans", primary: "zh-Hans", secondary: "en")
        let outcome = try await plan.translate([line("Visit blink.new @blinkdotnew", y: 0.75)], apple: unexpectedApple)
        XCTAssertEqual(outcome.blocks.first?.translation, "访问 blink.new @blinkdotnew")
        XCTAssertEqual(calls.last, "Visit")
        XCTAssertFalse(calls.contains { $0.contains("blink.new") || $0.contains("@blinkdotnew") })
        let header = "Blink.new @blinkdotnew · 15 h"
        let time = try XCTUnwrap(ImageTranslationTextPolicy.relativeTimeRange(in: header))
        XCTAssertEqual(String(header[time]), "15 h")
    }

    func testLocalReviewRetriesOnlyUncertainLinesAndKeepsTheOriginalPosition() async throws {
        let questionable = line("用时 6 分钟 24 秒", y: 0.64, confidence: 0.3)
        let confident = line("Other recognized text", y: 0.4, confidence: 0.9)
        let redacted = line("Private data", y: 0.2, confidence: 0.25)
        let retry = LocalReviewRecorder(text: "用时6分钟24秒")
        let recognizer = ImageTranslationLocalRecognizer(
            primary: ImageTranslationRecognizer(lines: [questionable, confident, redacted]), retry: retry,
            redactions: [CGRect(x: 0, y: 0.18, width: 1, height: 0.12)]
        )
        let result = try await recognizer.recognizeText(in: fixture())
        let crops = await retry.crops
        XCTAssertEqual(crops.count, 1)
        XCTAssertLessThan(try XCTUnwrap(crops.first?.height), 40)
        XCTAssertEqual(result.lines, [OCRTextLine(text: "用时6分钟24秒", boundingBox: questionable.boundingBox, confidence: 0.3),
                                      confident, redacted])
    }

    @MainActor func testRedactedTextIsExcludedAndCancellationCannotPublishALateImage() async throws {
        let translator = PausedOnlineTranslator()
        let started = expectation(description: "An unredacted block reaches the service")
        await translator.observeNextCall(started)
        let session = ScreenshotImageTranslation()
        let image = NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120))
        let plan = testPlan(translator)
        session.start(image, plan: plan, source: nil, target: nil,
                      redactions: [CGRect(x: 0, y: 0.7, width: 1, height: 0.2)],
                      recognize: ImageTranslationRecognizer(lines: [
                        line("Example hidden text", y: 0.7), line("Visible label", y: 0.3)
                      ]), translateApple: unexpectedApple)
        await fulfillment(of: [started], timeout: 3)
        session.reset()
        await translator.resume()
        let calls = await translator.calls
        XCTAssertEqual(calls, ["Visible label"])
        XCTAssertNil(session.displayedLayout)
        XCTAssertFalse(session.isRunning)
        guard case .idle = session.state else { return XCTFail("Cancelled session must remain idle") }
    }

    func testRasterChangesOnlyTheTranslatedRegionAndKeepsOriginalPixelsOutsideIt() throws {
        let input = try fixture()
        let block = ImageTranslationBlock(original: "Text", rect: CGRect(x: 0.15, y: 0.45, width: 0.55, height: 0.22),
                                          confidence: 1, translation: "Translated")
        let result = try ImageTranslationRenderer.render(input, blocks: [block])
        XCTAssertEqual(result.image.width, input.width)
        XCTAssertEqual(result.image.height, input.height)
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(try pixel(in: result.image, x: 2, y: 2), try pixel(in: input, x: 2, y: 2))
        XCTAssertNotEqual(try pixel(in: result.image, x: 190, y: 149), try pixel(in: input, x: 190, y: 149))
    }

    func testComplexBackgroundKeepsNonTextPixelsInsideTheOCRBox() throws {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8,
            bytesPerRow: 1440, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 240))
        context.setFillColor(CGColor(gray: 0.88, alpha: 1))
        context.fill(CGRect(x: 0, y: 126, width: 360, height: 26))
        context.setFillColor(CGColor(red: 0.09, green: 0.24, blue: 0.56, alpha: 1))
        context.fill(CGRect(x: 100, y: 132, width: 45, height: 14))
        let original = try XCTUnwrap(context.makeImage())
        let block = ImageTranslationBlock(original: "Open", rect: CGRect(x: 0.15, y: 0.45, width: 0.60, height: 0.24),
                                          confidence: 1, translation: "打开")
        let result = try ImageTranslationRenderer.render(original, blocks: [block])
        XCTAssertEqual(result.replacedCount, 1)
        XCTAssertEqual(try pixel(in: result.image, x: 215, y: 136), try pixel(in: original, x: 215, y: 136))
        let sourceInkChanges = try (100..<145).contains { x in
            try pixel(in: result.image, x: x, y: 134) != pixel(in: original, x: x, y: 134)
        }
        XCTAssertTrue(sourceInkChanges)
    }

    func testPreparedLayoutsReusePreviouslyPlacedGlyphsAndExportWithoutSelection() throws {
        let original = try fixture()
        var first = ImageTranslationBlock(original: "Settings", rect: CGRect(x: 0.14, y: 0.55, width: 0.62, height: 0.12),
                                          confidence: 1, translation: "网络设置")
        var second = ImageTranslationBlock(original: "Section", rect: CGRect(x: 0.14, y: 0.28, width: 0.62, height: 0.12),
                                           confidence: 1)
        let preview = try ImageTranslationRenderer.prepare(original, blocks: [first, second])
        let bounds = preview.pixelSize
        let firstPoint = CGPoint(x: bounds.width * 0.146, y: bounds.height * 0.60)
        let firstHit = try XCTUnwrap(preview.hit(firstPoint, nearest: true))
        second.translation = "另一块文字"
        let complete = try ImageTranslationRenderer.prepare(original, blocks: [first, second], previous: preview)
        XCTAssertEqual(complete.hit(firstPoint, nearest: true), firstHit)
        let selection = ImageTranslationSelection(anchor: .init(block: 0, offset: 1), focus: .init(block: 1, offset: 2))
        XCTAssertEqual(complete.selectedText(selection), "络设置\n另一")
        let exported = try ImageTranslationRenderer.materialize(complete)
        XCTAssertEqual(try pixel(in: exported, x: 2, y: 2), try pixel(in: original, x: 2, y: 2))
        first.translation = nil
        XCTAssertEqual(try ImageTranslationRenderer.prepare(original, blocks: [first]).replacedCount, 0)
    }

    func testLongLineUsesSafeSameRowSpaceBeforeShrinking() throws {
        let input = try fixture()
        let label = ImageTranslationBlock(original: "Long line",
            rect: CGRect(x: 0.22, y: 0.5625, width: 0.34, height: 0.075),
            confidence: 1, translation: "The full translated line fits")
        let layout = try ImageTranslationRenderer.prepare(input, blocks: [label])
        XCTAssertEqual(layout.replacedCount, 1)
        XCTAssertNotNil(layout.hit(CGPoint(x: 218, y: 145)))
    }

    func testClippedGradientButtonErasesSourceAndCentersTranslationWithinVisibleSurface() throws {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8,
            bytesPerRow: 1440, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 240))
        for y in 108..<151 {
            let gray = 0.65 + CGFloat(y - 108) * 0.007
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 96, y: y, width: 132, height: 1))
        }
        context.setFillColor(CGColor(srgbRed: 0.09, green: 0.09, blue: 0.09, alpha: 1))
        for x in stride(from: 123, through: 201, by: 6) {
            context.fill(CGRect(x: x, y: 108, width: 2, height: 16))
        }
        let input = try XCTUnwrap(context.makeImage())
        let label = ImageTranslationBlock(original: "Invite",
            rect: CGRect(x: 122.0 / 360, y: 105.0 / 240, width: 84.0 / 360, height: 20.0 / 240),
            confidence: 1, translation: "邀请")
        let layout = try ImageTranslationRenderer.prepare(input, blocks: [label])
        let image = try ImageTranslationRenderer.materialize(layout)
        XCTAssertEqual(layout.replacedCount, 1)
        XCTAssertEqual(try pixel(in: image, x: 201, y: 111), try pixel(in: input, x: 110, y: 111))
        XCTAssertEqual(try pixel(in: image, x: 163, y: 107), try pixel(in: input, x: 163, y: 107))
        XCTAssertNotNil(layout.hit(CGPoint(x: 162, y: 130)))
        XCTAssertNil(layout.hit(CGPoint(x: 126, y: 116)))
    }

    func testTranslationUsesVerifiedBlankSpaceBesideItsOriginalBox() throws {
        let input = try fixture()
        let block = ImageTranslationBlock(original: "Sample",
            rect: CGRect(x: 0.25, y: 0.34, width: 0.1, height: 0.09),
            confidence: 1, translation: "On that network")
        let result = try ImageTranslationRenderer.render(input, blocks: [block])
        XCTAssertEqual(result.replacedCount, 1)
        XCTAssertEqual(result.image.height, input.height)
    }

    func testTightLabelShrinksInsideItsBoxWithoutCoveringNeighboringText() throws {
        let source = try fixture()
        let label = ImageTranslationBlock(original: "设置",
            rect: CGRect(x: 0.21, y: 0.56, width: 0.1, height: 0.07), confidence: 1,
            translation: "Open network preferences")
        let right = ImageTranslationBlock(original: "2026",
            rect: CGRect(x: 0.33, y: 0.56, width: 0.2, height: 0.07), confidence: 1)
        let below = ImageTranslationBlock(original: "1920",
            rect: CGRect(x: 0.21, y: 0.48, width: 0.1, height: 0.06), confidence: 1)
        let output = try ImageTranslationRenderer.render(source, blocks: [label, right, below])
        XCTAssertEqual(output.replacedCount, 1)
        XCTAssertEqual(try pixel(in: output.image, x: 150, y: 143), try pixel(in: source, x: 150, y: 143))
    }

    func testTwoLineChineseParagraphFitsAnEnglishTranslationAtItsOriginalPosition() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1649, height: 391, bitsPerComponent: 8,
            bytesPerRow: 1649 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1649, height: 391))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 42, y: 291, width: 1450, height: 24))
        context.fill(CGRect(x: 42, y: 250, width: 420, height: 24))
        let image = try XCTUnwrap(context.makeImage())
        let lines = [
            OCRTextLine(text: "在设置里选择要使用的语言和服务，系统就可以在原图上翻译文字，并保留各段内容的相对位置。调整设置后",
                        boundingBox: CGRect(x: 42.0 / 1649, y: 288.0 / 391, width: 1450.0 / 1649, height: 45.0 / 391)),
            OCRTextLine(text: "，下次运行时会使用新的配置与顺序。",
                        boundingBox: CGRect(x: 42.0 / 1649, y: 247.0 / 391, width: 420.0 / 1649, height: 30.0 / 391))
        ]
        var blocks = ImageTranslationBlock.group(lines)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(try XCTUnwrap(blocks.first?.lineHeight), 30.0 / 391, accuracy: 0.0001)
        blocks[0].translation = "Choose a language and a service in Settings. The app translates the text in place and preserves the position of each paragraph. The new settings take effect the next time you translate an image."
        let result = try ImageTranslationRenderer.render(image, blocks: blocks)
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertNotEqual(try pixel(in: result.image, x: 1480, y: 293), try pixel(in: image, x: 1480, y: 293))
        XCTAssertEqual(try pixel(in: result.image, x: 1480, y: 220), try pixel(in: image, x: 1480, y: 220))
    }

    @MainActor func testTranslationFeedbackDoesNotExposeAnnotationControls() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120)),
            context: .centered(.init(screenFrame: screen, background: nil)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        defer { editor.close() }
        editor.makeImageTranslationPlan = {
            throw TranslationError.configuration(.key("imageTranslation.noService"))
        }
        editor.beginImageTranslation()
        let toolbar = try XCTUnwrap(editor.window?.childWindows?.compactMap(\.contentView).first)
        func hasVisibleColorWell(_ view: NSView) -> Bool {
            guard !view.isHidden else { return false }
            return view is NSColorWell || view.subviews.contains(where: hasVisibleColorWell)
        }
        XCTAssertFalse(hasVisibleColorWell(toolbar))
        let annotationKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "1", charactersIgnoringModifiers: "1",
            isARepeat: false, keyCode: 18))
        XCTAssertFalse(editor.performShortcut(annotationKey), "Translation mode should not select an annotation tool")
        try XCTUnwrap(editButton(in: toolbar)).performClick(nil)
        XCTAssertTrue(editor.performShortcut(annotationKey), "Returning to the editor should restore annotation commands")
    }

    @MainActor func testEditHandoffUsesTheVisibleTranslatedBitmapAtTheSameLocation() async throws {
        _ = NSApplication.shared
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let placement = CGRect(x: 150, y: 180, width: 180, height: 120)
        let original = try fixture()
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: original, size: placement.size),
            context: .centered(.init(screenFrame: screen, background: nil, placement: placement)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        defer { editor.close() }
        let delegate = AppDelegate()
        delegate.configureScreenshotEditor(editor, source: .imageTranslation)
        let lines = [line("Network settings", y: 0.56)]
        let plan = testPlan(RecordingOnlineTranslator(result: "网络设置"))
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: lines)
        editor.makeImageTranslationPlan = { plan }
        let sourceWindow = try XCTUnwrap(editor.window)
        let openEditor = try XCTUnwrap(editor.onEditTranslatedImage)
        var handoff: (NSImage, ScreenshotCenteredEditorContext)?
        var replacement: ScreenshotEditorWindowController?
        defer { replacement?.close() }
        editor.onEditTranslatedImage = { image, context, captureRect in
            XCTAssertTrue(sourceWindow.isVisible, "The translated preview should cover the screen until the replacement is ready.")
            handoff = (image, context)
            let destination = openEditor(image, context, captureRect)
            replacement = delegate.screenshotEditors.last
            return destination
        }
        editor.onEditingEnded = {
            XCTAssertTrue(replacement?.window?.isVisible == true, "The replacement must be visible before tearing down the preview.")
        }
        editor.showWindow(nil)
        editor.beginImageTranslation()
        for _ in 0..<100 {
            if toolbarButton("saveScreenshot", in: editor)?.isEnabled == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let toolbar = try XCTUnwrap(editor.window?.childWindows?.compactMap(\.contentView).first)
        XCTAssertTrue(toolbarButton("saveScreenshot", in: editor)?.isEnabled == true)
        try XCTUnwrap(editButton(in: toolbar)).performClick(nil)
        XCTAssertFalse(sourceWindow.isVisible)
        let replacementWindow = try XCTUnwrap(replacement?.window)
        XCTAssertTrue(replacementWindow.isVisible)
        let overlay = try XCTUnwrap(replacementWindow.contentView as? ScreenshotCenteredEditorOverlay)
        let replacementCanvas = try XCTUnwrap(overlay.subviews.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        XCTAssertEqual(replacementWindow.convertToScreen(replacementCanvas.convert(replacementCanvas.bounds, to: nil)), placement)
        let (image, context) = try XCTUnwrap(handoff)
        XCTAssertEqual(context.placement, placement)
        let received = try XCTUnwrap(ScreenshotSaving.cgImage(image))
        let outcome = try await plan.translate(lines, apple: unexpectedApple)
        let expected = try ImageTranslationRenderer.render(original, blocks: outcome.blocks)
        XCTAssertGreaterThan(expected.replacedCount, 0)
        XCTAssertEqual(try decodedPNGHash(ScreenshotSaving.data(image, format: .png)),
                       try decodedPNGHash(ScreenshotSaving.data(NSImage(cgImage: expected.image, size: placement.size), format: .png)))
        XCTAssertEqual(received.width, original.width)
    }

    @MainActor func testDraggingOnATranslatedLineCopiesTextWithoutExportingTheImage() async throws {
        _ = NSApplication.shared
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120)),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: ScreenshotToolPreferences(defaults: nil),
            clipboardWriter: { _ in XCTFail("A text selection should not copy an image"); return false }
        )
        defer { editor.close() }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Network settings", y: 0.56)])
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: "网络设置")) }
        var copied = ""
        editor.translatedTextWriter = { copied = $0 }
        editor.showWindow(nil)
        editor.beginImageTranslation()
        let window = try XCTUnwrap(editor.window)
        let overlay = try XCTUnwrap(window.contentView as? ScreenshotCenteredEditorOverlay)
        let canvas = try XCTUnwrap(overlay.subviews.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        for _ in 0..<120 {
            if canvas.translationLayout != nil && toolbarButton("saveScreenshot", in: editor)?.isEnabled == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let layout = try XCTUnwrap(canvas.translationLayout)
        let y = 0.60 * layout.pixelSize.height
        let points = stride(from: 0.08 * layout.pixelSize.width, to: 0.65 * layout.pixelSize.width, by: 0.5).map { CGPoint(x: $0, y: y) }
        let left = try XCTUnwrap(points.first { layout.hit($0)?.offset == 0 })
        let right = try XCTUnwrap(points.first { layout.hit($0)?.offset == 4 })
        func mouse(_ type: NSEvent.EventType, at coordinate: CGPoint) throws -> NSEvent {
            let position = CGPoint(x: coordinate.x * canvas.bounds.width / layout.pixelSize.width,
                                   y: coordinate.y * canvas.bounds.height / layout.pixelSize.height)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(position, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: left))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: right))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: right))
        XCTAssertEqual(canvas.selectedTranslationText, "网络设置")
        let command = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c",
            isARepeat: false, keyCode: 8))
        XCTAssertTrue(editor.performShortcut(command))
        XCTAssertEqual(copied, "网络设置")
        XCTAssertTrue(window.isVisible)
    }

    @MainActor func testSelectionImageTranslationRendersTranslatedLayoutOverBackdrop() async throws {
        _ = NSApplication.shared
        let source = try fixture()
        let selection = CGRect(x: 0, y: 0, width: 180, height: 120)
        let context = FrozenSelectionContext(screenFrame: CGRect(x: 0, y: 0, width: 360, height: 240),
                                             localSelection: selection, image: source)
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: source, size: selection.size),
            context: .selection(context),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        defer { editor.close() }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Network settings", y: 0.56)])
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: "网络设置")) }
        editor.beginImageTranslation()
        editor.showWindow(nil)

        let window = try XCTUnwrap(editor.window)
        let backdrop = try XCTUnwrap(window.contentView as? FrozenScreenshotBackdrop)
        let overlay = try XCTUnwrap(backdrop.interaction as? ScreenshotEditorSelectionOverlay)
        let canvas = overlay.canvas
        for _ in 0..<120 {
            if canvas.translationLayout != nil && toolbarButton("saveScreenshot", in: editor)?.isEnabled == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(canvas.translationLayout)
        // Translated content must be drawn by a subview on the canvas over the frozen backdrop.
        XCTAssertFalse(canvas.subviews.isEmpty)
        let rendered = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rendered)
        let original = NSBitmapImageRep(cgImage: source)
        let width = rendered.pixelsWide
        let height = rendered.pixelsHigh
        XCTAssertGreaterThan(width, 0)
        XCTAssertGreaterThan(height, 0)
        // NSBitmapImageRep coordinates are top-down; map proportionally into `original` so 1x displays
        // (where `rendered` is 180x120 while `original` is 360x240) compare corresponding pixels.
        // The translated line at normalized y=0.56 sits in the upper half, while the lower margin (y >= 75%)
        // is untouched background and must match the source.
        func colorsMatch(_ a: NSColor?, _ b: NSColor?) -> Bool {
            guard let ca = a?.usingColorSpace(.sRGB), let cb = b?.usingColorSpace(.sRGB) else { return a == b }
            return abs(ca.redComponent - cb.redComponent) < 0.02
                && abs(ca.greenComponent - cb.greenComponent) < 0.02
                && abs(ca.blueComponent - cb.blueComponent) < 0.02
                && abs(ca.alphaComponent - cb.alphaComponent) < 0.02
        }
        var differingInsideLine = 0
        var matchingOutsideLine = 0
        var totalOutsideLine = 0
        for y in 0..<height {
            let oy = min(original.pixelsHigh - 1, Int((Double(y) + 0.5) * Double(original.pixelsHigh) / Double(height)))
            for x in 0..<width {
                let ox = min(original.pixelsWide - 1, Int((Double(x) + 0.5) * Double(original.pixelsWide) / Double(width)))
                let same = colorsMatch(rendered.colorAt(x: x, y: y), original.colorAt(x: ox, y: oy))
                if y < height / 2 {
                    if !same { differingInsideLine += 1 }
                } else if y >= height * 3 / 4 {
                    totalOutsideLine += 1
                    if same { matchingOutsideLine += 1 }
                }
            }
        }
        XCTAssertGreaterThan(differingInsideLine, 50)
        XCTAssertGreaterThan(Double(matchingOutsideLine) / Double(max(1, totalOutsideLine)), 0.95)
        // Switching back to original detaches the drawing subview again to keep the memory savings.
        canvas.translationLayout = nil
        XCTAssertTrue(canvas.subviews.isEmpty)
    }

    @MainActor private func toolbarButton(_ key: String, in editor: ScreenshotEditorWindowController) -> NSButton? {
        editor.window?.childWindows?.compactMap { window in
            window.contentView.flatMap { self.button(L10n.text(key), in: $0) }
        }.first
    }

    @MainActor private func editButton(in view: NSView) -> NSButton? {
        button(L10n.text("editImage"), in: view)
    }

    @MainActor private func button(_ title: String, in view: NSView) -> NSButton? {
        guard !view.isHidden else { return nil }
        if let button = view as? NSButton, button.accessibilityLabel() == title { return button }
        return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
    }

    @MainActor func testLanguageAndBusyFeedbackAreAvailableBeforeTheFirstResult() throws {
        _ = NSApplication.shared
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120)),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        defer { editor.close() }
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: "示例")) }
        editor.beginImageTranslation()
        let toolbar = try XCTUnwrap(editor.window?.childWindows?.compactMap(\.contentView).first)
        func visibleViews(_ view: NSView) -> [NSView] {
            view.isHidden ? [] : [view] + view.subviews.flatMap(visibleViews)
        }
        let views = visibleViews(toolbar)
        XCTAssertTrue(views.contains { $0 is NSProgressIndicator })
        let more = views.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == L10n.text("imageTranslation.more") }
        XCTAssertTrue(more?.isEnabled == true)
        let languages = try XCTUnwrap(editor.imageTranslationMenu().items.first { $0.title.hasPrefix(L10n.text("targetLanguage")) }?.submenu)
        let japanese = try XCTUnwrap(languages.items.first { $0.representedObject as? String == "ja" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(japanese.action), to: japanese.target, from: japanese))
        let updated = try XCTUnwrap(editor.imageTranslationMenu().items.first { $0.title.hasPrefix(L10n.text("targetLanguage")) }?.submenu)
        XCTAssertEqual(updated.items.first(where: { $0.representedObject as? String == "ja" })?.state, .on)
        let cancel = try XCTUnwrap(toolbarButton("cancel", in: editor))
        cancel.performClick(nil)
        XCTAssertNotNil(toolbarButton("imageTranslation.rerun", in: editor))

    }

    @MainActor func testImageTranslationKeepsExplicitTranslatorAcrossEditorsAndRestoresListDefault() async throws {
        _ = NSApplication.shared
        let suite = "ImageTranslationTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ServiceInstance(provider: .google)
        let alternate = ServiceInstance(provider: .youdao)
        let firstTranslator = RecordingOnlineTranslator(result: "第一")
        let alternateTranslator = RecordingOnlineTranslator(result: "手动")
        func makeEditor() throws -> ScreenshotEditorWindowController {
            let editor = ScreenshotEditorWindowController(
                image: NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120)),
                context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
                preferences: ScreenshotToolPreferences(defaults: defaults)
            )
            editor.imageTranslationServices = { [first, alternate] }
            editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Network settings", y: 0.6)])
            editor.makeImageTranslationPlan = { self.testPlan(firstTranslator) }
            editor.makeAlternateImageTranslationPlan = { id in
                XCTAssertEqual(id, alternate.id)
                return self.testPlan(alternateTranslator)
            }
            return editor
        }
        func choose(_ label: String, in editor: ScreenshotEditorWindowController) throws {
            let submenu = try XCTUnwrap(editor.imageTranslationMenu().items.first {
                $0.title.hasPrefix(L10n.text("imageTranslation.translationService"))
            }?.submenu)
            let item = try XCTUnwrap(submenu.items.first { $0.title == label })
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }

        let firstEditor = try makeEditor()
        defer { firstEditor.close() }
        try choose(alternate.displayName, in: firstEditor)
        for _ in 0..<100 {
            if await alternateTranslator.calls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        firstEditor.close()

        let secondEditor = try makeEditor()
        defer { secondEditor.close() }
        secondEditor.beginImageTranslation()
        for _ in 0..<100 {
            if await alternateTranslator.calls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try choose(L10n.text("imageTranslation.firstService"), in: secondEditor)
        for _ in 0..<100 {
            if await firstTranslator.calls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let alternateCalls = await alternateTranslator.calls
        let defaultCalls = await firstTranslator.calls
        XCTAssertEqual(alternateCalls.count, 2)
        XCTAssertEqual(defaultCalls.count, 1)
    }

    @MainActor func testImageTranslationToolbarSavesTheVisibleImage() async throws {
        _ = NSApplication.shared
        let suite = "ImageTranslationTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let location = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: location) }
        defaults.set(ScreenshotSaveLocation.folder.rawValue, forKey: ScreenshotSavePreferences.locationKey)
        defaults.set(location.path(), forKey: ScreenshotSavePreferences.folderKey)
        let source = try fixture()
        let size = NSSize(width: 180, height: 120)
        let editor = ScreenshotEditorWindowController(image: NSImage(cgImage: source, size: size),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                     background: nil, placement: CGRect(origin: .zero, size: size))),
            preferences: .init(), savePreferences: ScreenshotSavePreferences(defaults: defaults))
        defer { editor.close() }
        let lines = [line("Network settings", y: 0.56)]
        let plan = testPlan(RecordingOnlineTranslator(result: "网络设置"))
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: lines)
        editor.makeImageTranslationPlan = { plan }
        editor.showWindow(nil)
        editor.beginImageTranslation()
        for _ in 0..<120 {
            if toolbarButton("saveScreenshot", in: editor)?.isEnabled == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let save = try XCTUnwrap(toolbarButton("saveScreenshot", in: editor))
        XCTAssertTrue(save.isEnabled)
        save.performClick(nil)
        let items = try FileManager.default.contentsOfDirectory(at: location, includingPropertiesForKeys: nil)
        XCTAssertEqual(items.count, 1)
        let outcome = try await plan.translate(lines, apple: unexpectedApple)
        let translated = try ImageTranslationRenderer.render(source, blocks: outcome.blocks)
        let data = try Data(contentsOf: XCTUnwrap(items.first))
        XCTAssertEqual(try decodedPNGHash(data),
                       try decodedPNGHash(ScreenshotSaving.data(NSImage(cgImage: translated.image, size: size), format: .png)))
    }

    @MainActor func testDoubleClickBlankTranslatedCanvasPinsTheRenderedImage() async throws {
        _ = NSApplication.shared
        let name = "ImageTranslationPinTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(ScreenshotDoubleClickAction.pin.rawValue, forKey: ScreenshotCapturePreferences.doubleClickKey)
        let size = CGSize(width: 180, height: 120)
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: size),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                     background: nil, placement: CGRect(origin: .zero, size: size))),
            preferences: .init(defaults: defaults), toolbarPreferences: ScreenshotToolbarPreferences(), soundPlayer: {}
        )
        defer { editor.close() }
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: "网络设置")) }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Network settings", y: 0.56)])
        var pinned: NSImage?
        editor.onPin = { image, _ in pinned = image }
        editor.beginImageTranslation()
        let window = try XCTUnwrap(editor.window)
        let overlay = try XCTUnwrap(window.contentView as? ScreenshotCenteredEditorOverlay)
        let canvas = try XCTUnwrap(overlay.subviews.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        for _ in 0..<100 {
            if canvas.allowsTranslationComparison { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let layout = try XCTUnwrap(canvas.translationLayout)
        XCTAssertEqual(layout.replacedCount, 1)
        let expected = NSImage(cgImage: try ImageTranslationRenderer.materialize(layout), size: size)
        let expectedPNG = try XCTUnwrap(ScreenshotSaving.data(expected, format: .png))
        XCTAssertNotEqual(expectedPNG, ScreenshotSaving.data(canvas.image, format: .png))

        let blank = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.height * 0.3)
        canvas.mouseDown(with: try canvasEvent(.leftMouseDown, in: canvas, at: blank))
        canvas.mouseUp(with: try canvasEvent(.leftMouseUp, in: canvas, at: blank, time: 1.01))
        canvas.mouseDown(with: try canvasEvent(.leftMouseDown, in: canvas, at: blank, time: 1.02, clicks: 2))
        XCTAssertEqual(try decodedPNGHash(pinned.flatMap { ScreenshotSaving.data($0, format: .png) }),
                       try decodedPNGHash(expectedPNG))
    }

    @MainActor func testDraggingBlankTranslatedCanvasMovesAndRetranslatesSelection() async throws {
        _ = NSApplication.shared
        let original = try fixture()
        let screen = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let selection = CGRect(x: 40, y: 40, width: 200, height: 140)
        let context = FrozenSelectionContext(screenFrame: screen, localSelection: selection, image: original)
        let editor = ScreenshotEditorWindowController(image: try XCTUnwrap(context.croppedImage(in: selection)),
            context: .selection(context), preferences: .init())
        defer { editor.close() }
        let translator = RecordingOnlineTranslator(result: "已确认")
        editor.makeImageTranslationPlan = { self.testPlan(translator) }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Confirm settings", y: 0.6)])
        editor.beginImageTranslation()
        let overlay = try XCTUnwrap((editor.window as? ScreenshotEditorOverlayPanel)?.frozenBackdrop?.interaction as? ScreenshotEditorSelectionOverlay)
        let canvas = overlay.canvas
        for _ in 0..<100 {
            if canvas.allowsTranslationComparison { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(canvas.translationLayout?.replacedCount, 1)

        let blank = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.height * 0.3)
        let end = CGPoint(x: blank.x + 24, y: blank.y + 10)
        let down = try canvasEvent(.leftMouseDown, in: canvas, at: blank)
        let drag = try canvasEvent(.leftMouseDragged, in: canvas, at: end)
        let up = try canvasEvent(.leftMouseUp, in: canvas, at: end)
        canvas.mouseDown(with: down)
        canvas.mouseDragged(with: drag)
        XCTAssertEqual(overlay.selection, selection.offsetBy(dx: 24, dy: 10))
        let duringDrag = await translator.calls
        XCTAssertEqual(duringDrag.count, 1)
        canvas.mouseUp(with: up)
        for _ in 0..<100 {
            if await translator.calls.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let calls = await translator.calls
        XCTAssertEqual(calls, ["Confirm settings", "Confirm settings"])
    }

    @MainActor func testClosingEditorDetachesPendingAppleTranslationSynchronously() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Apple Translation requires macOS 15") }
        _ = NSApplication.shared
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: CGSize(width: 180, height: 120)),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: .init()
        )
        defer { editor.close() }
        let window = try XCTUnwrap(editor.window)
        let content = try XCTUnwrap(window.contentView)
        let previousSubviews = Set(content.subviews.map(ObjectIdentifier.init))
        editor.makeImageTranslationPlan = {
            ImageTranslationPlan(service: .appleTranslation, serviceName: "Apple", engine: .apple(InstalledImageTranslationLanguages()),
                source: "en", target: "zh-Hans", primary: "zh-Hans", secondary: "en")
        }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Network settings", y: 0.56)])

        // Keep the window unordered so the bridge has a pending batch without starting a system translation.
        editor.beginImageTranslation()
        let translationBridge = {
            content.subviews.first { !previousSubviews.contains(ObjectIdentifier($0)) }
        }
        for _ in 0..<100 {
            if translationBridge() != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let bridge = try XCTUnwrap(translationBridge())
        editor.close()
        XCTAssertNil(bridge.superview)
    }

    @MainActor func testAppleHostCancelCompletesAndClearsTheBatch() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Apple Translation requires macOS 15") }
        let host = ImageAppleTranslationHost()
        let view = NSView()
        let resumed = expectation(description: "The cancelled batch completes with CancellationError")
        let request = Task { @MainActor in
            do {
                _ = try await host.translate(texts: ["Network settings"], source: "en", target: "zh-Hans", in: view)
                XCTFail("The detached bridge should complete only by cancellation")
            } catch is CancellationError {
                resumed.fulfill()
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        defer { request.cancel() }
        for _ in 0..<100 {
            if host.batch != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(host.batch)
        XCTAssertEqual(view.subviews.count, 1)
        host.cancel()
        host.cancel()
        XCTAssertNil(host.batch)
        XCTAssertTrue(view.subviews.isEmpty)
        await fulfillment(of: [resumed], timeout: 2)
    }

    @MainActor private func canvasEvent(_ type: NSEvent.EventType, in canvas: ScreenshotEditorCanvas, at point: CGPoint,
                                        time: TimeInterval = 1, clicks: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
            timestamp: time, windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
    }

    @MainActor func testSelectionDragRetranslatesOnMouseUpWithoutKeyboardResize() async throws {
        _ = NSApplication.shared
        let original = try fixture()
        let screen = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let selection = CGRect(x: 40, y: 40, width: 200, height: 140)
        let context = FrozenSelectionContext(screenFrame: screen, localSelection: selection, image: original)
        let editor = ScreenshotEditorWindowController(image: try XCTUnwrap(context.croppedImage(in: selection)),
            context: .selection(context), preferences: .init())
        defer { editor.close() }
        let translator = RecordingOnlineTranslator(result: "已确认")
        editor.makeImageTranslationPlan = { self.testPlan(translator) }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Confirm settings", y: 0.6)])
        editor.beginImageTranslation()
        for _ in 0..<100 {
            if await translator.calls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let window = try XCTUnwrap(editor.window)
        let overlay = try XCTUnwrap((window as? ScreenshotEditorOverlayPanel)?.frozenBackdrop?.interaction as? ScreenshotEditorSelectionOverlay)
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: overlay.convert(point, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let initial = CGPoint(x: selection.maxX, y: selection.midY)
        overlay.mouseDown(with: try mouse(.leftMouseDown, at: initial))
        for offset in [10.0, 25.0] {
            overlay.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: initial.x + offset, y: initial.y)))
        }
        try await Task.sleep(for: .milliseconds(190))
        let callsDuringDrag = await translator.calls
        XCTAssertEqual(callsDuringDrag.count, 1)
        overlay.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: initial.x + 25, y: initial.y)))
        for _ in 0..<100 {
            if await translator.calls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let callsOnRelease = await translator.calls
        XCTAssertEqual(callsOnRelease, ["Confirm settings", "Confirm settings"])
        let selectionAfterDrag = overlay.selection
        let nudge = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{f703}",
            charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124))
        XCTAssertFalse(editor.performShortcut(nudge))
        XCTAssertEqual(overlay.selection, selectionAfterDrag)
    }

    @MainActor func testRunButtonRestartsLocalRecognition() async throws {
        _ = NSApplication.shared
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120)),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        defer { editor.close() }
        let translator = RecordingOnlineTranslator(result: "已确认")
        editor.makeImageTranslationPlan = { self.testPlan(translator) }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Confirm settings", y: 0.6)])
        editor.beginImageTranslation()
        for _ in 0..<100 {
            if toolbarButton("saveScreenshot", in: editor)?.isEnabled == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("New content", y: 0.6)])
        try XCTUnwrap(toolbarButton("imageTranslation.rerun", in: editor)).performClick(nil)
        for _ in 0..<100 {
            if await translator.calls.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let rerunCalls = await translator.calls
        XCTAssertEqual(rerunCalls, ["Confirm settings", "New content"])
    }

    @MainActor func testLongTranslationKeepsOriginalSizedExportWithoutMarkers() async throws {
        let translator = RecordingOnlineTranslator(result: String(repeating: "A longer translated phrase ", count: 40))
        let session = ScreenshotImageTranslation()
        let image = NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120))
        let completed = expectation(description: "Translation completes with the original available for comparison")
        session.onChange = {
            if session.result != nil { completed.fulfill() }
        }
        session.start(image, plan: testPlan(translator), source: nil, target: nil,
                      recognize: ImageTranslationRecognizer(lines: [line("Example", y: 0.6)]),
                      translateApple: unexpectedApple)
        await fulfillment(of: [completed], timeout: 4)
        XCTAssertNotNil(session.result?.blocks.first?.translation)
        XCTAssertTrue(session.showsTranslation)
        XCTAssertNotNil(session.displayedLayout)
        let result = try XCTUnwrap(session.result)
        XCTAssertFalse(result.layout.retainsSamplingBuffer, "The ready layout retains only what display and export use.")
        let export = try result.makeExportImage()
        XCTAssertEqual(export.size, image.size)
        XCTAssertEqual(ScreenshotSaving.data(export, format: .png), ScreenshotSaving.data(image, format: .png))
        session.onChange = nil
    }

    @MainActor func testLongTranslationOpensFullTextOnlyWhenTheBlockIsClicked() async throws {
        _ = NSApplication.shared
        let image = NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120))
        let editor = ScreenshotEditorWindowController(
            image: image, context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: ScreenshotToolPreferences(defaults: nil)
        )
        defer { editor.close() }
        let text = String(repeating: "A longer translated phrase ", count: 40).trimmingCharacters(in: .whitespaces)
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: text)) }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [line("Example", y: 0.6)])
        editor.showWindow(nil)
        editor.beginImageTranslation()
        let window = try XCTUnwrap(editor.window)
        let overlay = try XCTUnwrap(window.contentView as? ScreenshotCenteredEditorOverlay)
        let canvas = try XCTUnwrap(overlay.subviews.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        let visibleWindows = window.childWindows?.filter(\.isVisible)
        for _ in 0..<120 {
            if canvas.allowsTranslationComparison { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(canvas.allowsTranslationComparison)
        XCTAssertEqual(canvas.translationLayout?.replacedCount, 0)
        XCTAssertEqual(window.childWindows?.filter(\.isVisible), visibleWindows)

        let shown = expectation(forNotification: NSPopover.didShowNotification, object: nil) { notification in
            MainActor.assumeIsolated {
                guard let popover = notification.object as? NSPopover,
                      let scroll = popover.contentViewController?.view as? NSScrollView,
                      let textView = scroll.documentView as? NSTextView else { return false }
                XCTAssertTrue(textView.string.hasSuffix(text))
                XCTAssertTrue(textView.isSelectable)
                return true
            }
        }
        let point = CGPoint(x: canvas.bounds.width * 0.3, y: canvas.bounds.height * 0.64)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { canvas.mouseDown(with: event) }
            else { canvas.mouseUp(with: event) }
        }
        await fulfillment(of: [shown], timeout: 2)
    }

    @MainActor func testClosingTranslatedSelectionHidesOverlayBeforeComparisonCloses() async throws {
        _ = NSApplication.shared
        let image = try fixture()
        let screen = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let context = FrozenSelectionContext(screenFrame: screen, localSelection: screen, image: image)
        let editor = ScreenshotEditorWindowController(image: NSImage(cgImage: image, size: screen.size),
            context: .selection(context), preferences: .init())
        defer { editor.close() }
        let block = line("Network settings", y: 0.56)
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: "网络设置")) }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [block])
        editor.showWindow(nil)
        editor.beginImageTranslation()

        let window = try XCTUnwrap(editor.window as? ScreenshotEditorOverlayPanel)
        let canvas = try XCTUnwrap((window.frozenBackdrop?.interaction as? ScreenshotEditorSelectionOverlay)?.canvas)
        for _ in 0..<100 {
            if canvas.allowsTranslationComparison { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(canvas.allowsTranslationComparison)
        XCTAssertEqual(canvas.translationLayout?.replacedCount, 1)
        let close = try XCTUnwrap(toolbarButton("cancelScreenshot", in: editor))
        let point = CGPoint(x: canvas.bounds.width * 0.3, y: canvas.bounds.height * 0.6)
        let shown = expectation(forNotification: NSPopover.didShowNotification, object: nil)
        XCTAssertEqual(canvas.onTranslationBlockClick?(point, false), true)
        await fulfillment(of: [shown], timeout: 2)

        XCTAssertTrue(window.isVisible)
        let closing = expectation(forNotification: NSPopover.willCloseNotification, object: nil) { _ in
            MainActor.assumeIsolated {
                XCTAssertFalse(window.isVisible, "The frozen overlay should be hidden before closing its comparison popover.")
                return true
            }
        }
        close.performClick(nil)
        await fulfillment(of: [closing], timeout: 2)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(window.contentView)
    }

    @MainActor func testUntranslatedBlockDoesNotOpenComparison() async throws {
        _ = NSApplication.shared
        let editor = ScreenshotEditorWindowController(
            image: NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120)),
            context: .centered(.init(screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800), background: nil)),
            preferences: .init()
        )
        defer { editor.close() }
        editor.imageTranslationLocalRecognizer = ImageTranslationRecognizer(lines: [
            line("Confirm settings", y: 0.6), line("Connect now", y: 0.32)
        ])
        editor.makeImageTranslationPlan = { self.testPlan(RecordingOnlineTranslator(result: "已确认", failOn: "Connect now")) }
        editor.showWindow(nil)
        editor.beginImageTranslation()
        let window = try XCTUnwrap(editor.window)
        let overlay = try XCTUnwrap(window.contentView as? ScreenshotCenteredEditorOverlay)
        let canvas = try XCTUnwrap(overlay.subviews.compactMap { $0 as? ScreenshotEditorCanvas }.first)
        for _ in 0..<100 {
            if toolbarButton("saveScreenshot", in: editor)?.isEnabled == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(canvas.allowsTranslationComparison)
        let untranslated = CGPoint(x: canvas.bounds.width * 0.25, y: canvas.bounds.height * 0.36)
        XCTAssertEqual(canvas.onTranslationBlockClick?(untranslated, true), false)
    }

    func testTwoColumnsKeepTheirOwnShortChineseWraps() {
        let lines = [
            OCRTextLine(text: "请确认网络连接方式", boundingBox: CGRect(x: 0.08, y: 0.70, width: 0.31, height: 0.04)),
            OCRTextLine(text: "使用之前仔细阅读", boundingBox: CGRect(x: 0.57, y: 0.70, width: 0.30, height: 0.04)),
            OCRTextLine(text: "是否正确。", boundingBox: CGRect(x: 0.08, y: 0.651, width: 0.16, height: 0.04)),
            OCRTextLine(text: "以下安全须知。", boundingBox: CGRect(x: 0.57, y: 0.651, width: 0.19, height: 0.04))
        ]
        XCTAssertEqual(ImageTranslationBlock.group(lines).map(\.original),
                       ["请确认网络连接方式是否正确。", "使用之前仔细阅读以下安全须知。"])
    }

    @MainActor func testFirstCompletedBlockAppearsWhileAnotherRequestIsPending() async throws {
        let remote = StaggeredImageTranslationService()
        let session = ScreenshotImageTranslation()
        let image = NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120))
        let first = expectation(description: "A preview appears before the entire image is ready")
        let finished = expectation(description: "The export contains both final results")
        var observedFirst = false
        session.onChange = {
            if session.isRunning, session.displayedLayout != nil, !observedFirst {
                observedFirst = true
                first.fulfill()
            }
            if session.result != nil { finished.fulfill() }
        }
        defer { session.onChange = nil }
        session.start(image, plan: testPlan(remote), source: nil, target: nil,
                      recognize: ImageTranslationRecognizer(lines: [
                        line("Network settings", y: 0.56), line("Second section", y: 0.34)
                      ]), translateApple: unexpectedApple)
        await fulfillment(of: [first], timeout: 3)
        XCTAssertNil(session.result)
        await remote.resumeSecond()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(session.result?.blocks.map(\.translation), ["网络设置", "第二节"])
        XCTAssertNoThrow(try XCTUnwrap(session.result).makeExportImage())
    }

    @MainActor func testTargetChangeDuringRecognitionAppliesToTheFirstRequest() async throws {
        let translator = RecordingOnlineTranslator(result: "設定")
        let session = ScreenshotImageTranslation()
        let image = NSImage(cgImage: try fixture(), size: NSSize(width: 180, height: 120))
        let completed = expectation(description: "The new target is used before composing the image")
        var sawCompositing = false
        session.onChange = {
            if case .compositing = session.state { sawCompositing = true }
            if session.result != nil { completed.fulfill() }
        }
        defer { session.onChange = nil }
        session.start(image, plan: testPlan(translator), source: nil, target: nil,
                      recognize: ImageTranslationRecognizer(lines: [line("Settings", y: 0.6)]),
                      translateApple: unexpectedApple)
        XCTAssertTrue(session.setPendingTarget("ja"))
        await fulfillment(of: [completed], timeout: 4)
        let targets = await translator.targets
        XCTAssertEqual(targets, ["ja"])
        XCTAssertEqual(session.effectiveTargetLanguage, "ja")
        XCTAssertTrue(sawCompositing)
    }

    private func bannerFixture() throws -> (CGImage, CGRect) {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 240, bitsPerComponent: 8,
            bytesPerRow: 1600, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.04, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 240))
        context.setFillColor(CGColor(gray: 0.96, alpha: 1))
        context.move(to: CGPoint(x: 36, y: 140))
        context.addLine(to: CGPoint(x: 63, y: 174))
        context.addLine(to: CGPoint(x: 91, y: 155))
        context.addLine(to: CGPoint(x: 91, y: 122))
        context.addLine(to: CGPoint(x: 63, y: 99))
        context.addLine(to: CGPoint(x: 36, y: 117))
        context.closePath()
        context.fillPath()
        for x in stride(from: 111, through: 306, by: 15) {
            context.fill(CGRect(x: x, y: 119, width: 10, height: 34))
        }
        let original = try XCTUnwrap(context.makeImage())
        return (original, CGRect(x: 49.0 / 400, y: 111.0 / 240, width: 270.0 / 400, height: 52.0 / 240))
    }

    private func decodedPNGHash(_ data: Data?) throws -> SHA256.Digest {
        let png = try XCTUnwrap(data)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let raster = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return SHA256.hash(data: Data(try ScreenshotScrollFrame(image: raster).pixels))
    }

    private func fixture() throws -> CGImage {
        let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8,
            bytesPerRow: 1_440, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 30, y: 40, width: 300, height: 160))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 80, y: 135, width: 120, height: 18))
        return try XCTUnwrap(context.makeImage())
    }

    private func pixel(in image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let cg = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: image.height - 1 - y, width: 1, height: 1)))
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        return Array(data.prefix(4))
    }

    private func line(_ text: String, y: CGFloat, confidence: Float = 1) -> OCRTextLine {
        OCRTextLine(text: text, boundingBox: CGRect(x: 0.1, y: y, width: 0.55, height: 0.08), confidence: confidence)
    }

    private func testPlan(_ translator: any OnlineTranslationServing) -> ImageTranslationPlan {
        ImageTranslationPlan(service: .google, serviceName: "Google", engine: .text { text, source, target in
            try await translator.translate(.init(text: text, source: source, target: target)).text
        }, source: "en", target: "zh-Hans", primary: "zh-Hans", secondary: "en")
    }

    @MainActor private func unexpectedApple(_ texts: [String], _ source: String, _ target: String) async throws -> [String] {
        XCTFail("The first service is an online text translator")
        return []
    }
}

private actor StaggeredImageTranslationService: OnlineTranslationServing {
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    func resumeSecond() {
        released = true
        waiter?.resume()
        waiter = nil
    }

    func translate(_ request: OnlineTranslationRequest) async throws -> OnlineTranslationOutput {
        if request.text == "Second section" {
            if !released { await withCheckedContinuation { waiter = $0 } }
            return .init(text: "第二节", dictionaryEntry: nil)
        }
        return .init(text: "网络设置", dictionaryEntry: nil)
    }
}

private struct EmptyImageTranslationCredentials: CredentialStoring {
    func read(account: String) throws -> String { "" }
    func save(_ value: String, account: String) throws {}
}

private actor LocalReviewRecorder: TextRecognizing {
    let text: String
    private(set) var crops: [CGSize] = []

    init(text: String) { self.text = text }

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        crops.append(CGSize(width: image.width, height: image.height))
        let line = OCRTextLine(text: text, boundingBox: CGRect(x: 0.04, y: 0.12, width: 0.92, height: 0.76), confidence: 0.3)
        return RecognizedOCRText(text: text, averageConfidence: 0.3, lines: [line])
    }
}

private actor RecordingOnlineTranslator: OnlineTranslationServing {
    let result: String
    let failOn: String?
    private(set) var calls: [String] = []
    private(set) var targets: [String] = []

    init(result: String, failOn: String? = nil) {
        self.result = result
        self.failOn = failOn
    }

    func translate(_ request: OnlineTranslationRequest) async throws -> OnlineTranslationOutput {
        calls.append(request.text)
        targets.append(request.target)
        if request.text == failOn { throw TranslationError.empty }
        return .init(text: result, dictionaryEntry: nil)
    }
}

private actor PausedOnlineTranslator: OnlineTranslationServing {
    private var started: XCTestExpectation?
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    func observeNextCall(_ expectation: XCTestExpectation) { started = expectation }
    func resume() { continuation?.resume(); continuation = nil }

    func translate(_ request: OnlineTranslationRequest) async throws -> OnlineTranslationOutput {
        calls.append(request.text)
        await withCheckedContinuation {
            continuation = $0
            started?.fulfill()
        }
        return .init(text: "已翻译", dictionaryEntry: nil)
    }
}

private struct ImageTranslationRecognizer: TextRecognizing {
    let lines: [OCRTextLine]

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        RecognizedOCRText(text: lines.map(\.text).joined(separator: "\n"), averageConfidence: 1, lines: lines)
    }
}

private struct InstalledImageTranslationLanguages: AppleTranslationAvailabilityChecking {
    func availability(source: String, target: String) async -> AppleTranslationAvailability { .installed }
}
