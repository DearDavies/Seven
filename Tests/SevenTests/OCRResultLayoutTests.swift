import AppKit
import XCTest
@testable import Seven

final class OCRResultLayoutTests: XCTestCase {
    func testThreeModesDoNotChangePunctuation() {
        let text = "中文，保留。\nEnglish, retained."
        XCTAssertEqual(OCRResultLayout.lines.apply(to: text), text)
        XCTAssertEqual(OCRResultLayout.merged.apply(to: text), "中文，保留。English, retained.")
    }
    func testMergeJoinsLatinWithSpacesAndCJKWithoutAddedSpacesAndKeepsHyphen() {
        XCTAssertEqual(OCRResultLayout.merged.apply(to: "hello\nworld\n\nagain"), "hello world again")
        XCTAssertEqual(OCRResultLayout.merged.apply(to: "你好\n世界"), "你好世界")
        XCTAssertEqual(OCRResultLayout.merged.apply(to: "well-\nknown"), "well- known")
    }
    func testPreserveModeDoesNotModifyCodeIndentationOrBlankLines() {
        let code = "func f() {\n    return 1\n}\n\n/path/a-b"
        XCTAssertEqual(OCRResultLayout.lines.apply(to: code), code)
    }
    func testLanguageMenuUsesSupportedLanguagesAndCommonOrderOnly() {
        let ordered = OCRRecognitionLanguages.ordered(["en-US", "ja-JP", "zh-Hans", "fr-FR"], common: ["ja", "de", "zh-Hans", "en"])
        XCTAssertEqual(ordered.common, ["ja-JP", "zh-Hans", "en-US"])
        XCTAssertEqual(ordered.other, ["fr-FR"])
        XCTAssertEqual(OCRRecognitionLanguages.name("ja-JP"), LanguageCatalog.name("ja"))
    }
}

@MainActor final class OCRResultWindowTests: XCTestCase {
    private func image() -> NSImage { NSImage(size: NSSize(width: 80, height: 60), flipped: false) { _ in true } }
    func testLayoutTransformsCurrentEditsAndUndoRestoresOneWholeOperation() throws {
        _ = NSApplication.shared
        let controller = ScreenshotOCRWindowController(result: .init(text: "first\nsecond", averageConfidence: 1), defaults: nil, copy: { _ in true })
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.makeFirstResponder(controller.textView)
        controller.textView.string = "edited\ncontent"
        controller.textDidChange(Notification(name: NSText.didChangeNotification))
        controller.applyLayout(.merged)
        XCTAssertEqual(controller.textView.string, "edited content")
        controller.textView.undoManager?.undo()
        XCTAssertEqual(controller.textView.string, "edited\ncontent")
        controller.textView.undoManager?.redo()
        XCTAssertEqual(controller.textView.string, "edited content")
    }
    func testModeSwitchCanRestoreOriginalLineStructureBeforeManualEdit() {
        let controller = ScreenshotOCRWindowController(result: .init(text: "原始\n折行", averageConfidence: 1), defaults: nil, copy: { _ in true })
        defer { controller.close() }
        controller.applyLayout(.merged)
        XCTAssertEqual(controller.textView.string, "原始折行")
        controller.applyLayout(.lines)
        XCTAssertEqual(controller.textView.string, "原始\n折行")
    }

    func testOCRTextViewKeepsVerbatimPunctuationAcrossLayoutRoundTrip() async throws {
        let rows = ["let value = \"literal\" -- ...", "next line"]
        let lines = rows.enumerated().map { index, text in
            OCRTextLine(text: text, boundingBox: CGRect(x: 0.1, y: 0.8 - Double(index) * 0.12, width: 0.5, height: 0.03))
        }
        let raw = rows.joined(separator: "\n")
        let controller = ScreenshotOCRWindowController(result: .init(text: raw, averageConfidence: 1, lines: lines), defaults: nil, copy: { _ in true })
        defer { controller.close() }
        controller.showWindow(nil)
        let editor = controller.textView
        XCTAssertFalse(editor.isAutomaticQuoteSubstitutionEnabled || editor.isAutomaticDashSubstitutionEnabled
                       || editor.isAutomaticTextReplacementEnabled || editor.isAutomaticSpellingCorrectionEnabled
                       || editor.isContinuousSpellCheckingEnabled || editor.isGrammarCheckingEnabled
                       || editor.isAutomaticLinkDetectionEnabled)
        let initial = editor.string
        controller.applyLayout(.merged)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, rows.joined(separator: " "))
        controller.applyLayout(.lines)
        XCTAssertEqual(editor.string, raw)
        controller.applyLayout(.smart)
        XCTAssertEqual(editor.string, initial)
    }

    func testUndoAndRedoOfLayoutRestoreModeAndOriginalGeometry() throws {
        let rows = ["First paragraph", "Second paragraph"]
        let lines = rows.enumerated().map { index, text in
            OCRTextLine(text: text, boundingBox: CGRect(x: 0.1, y: 0.8 - Double(index) * 0.12, width: 0.5, height: 0.03))
        }
        let raw = rows.joined(separator: "\n")
        let controller = ScreenshotOCRWindowController(result: .init(text: raw, averageConfidence: 1, lines: lines), defaults: nil, copy: { _ in true })
        defer { controller.close() }
        controller.showWindow(nil)
        let undo = try XCTUnwrap(controller.textView.undoManager)
        controller.applyLayout(.merged)
        XCTAssertEqual(controller.textView.string, rows.joined(separator: " "))
        undo.undo()
        XCTAssertEqual(controller.layoutMode, .smart)
        XCTAssertEqual(controller.textView.string, raw)
        undo.redo()
        XCTAssertEqual(controller.layoutMode, .merged)
        controller.applyLayout(.smart)
        XCTAssertEqual(controller.textView.string, raw)
    }
    func testCopyUsesCurrentEditedText() throws {
        var copied = ""
        let controller = ScreenshotOCRWindowController(result: .init(text: "original", averageConfidence: 1), defaults: nil, copy: { copied = $0; return true })
        defer { controller.close() }
        controller.textView.string = "current edit"
        controller.copyText()
        XCTAssertEqual(copied, "current edit")
    }
    func testUnpinnedOutsideClickHidesButPinnedWindowStays() {
        let controller = ScreenshotOCRWindowController(result: .init(text: "a", averageConfidence: 1), defaults: nil, copy: { _ in true })
        defer { controller.close() }
        XCTAssertFalse((controller.window as? NSPanel)?.hidesOnDeactivate ?? true, "系统不得在应用失活时绕过钉住状态自动隐藏面板")
        controller.showWindow(nil)
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let pin = controller.window?.contentView.flatMap { descendants($0).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "钉住" } }
        pin?.performClick(nil)
        XCTAssertTrue(controller.isPinned)
        controller.dismissForOutsideClick(nil)
        XCTAssertTrue(controller.window?.isVisible == true)
        controller.togglePin(); controller.dismissForOutsideClick(nil)
        XCTAssertFalse(controller.window?.isVisible == true)
    }
}

private actor OCRLanguageGate: TextRecognizing {
    private var continuation: CheckedContinuation<RecognizedOCRText, Never>?
    private(set) var started = false
    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func finish(_ text: String) { continuation?.resume(returning: .init(text: text, averageConfidence: 1)); continuation = nil }
}

extension OCRResultWindowTests {
    func testLanguageChangePersistsAndRejectsLatePreviousResponseWithoutLosingEdits() async throws {
        let name = "OCRResultWindow.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name)); defer { defaults.removePersistentDomain(forName: name) }
        let old = OCRLanguageGate(), new = OCRLanguageGate()
        let controller = ScreenshotOCRWindowController(image: image(), result: .init(text: "edited text", averageConfidence: 1),
            recognizerFactory: { $0 == "ja-JP" ? new : old }, defaults: defaults, supportedLanguages: ["en-US", "ja-JP"], copy: { _ in true })
        defer { controller.close() }
        controller.togglePin()
        defaults.set("en-US", forKey: OCRRecognitionLanguages.preferenceKey)
        for _ in 0..<100 where !(await old.started) { try await Task.sleep(for: .milliseconds(5)) }
        defaults.set("ja-JP", forKey: OCRRecognitionLanguages.preferenceKey)
        for _ in 0..<100 where !(await new.started) { try await Task.sleep(for: .milliseconds(5)) }
        await new.finish("新しい結果")
        for _ in 0..<100 where controller.isRecognizing { try await Task.sleep(for: .milliseconds(5)) }
        await old.finish("obsolete result")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(defaults.string(forKey: OCRRecognitionLanguages.preferenceKey), "ja-JP")
        XCTAssertEqual(controller.textView.string, "新しい結果")
        XCTAssertTrue(controller.isPinned, "重新识别不能清除钉住状态")
        XCTAssertEqual(controller.window?.level, .floating)
        controller.textView.undoManager?.undo()
        XCTAssertEqual(controller.textView.string, "edited text")
    }
}

extension OCRResultWindowTests {
    func testLayoutModeAndOriginalVisibilityAndWindowGeometryPersistWithoutText() throws {
        let name = "OCRWindowPreferences.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name)); defer { defaults.removePersistentDomain(forName: name) }
        let result = RecognizedOCRText(text: "原始\n换行", averageConfidence: 1)
        let first = ScreenshotOCRWindowController(image: image(), result: result, defaults: defaults, copy: { _ in true })
        first.showWindow(nil)
        first.applyLayout(.merged)
        first.toggleOriginal()
        XCTAssertTrue(first.showsOriginal)
        let initialWidth = try XCTUnwrap(first.window).frame.width
        XCTAssertGreaterThanOrEqual(initialWidth, Design.OCR.minimumSize.width)
        let content = try XCTUnwrap(first.window?.contentView)
        let split = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? NSSplitView }.first)
        split.setPosition(Design.OCR.minimumPanelWidth + 60, ofDividerAt: 0)
        first.window?.contentView?.layoutSubtreeIfNeeded()
        let leftWidth = try XCTUnwrap(first.imagePreview).frame.width
        let frame = try XCTUnwrap(first.window).frame
        first.close()
        let reopened = ScreenshotOCRWindowController(image: image(), result: result, defaults: defaults, copy: { _ in true })
        defer { reopened.close() }
        XCTAssertTrue(reopened.showsOriginal)
        XCTAssertEqual(reopened.layoutMode, .merged)
        XCTAssertEqual(reopened.textView.string, "原始换行")
        XCTAssertEqual(try XCTUnwrap(reopened.window).frame.width, frame.width, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(reopened.imagePreview).frame.width, leftWidth, accuracy: 1)
        let stored = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("ocr.") }
        XCTAssertFalse(stored.values.contains { String(describing: $0).contains(result.text) })
        reopened.showWindow(nil); reopened.toggleOriginal(); reopened.close()
        let hidden = ScreenshotOCRWindowController(image: image(), result: result, defaults: defaults, copy: { _ in true })
        defer { hidden.close() }
        XCTAssertFalse(hidden.showsOriginal)
    }
}

@MainActor final class OCRImagePreviewTests: XCTestCase {
    func testZoomStaysUnderMouseAndDraggingMovesImageAndRightClickRestoresFit() throws {
        let image = NSImage(size: NSSize(width: 100, height: 50))
        let preview = OCRImagePreview(image: image)
        preview.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let original = preview.displayedImageRect
        XCTAssertEqual(original, CGRect(x: 0, y: 50, width: 400, height: 200))
        let point = CGPoint(x: 100, y: 100)
        let u = (point.x - original.minX) / original.width, v = (point.y - original.minY) / original.height
        preview.zoom(by: 2, around: point)
        let zoomed = preview.displayedImageRect
        XCTAssertEqual(zoomed.minX + u * zoomed.width, point.x, accuracy: 0.001)
        XCTAssertEqual(zoomed.minY + v * zoomed.height, point.y, accuracy: 0.001)
        preview.pan(by: CGPoint(x: 10, y: -5))
        XCTAssertEqual(preview.displayedImageRect.minX, zoomed.minX + 10, accuracy: 0.001)
        XCTAssertEqual(preview.displayedImageRect.minY, zoomed.minY - 5, accuracy: 0.001)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        preview.rightMouseDown(with: event)
        XCTAssertEqual(preview.zoom, 1); XCTAssertEqual(preview.offset, .zero)
        XCTAssertEqual(preview.displayedImageRect, original)
    }
}

extension OCRResultLayoutTests {
    private func line(_ text: String, x: CGFloat = 0.1, y: CGFloat, width: CGFloat = 0.8, height: CGFloat = 0.04) -> OCRTextLine {
        .init(text: text, boundingBox: CGRect(x: x, y: y, width: width, height: height))
    }
    func testRestoredSmartLayoutMergesWrapsButPreservesParagraphGapsAndLists() {
        let lines = [line("这是一个", y: 0.9), line("完整段落。", y: 0.85), line("第二段", y: 0.7), line("的内容", y: 0.65), line("• 第一项", y: 0.55), line("• 第二项", y: 0.5)]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: lines.map(\.text).joined(separator: "\n"), lines: lines), "这是一个完整段落。\n第二段的内容\n• 第一项\n• 第二项")
    }
    func testRestoredSmartLayoutDoesNotJoinAcrossColumnsOrLargeHeadings() {
        let lines = [line("Left", y: 0.9, width: 0.3), line("Right", x: 0.6, y: 0.9, width: 0.3), line("column", y: 0.85, width: 0.3), line("column", x: 0.6, y: 0.85, width: 0.3)]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: lines.map(\.text).joined(separator: "\n"), lines: lines), "Left column\nRight column")
        let heading = [line("标题", y: 0.9, height: 0.054), line("段落正文", y: 0.84)]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: "标题\n段落正文", lines: heading), "标题\n段落正文")
    }

    func testSmartJoinsOffsetFragmentsInHorizontalOrderWithoutSpaceBeforeComma() {
        let lines = [
            line(", retained.", x: 0.31, y: 0.904, width: 0.30),
            line("English", x: 0.1, y: 0.9, width: 0.20)
        ]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: ", retained.\nEnglish", lines: lines), "English, retained.")
    }

    func testSmartKeepsSameHeightColumnsSeparateWhileJoiningFragmentsWithinEach() {
        let lines = [
            line("right", x: 0.53, y: 0.902, width: 0.17),
            line("the", x: 0.10, y: 0.9, width: 0.09),
            line("left", x: 0.20, y: 0.904, width: 0.10),
            line("column", x: 0.53, y: 0.85, width: 0.20),
            line("column", x: 0.10, y: 0.85, width: 0.20)
        ]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: lines.map(\.text).joined(separator: "\n"), lines: lines),
                       "the left column\nright column")
    }

    func testSmartMergesRaggedEnglishWrapsAndKeepsShortLineWithoutPunctuation() {
        let lines = [
            line("The first English line wraps", y: 0.9, width: 0.68),
            line("before an unusually long word", y: 0.85, width: 0.76),
            line("and ends here", y: 0.8, width: 0.34),
            line("This is another paragraph", y: 0.75, width: 0.75),
            line("with a final line.", y: 0.7, width: 0.45)
        ]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: lines.map(\.text).joined(separator: "\n"), lines: lines),
                       "The first English line wraps before an unusually long word and ends here\nThis is another paragraph with a final line.")
    }

    func testSmartKeepsShortCodeLinesAndMixedChineseComment() {
        let lines = [
            line("items <- c(1, 2)", y: 0.9, width: 0.29),
            line("n <- length(items)", y: 0.85, width: 0.36),
            line("# 保留这行注释", y: 0.8, width: 0.22),
            line("  print(n)", x: 0.13, y: 0.75, width: 0.20)
        ]
        let code = lines.map(\.text).joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: code, lines: lines), code)
    }

    func testSmartKeepsCodeRowsWhenRecognitionMissesAssignmentOperators() {
        let lines = [
            line("items c- open(\"notes.txt\")", y: 0.9, width: 0.60),
            line("# 保留这行注释", y: 0.85, width: 0.30),
            line("for (i in items) show(i)", y: 0.8, width: 0.58),
            line("done", y: 0.75, width: 0.34)
        ]
        let raw = lines.map(\.text).joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines), raw)
    }

    func testSmartPreservesContinuousRecordsAndAdjacentShortLabelsAfterJoiningFragments() {
        let lines = [
            line("Audit summary", y: 0.94, width: 0.7),
            line("Left column", y: 0.89, width: 0.7),
            line("B01 ｜ east", y: 0.84, width: 0.32),
            line("｜ 14 ｜ pass", x: 0.43, y: 0.842, width: 0.37),
            line("B02 | west | 21 | hold", y: 0.79, width: 0.7),
            line("B03 ｜ north | 16 ｜ pass", y: 0.74, width: 0.7),
            line("End of records", y: 0.69, width: 0.7)
        ]
        let raw = lines.map(\.text).joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines),
                       "Audit summary\nLeft column\nB01 ｜ east ｜ 14 ｜ pass\nB02 | west | 21 | hold\nB03 ｜ north | 16 ｜ pass\nEnd of records")
        XCTAssertEqual(OCRResultLayout.lines.apply(to: raw, lines: lines), raw)
    }

    func testSmartRestoresOnlyOneBlankAtWellSupportedParagraphGap() {
        let lines = [
            line("First paragraph starts", y: 0.9), line("with another line", y: 0.85),
            line("and ends here.", y: 0.8),
            line("Second paragraph starts", y: 0.70), line("with another line", y: 0.65),
            line("and ends here.", y: 0.60),
            line("Third paragraph starts", y: 0.35), line("with another line", y: 0.30),
            line("and ends here.", y: 0.25)
        ]
        let raw = lines.map(\.text).joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines),
                       "First paragraph starts with another line and ends here.\n\nSecond paragraph starts with another line and ends here.\n\nThird paragraph starts with another line and ends here.")
    }

    func testSmartDoesNotInferBlankForHeadingChangeOrAnUnfinishedLine() {
        let lines = [
            line("First line with", y: 0.94), line("a second line", y: 0.89),
            line("with a missing continuation", y: 0.84),
            line("followed by more text.", y: 0.74), line("Another line", y: 0.69),
            line("That ends the paragraph.", y: 0.64),
            line("A heading", y: 0.47, height: 0.057),
            line("Body starts here", y: 0.37), line("and continues.", y: 0.32)
        ]
        let raw = lines.map(\.text).joined(separator: "\n")
        let smart = OCRResultLayout.smart.apply(to: raw, lines: lines)
        XCTAssertFalse(smart.contains("\n\n"))
        XCTAssertTrue(smart.contains("paragraph.\nA heading\nBody"))
    }

    func testSmartDoesNotClassifyAnIsolatedPipeAsARecordBlock() {
        let lines = [
            line("Use A | B inline", y: 0.9),
            line("when describing the", y: 0.85),
            line("two options.", y: 0.8)
        ]
        XCTAssertEqual(OCRResultLayout.smart.apply(to: lines.map(\.text).joined(separator: "\n"), lines: lines),
                       "Use A | B inline when describing the two options.")
    }

    func testSmartDoesNotInferAParagraphFromAnUnspacedBulletLikeCodeFragment() {
        let lines = [
            line("items <- build()", y: 0.9), line("score = quantile(x),", y: 0.85),
            line("•groups = \"drop\"", y: 0.8), line("arrange(desc(score), zone)", y: 0.70),
            line("first <- c(1, 2)", y: 0.65), line("second <- print(first)", y: 0.60)
        ]
        XCTAssertFalse(OCRResultLayout.smart.apply(to: lines.map(\.text).joined(separator: "\n"), lines: lines)
            .contains("\n\n"))
    }

    func testSmartKeepsAlignedFieldRecordsWithoutPipeCharacters() {
        let rows = ["Region     Value    Status", "East       14       pass",
                    "West       21       hold", "North      16       pass"]
        let lines = rows.enumerated().map { line($0.element, y: 0.90 - CGFloat($0.offset) * 0.05) }
        let raw = rows.joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines), raw)
    }

    func testSmartReassemblesDenseTableFieldsAndPreservesRecognizedCharacters() {
        let lines = (0..<16).flatMap { index -> [OCRTextLine] in
            let y = 0.92 - CGFloat(index) * 0.009
            return [
                line("｜hold", x: 0.40, y: y + 0.0002, width: 0.06, height: 0.006),
                line("R-\(100 + index) |", x: 0.05, y: y, width: 0.09, height: 0.006),
                line("\(14 + index)", x: 0.28, y: y - 0.0001, width: 0.026, height: 0.006),
                line("北区", x: 0.18, y: y + 0.0001, width: 0.025, height: 0.006)
            ]
        }
        let header = line("Record ID / Region / Value / State", x: 0.05, y: 0.94, width: 0.42, height: 0.006)
        let overlappingLabel = line("Note", x: 0.46, y: 0.9401, width: 0.10, height: 0.006)
        let all = [header, overlappingLabel] + lines
        let raw = all.map(\.text).joined(separator: "\n")
        let smart = OCRResultLayout.smart.apply(to: raw, lines: all)
        let rows = smart.components(separatedBy: "\n")
        XCTAssertEqual(rows.first, header.text + " Note")
        XCTAssertEqual(rows.dropFirst().map { $0.split(whereSeparator: \.isWhitespace).joined() },
                       (0..<16).map { "R-\(100 + $0)|北区\(14 + $0)｜hold" })
        XCTAssertEqual(OCRResultLayout.lines.apply(to: raw, lines: all), raw)
        XCTAssertEqual(OCRResultLayout.merged.apply(to: raw, lines: all), OCRResultLayout.merged.apply(to: raw))
    }

    func testSmartKeepsRealColumnsSeparateEvenWithSameHeightNumericFields() throws {
        let lines = (0..<16).flatMap { index -> [OCRTextLine] in
            let y = 0.92 - CGFloat(index) * 0.010
            return [
                line("\(index) | Right", x: 0.68, y: y + 0.0002, width: 0.19, height: 0.006),
                line("\(index) | Left", x: 0.05, y: y, width: 0.19, height: 0.006),
                line("\(index) | Middle", x: 0.37, y: y + 0.0001, width: 0.19, height: 0.006)
            ]
        }
        let raw = lines.map(\.text).joined(separator: "\n")
        let smart = OCRResultLayout.smart.apply(to: raw, lines: lines)
        let lastLeft = try XCTUnwrap(smart.range(of: "15 | Left"))
        let firstMiddle = try XCTUnwrap(smart.range(of: "0 | Middle"))
        let lastMiddle = try XCTUnwrap(smart.range(of: "15 | Middle"))
        let firstRight = try XCTUnwrap(smart.range(of: "0 | Right"))
        XCTAssertLessThan(lastLeft.lowerBound, firstMiddle.lowerBound)
        XCTAssertLessThan(lastMiddle.lowerBound, firstRight.lowerBound)
    }

    func testSmartPreservesPythonRowsAndRecoversFourSpaceIndentationFromGeometry() {
        let content = ["# example", "from re import compile", "def parse(value):", "value = value.strip()",
                       "if value:", "for part in value:", "if part:", "return part", "return None",
                       "return value", "return result", "return value"]
        let indents = [0, 0, 0, 4, 4, 8, 12, 16, 16, 12, 8, 4]
        let positions: [CGFloat] = [0.10, 0.149, 0.198, 0.241, 0.289]
        let lines = content.indices.map { index in
            line(content[index], x: positions[indents[index] / 4],
                 y: 0.9 - CGFloat(index) * 0.05, width: 0.012 * CGFloat(content[index].count))
        }
        let raw = content.joined(separator: "\n")
        let expected = zip(content, indents).map { String(repeating: " ", count: $1) + $0 }.joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines), expected)
        XCTAssertEqual(OCRResultLayout.lines.apply(to: raw, lines: lines), raw)
    }

    func testSmartRecoversTwoSpaceJSONWithoutChangingExistingWhitespace() {
        let content = ["{", "\"metadata\": {", "    \"count\": 12,", "\"label\": \"example\"", "},", "\"active\": true", "}"]
        let indents = [0, 2, 4, 4, 2, 2, 0]
        let lines = content.indices.map { index in
            line(content[index], x: 0.1 + CGFloat(indents[index]) * 0.014, y: 0.9 - CGFloat(index) * 0.05,
                 width: CGFloat(content[index].trimmingCharacters(in: .whitespaces).count) * 0.014)
        }
        let raw = content.joined(separator: "\n")
        let expected = zip(content, indents).map { String(repeating: " ", count: $1) + $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines), expected)
    }

    func testSmartDoesNotAddIndentationToParagraphsOrCenteredHeading() {
        let content = ["示例标题", "第一段开头", "这里是正文。", "第二段开头", "这里也是正文。"]
        let positions: [CGFloat] = [0.30, 0.14, 0.10, 0.14, 0.10]
        let lines = content.indices.map { index in
            line(content[index], x: positions[index], y: 0.9 - CGFloat(index) * 0.06,
                 width: 0.04 * CGFloat(content[index].count), height: index == 0 ? 0.06 : 0.04)
        }
        let result = OCRResultLayout.smart.apply(to: content.joined(separator: "\n"), lines: lines)
        XCTAssertFalse(result.split(separator: "\n").contains { $0.hasPrefix(" ") })
    }

    func testSmartKeepsPythonBreaksWhenTheIndentationGridIsUnstable() {
        let content = ["from re import compile", "def parse(value):", "if value:", "return value",
                       "return None", "return result"]
        let origins: [CGFloat] = [0.10, 0.10, 0.13, 0.13, 0.17, 0.17]
        let lines = content.indices.map { index in
            line(content[index], x: origins[index], y: 0.9 - CGFloat(index) * 0.05,
                 width: 0.012 * CGFloat(content[index].count))
        }
        let raw = content.joined(separator: "\n")
        XCTAssertEqual(OCRResultLayout.smart.apply(to: raw, lines: lines), raw)
    }
}

extension OCRResultWindowTests {
    func testOutsideClickHidesAndReopenRestoresSameTextImageAndUndoHistory() throws {
        let controller = ScreenshotOCRWindowController(image: image(), result: .init(text: "before", averageConfidence: 1), defaults: nil, copy: { _ in true })
        defer { controller.close() }
        controller.showWindow(nil)
        let window = try XCTUnwrap(controller.window)
        let original = try XCTUnwrap(controller.imagePreview?.image)
        controller.replaceText("edited text", action: "编辑")
        var closeEvents = 0
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in closeEvents += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        controller.dismissForOutsideClick(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(closeEvents, 0)
        controller.showWindow(nil)
        XCTAssertTrue(controller.window === window)
        XCTAssertTrue(controller.imagePreview?.image === original)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(controller.textView.string, "edited text")
        controller.textView.undoManager?.undo()
        XCTAssertEqual(controller.textView.string, "before")
        controller.close()
        XCTAssertEqual(closeEvents, 1)
    }
}

extension OCRResultWindowTests {
    func testReplacingImageKeepsPinnedStateAndOutsideClicksDoNotHideNewResult() throws {
        let previous = ScreenshotOCRWindowController(image: image(), result: .init(text: "old image", averageConfidence: 1), defaults: nil, copy: { _ in true })
        previous.showWindow(nil); previous.togglePin(); previous.hide()
        let replacement = ScreenshotOCRWindowController(image: image(), result: .init(text: "new image", averageConfidence: 1), defaults: nil, copy: { _ in true })
        defer { replacement.close() }
        replacement.inheritPinState(from: previous)
        previous.close()
        replacement.showWindow(nil)
        XCTAssertTrue(replacement.isPinned)
        XCTAssertEqual(replacement.window?.level, .floating)
        XCTAssertEqual(replacement.textView.string, "new image")
        let content = try XCTUnwrap(replacement.window?.contentView)
        let pin = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? NSButton }
            .first { $0.action == NSSelectorFromString("togglePin") })
        XCTAssertEqual(pin.accessibilityValue() as? String, L10n.text("pinned"))
        replacement.dismissForOutsideClick(nil)
        XCTAssertTrue(replacement.window?.isVisible == true)
        replacement.inheritPinState(from: replacement)
        XCTAssertTrue(replacement.isPinned, "重新打开同一窗口不能再次翻转状态")
    }
    func testReplacingUnpinnedResultStaysUnpinnedAndDoesNotPersistPinAsContentPreference() throws {
        let suite = "OCRPinSession.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        let previous = ScreenshotOCRWindowController(result: .init(text: "old", averageConfidence: 1), defaults: defaults, copy: { _ in true })
        previous.togglePin(); previous.togglePin()
        let replacement = ScreenshotOCRWindowController(result: .init(text: "new", averageConfidence: 1), defaults: defaults, copy: { _ in true })
        defer { replacement.close() }
        replacement.inheritPinState(from: previous); previous.close()
        replacement.showWindow(nil)
        XCTAssertFalse(replacement.isPinned)
        replacement.dismissForOutsideClick(nil)
        XCTAssertFalse(replacement.window?.isVisible == true)
        replacement.togglePin()
        XCTAssertTrue(replacement.isPinned)
        let newSession = ScreenshotOCRWindowController(result: .init(text: "new session", averageConfidence: 1), defaults: defaults, copy: { _ in true })
        defer { newSession.close() }
        XCTAssertFalse(newSession.isPinned)
    }
}
