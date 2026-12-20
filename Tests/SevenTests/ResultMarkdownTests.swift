import AppKit
import XCTest
@testable import Seven

@MainActor
final class ResultMarkdownTests: XCTestCase {
    func testNativeMarkdownPreservesBlocksInlineStylesAndCodeWhitespace() throws {
        let source = """
            # Title

            **bold** *italic* ~~removed~~ `inline` [Link](https://example.com)
            second line

            3. Parent
               - Nested
            4. Another

            > Quoted

            ---

            ```text
            \t  code
              second

            ```

            | Name | Count |
            | :--- | ---: |
            | *Seven* | 2 |
            """
        let document = try ResultMarkdownDocument.parse(source)
        let rendered = ResultMarkdownRenderer(palette: .system).render(document)
        let text = rendered.string as NSString
        func attrs(_ needle: String) throws -> [NSAttributedString.Key: Any] {
            let location = text.range(of: needle).location
            XCTAssertNotEqual(location, NSNotFound, needle)
            guard location != NSNotFound else { throw CocoaError(.coderReadCorrupt) }
            return rendered.attributes(at: location, effectiveRange: nil)
        }
        func paragraph(_ needle: String) throws -> NSParagraphStyle {
            try XCTUnwrap(attrs(needle)[.paragraphStyle] as? NSParagraphStyle)
        }

        XCTAssertEqual(try paragraph("Title").headerLevel, 1)
        let bold = try XCTUnwrap(attrs("bold")[.font] as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: bold).contains(.boldFontMask))
        let italic = try XCTUnwrap(attrs("italic")[.font] as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: italic).contains(.italicFontMask))
        XCTAssertEqual(try attrs("removed")[.strikethroughStyle] as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertTrue(try XCTUnwrap(attrs("inline")[.font] as? NSFont).isFixedPitch)
        XCTAssertEqual(try attrs("Link")[.link] as? URL, URL(string: "https://example.com"))
        XCTAssertTrue(rendered.string.contains("Link\u{2028}second line"))
        XCTAssertTrue(rendered.string.contains("3.\tParent\n•\tNested\n4.\tAnother"))
        XCTAssertGreaterThan(try paragraph("Nested").firstLineHeadIndent, try paragraph("Parent").firstLineHeadIndent)
        XCTAssertEqual(try attrs("Quoted")[ResultMarkdownRenderer.quoteDepthAttribute] as? Int, 1)
        XCTAssertEqual(try attrs("\u{200B}")[ResultMarkdownRenderer.ruleAttribute] as? Bool, true)
        XCTAssertTrue(rendered.string.contains("\t  code\n  second\n\n"))
        XCTAssertEqual(try paragraph("code").lineBreakMode, .byCharWrapping)

        let header = try XCTUnwrap(paragraph("Name").textBlocks.last as? NSTextTableBlock)
        let cell = try XCTUnwrap(paragraph("Seven").textBlocks.last as? NSTextTableBlock)
        XCTAssertTrue(header.table === cell.table)
        XCTAssertEqual(cell.startingRow, 1)
        XCTAssertEqual(header.table.numberOfColumns, 2)
        XCTAssertEqual(try paragraph("Count").alignment, .right)

        let view = StreamingResultTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 1))
        view.textContainer?.containerSize = NSSize(width: 260, height: 2000)
        view.replace(with: rendered)
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layout.ensureLayout(for: container)
        let name = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: text.range(of: "Name"), actualCharacterRange: nil), in: container)
        let count = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: text.range(of: "Count"), actualCharacterRange: nil), in: container)
        XCTAssertEqual(name.minY, count.minY, accuracy: 1)
        XCTAssertGreaterThan(count.minX, name.minX)
        XCTAssertLessThanOrEqual(count.maxX, 260)
    }

    func testTaskListKeepsBothStatesAndOrderedStart() throws {
        let result = try ResultMarkdownDocument.parse("3. Third\n4. Fourth\n\n- [x] Done\n- [ ] Todo")
        let text = ResultMarkdownRenderer(palette: .system).render(result).string
        XCTAssertTrue(text.contains("3.\tThird\n4.\tFourth"))
        XCTAssertTrue(text.contains("☑\tDone\n☐\tTodo"))
    }

    func testFencedLanguageHighlightsCodeWithoutChangingItsCharacters() throws {
        let source = #"""
            ```python
            # keep "quotes"
            print("Seven # sample", 23)
            ```
            """#
        let rendered = ResultMarkdownRenderer(palette: .system).render(try ResultMarkdownDocument.parse(source))
        let text = rendered.string as NSString
        func color(at token: String) throws -> NSColor {
            let range = text.range(of: token)
            guard range.location != NSNotFound else { throw CocoaError(.coderReadCorrupt) }
            return try XCTUnwrap(rendered.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
        }
        XCTAssertTrue(rendered.string.hasSuffix("# keep \"quotes\"\nprint(\"Seven # sample\", 23)\n"))
        XCTAssertNotEqual(try color(at: "# keep"), try color(at: "Seven # sample"))
        XCTAssertNotEqual(try color(at: "23"), try color(at: "print"))
    }

    func testInlineTableLeavesMoreWidthForExplanationsThanShortLabels() throws {
        let source = "| ID | Description |\n| --- | --- |\n| 2 | Water temperature after a seven-minute walk |"
        let renderer = ResultMarkdownRenderer(palette: .system)
        let rendered = renderer.render(try ResultMarkdownDocument.parse(source), availableWidth: 520)
        let text = rendered.string as NSString
        let storage = NSTextStorage(attributedString: rendered)
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 520, height: 1000))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        func cellBounds(_ value: String) throws -> NSRect {
            let range = text.range(of: value)
            guard range.location != NSNotFound else { throw CocoaError(.coderReadCorrupt) }
            let style = try XCTUnwrap(storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
            let block = try XCTUnwrap(style.textBlocks.last as? NSTextTableBlock)
            return layout.boundsRect(for: block, at: layout.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
        }
        let short = try cellBounds("ID")
        let long = try cellBounds("Description")
        XCTAssertEqual(short.minY, long.minY, accuracy: 1)
        XCTAssertGreaterThan(long.width, short.width + 50)
        XCTAssertLessThanOrEqual(long.maxX, 520)

        let narrow = renderer.render(try ResultMarkdownDocument.parse(source), availableWidth: 304)
        XCTAssertTrue(narrow.string.contains("seven-minute walk"), "An ordinary two-column table should wrap its description inside the card")
    }

    func testCodeBlockActionCopiesOnlyThatBlocksCurrentCode() throws {
        let renderer = ResultMarkdownRenderer(palette: .system)
        let view = StreamingResultTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 500))
        view.copiesSelectionAsPlainText = true
        let fence = "```"
        func render(firstLine: String) throws {
            let source = "Before\n\n\(fence)python\n\(firstLine)\n\n\(fence)\n\n\(fence)text\nsecond block\n\(fence)"
            view.replace(with: renderer.render(try ResultMarkdownDocument.parse(source)), markdown: true)
            view.layoutSubtreeIfNeeded()
        }
        try render(firstLine: "  print('initial')")
        let header = try XCTUnwrap(view.subviews.compactMap { $0 as? ResultMarkdownCodeHeader }.first)
        let copyButton = try XCTUnwrap(header.accessibleControls.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(copyButton.accessibilityLabel(), L10n.text("copyCode"))
        XCTAssertTrue(view.accessibilityChildren()?.contains { ($0 as? NSButton) === copyButton } ?? false)
        let target = copyButton.convert(NSPoint(x: copyButton.bounds.midX, y: copyButton.bounds.midY), to: nil)
        XCTAssertTrue(view.hitTest(target) === copyButton, "Code copy must receive clicks at its visible position")

        try render(firstLine: "  print('🧪')")
        let pasteboard = NSPasteboard(name: .init("SevenTests.CodeBlock.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(header.copyCode(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "  print('🧪')\n\n")
        view.setSelectedRange(NSRange(location: 0, length: (view.string as NSString).length))
        XCTAssertTrue(view.copyPlainSelection(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "Before\n  print('🧪')\n\nsecond block\n")
    }

    func testMarkdownDoesNotAddEmptyLinesAtTheEnd() throws {
        let renderer = ResultMarkdownRenderer(palette: .system)
        let prose = try ResultMarkdownDocument.parse("第一行\n第二行\n第三行")
        XCTAssertEqual(renderer.render(prose).string, "第一行\u{2028}第二行\u{2028}第三行")

        let table = try ResultMarkdownDocument.parse("| 车次 | 状态 |\n| --- | --- |\n| G101 | 准点 |")
        let rendered = renderer.render(table).string
        XCTAssertTrue(rendered.hasSuffix("准点\n"))
        XCTAssertFalse(rendered.hasSuffix("\n\n"))

        let code = try ResultMarkdownDocument.parse("```text\n    code\n\n```")
        XCTAssertEqual(renderer.render(code).string, "\u{200B}\n    code\n\n")
    }

    func testNativeTablePaintBoundsFitTheBodyAtDifferentWidths() throws {
        let source = "| 车次 | 状态 |\n| --- | --- |\n| G101 | 准点 |"
        let rendered = ResultMarkdownRenderer(palette: .system).render(try ResultMarkdownDocument.parse(source))
        let text = rendered.string as NSString
        let cellRange = text.range(of: "准点")
        let paragraph = try XCTUnwrap(rendered.attribute(.paragraphStyle, at: cellRange.location, effectiveRange: nil) as? NSParagraphStyle)
        let cell = try XCTUnwrap(paragraph.textBlocks.last as? NSTextTableBlock)
        for width: CGFloat in [180, 304, 527, 900] {
            let storage = NSTextStorage(attributedString: rendered)
            let manager = NSLayoutManager()
            let container = NSTextContainer(containerSize: NSSize(width: width, height: 1000))
            container.lineFragmentPadding = 0
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
            let glyph = manager.glyphIndexForCharacter(at: cellRange.location)
            let bounds = manager.boundsRect(for: cell, at: glyph, effectiveRange: nil)
            XCTAssertGreaterThan(bounds.width, 0)
            XCTAssertLessThanOrEqual(bounds.maxX, width, "Width \(width) must include the entire border")
        }
    }

    func testModelGeneratedBoldLabelsRenderWithoutStandardDelimiterSpacing() throws {
        let source = """
            **翻译：**The train is late.

            **意思：**这里说明火车会晚到。
            **说明： **星号前留了空格。

            ```text
            **翻译： **代码需要保留星号和空格。
            ```
            """
        let document = try ResultMarkdownDocument.parse(source)
        let result = ResultMarkdownRenderer(palette: .system).render(document)
        let displayed = result.string as NSString
        XCTAssertTrue(result.string.hasPrefix("翻译：The train is late.\n"))
        XCTAssertTrue(result.string.contains("意思：这里说明火车会晚到。"))
        XCTAssertTrue(result.string.contains("说明： 星号前留了空格。"))
        XCTAssertTrue(result.string.contains("**翻译： **代码需要保留星号和空格。"))
        XCTAssertTrue(document.speechText.hasPrefix("翻译：The train is late."))
        for label in ["翻译：", "意思：", "说明："] {
            let range = displayed.range(of: label)
            let font = try XCTUnwrap(result.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask), label)
        }
    }

    func testLeadingLabelCompatibilityKeepsEscapedAndInlineCodeStarsLiteral() throws {
        let source = #"""
            \*\*翻译： **刻意显示星号。
            `**意思： **` 是行内代码。
            """#
        let result = ResultMarkdownRenderer(palette: .system).render(try ResultMarkdownDocument.parse(source))
        XCTAssertTrue(result.string.hasPrefix("**翻译： **刻意显示星号。"))
        XCTAssertTrue(result.string.contains("**意思： ** 是行内代码。"))
    }

    func testSpeechKeepsProseAndLabelsWithoutCodeBlocksOrURLs() throws {
        let result = try ResultMarkdownDocument.parse("""
            # Title

            **Say** [named link](https://example.com/sensitive) or <https://example.com/auto>.
            Then read `sample`.

            - First item
              - Second item

            ```
            SECRET CODE
            ```

            Last. https://example.com/bare
            """)
        XCTAssertTrue(result.speechText.contains("Say named link"))
        XCTAssertTrue(result.speechText.contains("Then read sample."))
        XCTAssertTrue(result.speechText.contains("First item\n\nSecond item"))
        XCTAssertTrue(result.speechText.hasSuffix("Last."))
        XCTAssertFalse(result.speechText.contains("SECRET"))
        XCTAssertFalse(result.speechText.contains("https"))
        XCTAssertFalse(result.speechText.contains("**"))
    }

    func testRenderedImagesAndHTMLStayInertAndExternalLinksRequireConsent() throws {
        let document = try ResultMarkdownDocument.parse("""
            ![Alternative](https://example.com/image.png) ![Data image](data:image/png;base64,AA)
            [Local](file:///tmp/sample) [Script](javascript:alert%281%29)
            [Web](https://example.com/link) [HTTP](http://example.com)
            <img src="https://example.com/resource.png">
            """)
        let rendered = ResultMarkdownRenderer(palette: .system).render(document)
        XCTAssertTrue(rendered.string.contains("Alternative Data image"))
        XCTAssertTrue(rendered.string.contains("<img src="))
        XCTAssertFalse(rendered.string.contains("image.png"))
        var links: [URL] = []
        rendered.enumerateAttributes(in: NSRange(location: 0, length: rendered.length)) { attrs, _, _ in
            XCTAssertNil(attrs[.attachment])
            if let link = attrs[.link] as? URL { links.append(link) }
        }
        XCTAssertEqual(links.map(\.scheme), ["https", "http"])
        var opened: [URL] = []
        var decision: (@MainActor (Bool) -> Void)?
        for invalid in ["file:///tmp/sample", "javascript:alert(1)", "data:text/plain,z", "https://name@example.com"] {
            let url = try XCTUnwrap(URL(string: invalid))
            ResultMarkdownLink.open(url, confirm: { _, _ in XCTFail("危险链接不能弹确认") }, using: { opened.append($0) })
        }
        ResultMarkdownLink.open(links[0], confirm: { url, handler in
            XCTAssertEqual(url, links[0])
            decision = handler
        }, using: { opened.append($0) })
        XCTAssertTrue(opened.isEmpty)
        decision?(false)
        XCTAssertTrue(opened.isEmpty)
        ResultMarkdownLink.open(links[1], confirm: { _, handler in handler(true) }, using: { opened.append($0) })
        XCTAssertEqual(opened, [links[1]])
    }

    func testUnicodeSelectionSurvivesReflowAndCopiesOnlyVisiblePlainText() throws {
        let view = StreamingResultTextView()
        view.isEditable = false
        view.isSelectable = true
        let selection = "👩‍💻 e\u{301}"
        let original = "# Heading\n\n**\(selection)**"
        view.replace(with: NSAttributedString(string: original))
        view.setSelectedRange((original as NSString).range(of: selection))
        let markdown = try ResultMarkdownDocument.parse(original + "\nnext")
        view.replace(with: ResultMarkdownRenderer(palette: .system).render(markdown), preservingSelection: true)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), selection)

        let clipboard = NSPasteboard(name: .init("SevenTests.Markdown.\(UUID())"))
        defer { clipboard.releaseGlobally() }
        XCTAssertTrue(view.copyPlainSelection(to: clipboard))
        XCTAssertNil(clipboard.data(forType: .rtf))
        XCTAssertNil(clipboard.data(forType: .rtfd))
        XCTAssertNil(clipboard.data(forType: .html))
        XCTAssertEqual(clipboard.string(forType: .string), selection)
        view.setSelectedRange(NSRange(location: 0, length: (view.string as NSString).length))
        XCTAssertTrue(view.copyPlainSelection(to: clipboard))
        XCTAssertTrue(clipboard.string(forType: .string)?.contains(selection + "\nnext") == true)
    }

    func testParserPreservesStructuredASTAcrossListsQuotesTablesSmartPunctuationAndEdgeCases() throws {
        let source = """
            ## "Smart" --- Section

            > > Nested **bold *and italic* ~~strike~~** with `code` and <span>tag</span>

            - [x] Checked item
            - [ ] Unchecked item

              2. Ordered start
              3. Next ordered

            <div class="raw">block html</div>

            ```
            plain fence
            ```

            | Left | Center | Right | Default |
            | :--- | :---: | ---: | --- |
            | a | **b** | [site](https://example.com) | `c` |

            First line
            **提示： **紧跟软换行后的粗体标签。
            """
        let doc = try ResultMarkdownDocument.parse(source)

        XCTAssertEqual(doc.blocks.count, 10)
        guard case .heading(2, let hRuns) = doc.blocks[0].content else {
            return XCTFail("Expected level-2 heading")
        }
        XCTAssertEqual(hRuns.map(\.text).joined(), "\u{201C}Smart\u{201D} \u{2014} Section")

        XCTAssertEqual(doc.blocks[1].quoteDepth, 2)
        guard case .paragraph(let qRuns) = doc.blocks[1].content else {
            return XCTFail("Expected nested quote paragraph")
        }
        XCTAssertTrue(qRuns.contains { $0.text == "and italic" && $0.style == [.bold, .italic] })
        XCTAssertTrue(qRuns.contains { $0.text == "strike" && $0.style == [.bold, .strike] })
        XCTAssertTrue(qRuns.contains { $0.text == "code" && $0.style == [.code] })
        XCTAssertTrue(qRuns.contains { $0.text == "<span>" && !$0.speaks })

        XCTAssertEqual(doc.blocks[2].quoteDepth, 0)
        XCTAssertEqual(doc.blocks[2].indent, 1)
        XCTAssertEqual(doc.blocks[2].listMarker, "☑")
        XCTAssertEqual(doc.blocks[3].listMarker, "☐")
        XCTAssertEqual(doc.blocks[4].indent, 2)
        XCTAssertEqual(doc.blocks[4].listMarker, "2.")
        XCTAssertEqual(doc.blocks[5].listMarker, "3.")

        guard case .paragraph(let htmlRuns) = doc.blocks[6].content else {
            return XCTFail("Expected HTML block paragraph")
        }
        XCTAssertEqual(htmlRuns, [ResultMarkdownDocument.Run(text: "<div class=\"raw\">block html</div>\n", speaks: false)])

        guard case .code(let code) = doc.blocks[7].content else {
            return XCTFail("Expected unlabeled fenced code block")
        }
        XCTAssertNil(code.language)
        XCTAssertEqual(code.text, "plain fence\n")

        guard case .table(let rows, let alignments) = doc.blocks[8].content else {
            return XCTFail("Expected 4-column table")
        }
        XCTAssertEqual(alignments, [.left, .center, .right, .left])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1][2].first?.link, URL(string: "https://example.com"))

        guard case .paragraph(let repairRuns) = doc.blocks[9].content else {
            return XCTFail("Expected repaired bold label paragraph")
        }
        XCTAssertTrue(repairRuns.contains { $0.text == "提示：" && $0.style == [.bold] })
        XCTAssertTrue(repairRuns.contains { $0.text == " 紧跟软换行后的粗体标签。" && $0.style == [] })
    }

    func testParserBoundsLargeInputAndPathologicalTable() throws {
        let text = String(repeating: "译", count: ResultMarkdownDocument.maximumSourceBytes)
        XCTAssertThrowsError(try ResultMarkdownDocument.parse(text)) {
            XCTAssertEqual($0 as? ResultMarkdownDocument.Fallback, .sourceSize)
        }
        let table = "| A | B | C | D |\n|---|---|---|---|\n" + String(repeating: "| x | y | z | w |\n", count: 100)
        XCTAssertThrowsError(try ResultMarkdownDocument.parse(table)) {
            XCTAssertEqual($0 as? ResultMarkdownDocument.Fallback, .complexity)
        }
    }

    func testUpdatesCoalesceAndReplacePendingWorkOnCompletionAndRetry() async throws {
        var deliveries: [MarkdownSnapshot] = []
        let updates = ResultMarkdownUpdates(interval: .milliseconds(80)) { snapshot, _ in deliveries.append(snapshot) }
        var first = MarkdownOutput()
        updates.submit(MarkdownSnapshot(output: first, text: "First"))
        updates.submit(MarkdownSnapshot(output: first, text: "First **draft**"))
        try await waitUntil { deliveries.count == 1 }
        XCTAssertEqual(deliveries.map(\.text), ["First **draft**"])

        updates.submit(MarkdownSnapshot(output: first, text: "Abandoned"))
        updates.suspend()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(deliveries.count, 1)
        first.status = .interrupted
        updates.submit(MarkdownSnapshot(output: first, text: "Abandoned"))

        var retry = MarkdownOutput()
        updates.submit(MarkdownSnapshot(output: retry, text: "Pending"))
        retry.status = .completed
        updates.submit(MarkdownSnapshot(output: retry, text: "Final **text**"))
        try await waitUntil { deliveries.count == 2 }
        XCTAssertEqual(deliveries.last, MarkdownSnapshot(output: retry, text: "Final **text**"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(deliveries.count, 2)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "等待 Markdown 更新超时")
    }
}
