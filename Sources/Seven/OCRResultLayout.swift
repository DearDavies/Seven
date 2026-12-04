import Foundation
import Vision

/// Formatting only reflows the current text; geometry metadata is used only for unedited recognition results.
enum OCRResultLayout: String, CaseIterable {
    case smart, merged, lines
    static let preferenceKey = "ocr.layout.v1"
    var title: String { switch self { case .smart: return L10n.text("smartLayout"); case .merged: return L10n.text("mergeLineBreaks"); case .lines: return L10n.text("keepLineBreaks") } }

    func apply(to text: String, lines: [OCRTextLine] = []) -> String {
        if self == .lines { return text }
        let rows = text.components(separatedBy: .newlines)
        if self == .merged {
            return rows.reduce("") { Self.join($0, $1.trimmingCharacters(in: .whitespaces)) }
        }
        if !lines.isEmpty, lines.map(\.text).joined(separator: "\n") == text,
           lines.allSatisfy({ !$0.boundingBox.isEmpty && !$0.boundingBox.isInfinite && !Self.isBlank($0.text) }) {
            let advance = Self.typicalAdvance(lines)
            let columns = Self.columns(lines, advance: advance)
            return columns.map { column in
                if let table = Self.denseTableRows(column, advance: advance) {
                    return table.joined(separator: "\n")
                }
                return Self.layoutColumn(Self.physicalRows(column, advance: advance), advance: advance,
                                         restoresCodeIndentation: columns.count == 1)
            }.joined(separator: "\n")
        }
        // Edited text has no reliable geometry.
        return Self.reflow(rows) { index in
            Self.preservesBreak(rows[index - 1], rows[index]) || Self.endsSentence(rows[index - 1])
        }
    }

    private static func reflow(_ rows: [String], preservesBreak: (Int) -> Bool) -> String {
        guard var output = rows.first else { return "" }
        for index in rows.indices.dropFirst() {
            let row = rows[index]
            output = preservesBreak(index) ? output + "\n" + row : join(output, row.trimmingCharacters(in: .whitespaces))
        }
        return output
    }

    /// Estimate horizontal distances in the same coordinate space as the boxes' x positions.
    private static func typicalAdvance(_ lines: [OCRTextLine]) -> CGFloat {
        let advances = lines.compactMap { line -> CGFloat? in
            let count = line.text.trimmingCharacters(in: .whitespaces).count
            return count > 1 ? line.boundingBox.width / CGFloat(count) : nil
        }
        return median(advances) ?? median(lines.map { $0.boundingBox.width }) ?? 0
    }

    static func geometricColumns(_ lines: [OCRTextLine]) -> [[OCRTextLine]] {
        columns(lines, advance: typicalAdvance(lines))
    }

    static func preservesPhysicalLine(_ text: String) -> Bool {
        isStructured(text) || isRecord(text) || text.range(of: codeSyntax, options: .regularExpression) != nil
    }

    /// A column split needs an uninterrupted gutter and multiple physical rows on both sides.
    private static func columns(_ lines: [OCRTextLine], advance: CGFloat) -> [[OCRTextLine]] {
        guard lines.count >= 4 else { return [lines] }
        let sorted = lines.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        let extent = sorted.reduce(CGRect.null) { $0.union($1.boundingBox) }
        let height = median(lines.map { $0.boundingBox.height }) ?? 0
        var rightEdge = sorted[0].boundingBox.maxX
        var widestGutter = max(advance * 3, extent.width * 0.065)
        var bestSplit: Int?
        for index in sorted.indices.dropFirst() {
            let gutter = sorted[index].boundingBox.minX - rightEdge
            rightEdge = max(rightEdge, sorted[index].boundingBox.maxX)
            guard index >= 2, sorted.count - index >= 2, gutter > widestGutter else { continue }
            let left = sorted[..<index].reduce(CGRect.null) { $0.union($1.boundingBox) }
            let right = sorted[index...].reduce(CGRect.null) { $0.union($1.boundingBox) }
            let sharedHeight = min(left.maxY, right.maxY) - max(left.minY, right.minY)
            guard left.height > height * 1.5, right.height > height * 1.5,
                  sharedHeight > height, min(left.width, right.width) > extent.width * 0.15 else { continue }
            widestGutter = gutter
            bestSplit = index
        }
        guard let bestSplit else { return [lines] }
        return columns(Array(sorted[..<bestSplit]), advance: advance)
            + columns(Array(sorted[bestSplit...]), advance: advance)
    }

    private struct PhysicalRow {
        var anchor: CGRect
        var bounds: CGRect
        var fragments: [OCRTextLine]

        init(_ fragment: OCRTextLine) {
            anchor = fragment.boundingBox
            bounds = anchor
            fragments = [fragment]
        }

        mutating func add(_ fragment: OCRTextLine, advance: CGFloat) -> Bool {
            let box = fragment.boundingBox
            let overlap = min(anchor.maxY, box.maxY) - max(anchor.minY, box.minY)
            let horizontalGap = max(box.minX - bounds.maxX, bounds.minX - box.maxX)
            let slightOverlap = min(advance, min(box.width, bounds.width) * 0.12)
            guard overlap >= min(anchor.height, box.height) * 0.5,
                  abs(anchor.midY - box.midY) <= max(anchor.height, box.height) * 0.55,
                  horizontalGap >= -slightOverlap, horizontalGap <= advance * 6 else { return false }
            fragments.append(fragment)
            bounds = bounds.union(box)
            if box.height > anchor.height { anchor = box }
            return true
        }

        var line: OCRTextLine {
            let ordered = fragments.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            let text = ordered.reduce("") { joinFragments($0, $1.text) }
            return OCRTextLine(text: text, boundingBox: bounds)
        }
    }

    private static func physicalRows(_ lines: [OCRTextLine], advance: CGFloat) -> [OCRTextLine] {
        let ordered = lines.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [PhysicalRow] = []
        for line in ordered {
            if let last = rows.indices.last, rows[last].add(line, advance: advance) {
                continue
            }
            rows.append(PhysicalRow(line))
        }
        return rows.map(\.line)
    }

    private static func denseTableRows(_ lines: [OCRTextLine], advance: CGFloat) -> [String]? {
        // Apply only inside a detected column. Isolated fragments still use normal prose layout.
        guard lines.count >= 36, advance > 0, let height = median(lines.map { $0.boundingBox.height }),
              height <= 0.009 else { return nil }
        var rows: [[OCRTextLine]] = []
        for line in lines.sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
            // Use a fixed anchor to prevent two close rows from chaining through a tall glyph.
            if let anchor = rows.last?.first, anchor.boundingBox.midY - line.boundingBox.midY <= height * 0.45 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        let dataRows = rows.filter { row in
            row.count >= 3
                && row.contains { $0.text.contains(where: { "|｜│".contains($0) }) }
                && row.contains { $0.text.range(of: #"^\s*[|｜│]?\s*[+-]?\d"#, options: .regularExpression) != nil }
        }.count
        guard dataRows >= 10, dataRows * 4 >= rows.count else { return nil }
        return rows.map { row in
            let ordered = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var text = ordered[0].text
            for (left, right) in zip(ordered, ordered.dropFirst()) {
                // Approximate visible field spacing without changing the recognized tokens.
                if text.last?.isWhitespace == false, right.text.first?.isWhitespace == false {
                    let gap = (right.boundingBox.minX - left.boundingBox.maxX) / advance
                    let spaces = Int(min(32, max(1, gap.rounded())))
                    text += String(repeating: " ", count: spaces)
                }
                text += right.text
            }
            return text
        }
    }

    private static func layoutColumn(_ rows: [OCRTextLine], advance: CGFloat, restoresCodeIndentation: Bool) -> String {
        guard !rows.isEmpty else { return "" }
        let protected = recordRows(rows, advance: advance)
        let code = codeTranscription(rows, advance: advance, restoresIndentation: restoresCodeIndentation)
        func render(_ indices: Range<Int>) -> String {
            if let code { return code[indices].joined(separator: "\n") }
            return reflow(rows[indices], advance: advance, protected: protected)
        }
        let pairs = zip(rows, rows.dropFirst())
        let gaps = pairs.compactMap { a, b -> CGFloat? in
            let height = max(a.boundingBox.height, b.boundingBox.height)
            let gap = a.boundingBox.minY - b.boundingBox.maxY
            return gap >= 0 && gap <= height * 0.8 ? gap : nil
        }
        let typicalGap = median(gaps) ?? 0
        let pitch = regularLinePitch(pairs)
        var start = 0
        var output = ""
        for (offset, pair) in pairs.enumerated() {
            let (a, b) = pair
            let next = offset + 1
            let height = max(a.boundingBox.height, b.boundingBox.height)
            let gap = a.boundingBox.minY - b.boundingBox.maxY
            let distance = a.boundingBox.midY - b.boundingBox.midY
            let similarHeight = height <= min(a.boundingBox.height, b.boundingBox.height) * 1.25
            let hasParagraphGap = pitch.map { distance >= $0 * 1.7 && gap >= height * 0.7 } ?? false
            let blankLine = similarHeight && hasParagraphGap
                && (endsSentence(a.text) || isParagraphItem(a.text) || isParagraphItem(b.text) || protected.contains(offset))
            if blankLine || distance <= 0 || gap > max(height * 0.8, typicalGap * 1.8)
                || height > min(a.boundingBox.height, b.boundingBox.height) * 1.4 {
                output += render(start..<next)
                output += blankLine ? "\n\n" : "\n"
                start = next
            }
        }
        return output + render(start..<rows.count)
    }

    private static func codeTranscription(_ rows: [OCRTextLine], advance: CGFloat, restoresIndentation: Bool) -> [String]? {
        let text = rows.map(\.text)
        let pythonLines = text.filter { $0.range(of: pythonSyntax, options: .regularExpression) != nil }.count
        let python = pythonLines >= 3 && pythonLines * 4 >= rows.count
            && text.contains { $0.range(of: pythonDeclaration, options: .regularExpression) != nil }
        let properties = text.filter { $0.range(of: jsonProperty, options: .regularExpression) != nil }.count
        let braces = text.filter { $0.range(of: #"^\s*[\[\]{}｛｝]\s*,?\s*$"#, options: .regularExpression) != nil }.count
        let json = properties >= 2 && properties * 3 >= rows.count && (braces >= 2 || properties >= 6)
        let declarations = text.filter { $0.range(of: braceDeclaration, options: .regularExpression) != nil }.count
        let braceCode = declarations >= 2 && braces >= 1
            && text.filter { $0.range(of: codeSyntax, options: .regularExpression) != nil }.count * 3 >= rows.count
        guard python || json || braceCode else { return nil }
        return restoresIndentation ? restoringIndentation(rows, advance: advance) : text
    }

    private static func restoringIndentation(_ rows: [OCRTextLine], advance: CGFloat) -> [String] {
        let text = rows.map(\.text)
        guard rows.count >= 5, advance > 0 else { return text }
        let origins = rows.map { $0.boundingBox.minX }
        var clusters: [[CGFloat]] = []
        for x in origins.sorted() {
            if let anchor = clusters.last?.first, x - anchor <= advance * 0.85 {
                clusters[clusters.count - 1].append(x)
            } else {
                clusters.append([x])
            }
        }
        let anchors = clusters.filter { $0.count >= 2 }.compactMap(median)
        let gaps = zip(anchors, anchors.dropFirst()).map { $1 - $0 }
        guard let left = anchors.first, let narrowest = gaps.min() else { return text }
        let spaces = narrowest / advance
        guard let step = [2, 4].min(by: { abs(CGFloat($0) - spaces) < abs(CGFloat($1) - spaces) }),
              abs(CGFloat(step) - spaces) <= CGFloat(step) * 0.25 else { return text }
        let nominalPitch = CGFloat(step) * advance
        // Fit the interval across the observed levels without accumulating the smallest gap's error.
        guard let pitch = median(gaps.map { $0 / max(1, ($0 / nominalPitch).rounded()) }) else { return text }
        func level(_ x: CGFloat) -> Int? {
            let position = ((x - left) / pitch).rounded()
            guard (0...16).contains(position), abs(x - (left + position * pitch)) <= advance * 0.8 else { return nil }
            return Int(position)
        }
        guard anchors.allSatisfy({ level($0) != nil }) else { return text }
        let levels = origins.map(level)
        guard levels.compactMap({ $0 }).count * 5 >= rows.count * 4 else { return text }
        return zip(text, levels).map { row, indent in
            guard let indent, indent > 0, row.first?.isWhitespace == false else { return row }
            return String(repeating: " ", count: indent * step) + row
        }
    }

    private static let pythonDeclaration = #"^\s*(?:(?:async\s+)?(?:def|class)\s+\w+[^:：]*[:：]\s*$|(?:from\s+[\w.]+\s+import|import)\s+[\w.]+)"#
    private static let pythonSyntax = pythonDeclaration
        + #"|^\s*(?:return(?:\s+\S|\s*$)|(?:if|elif|else|for|while|try|except|finally|with)\b[^:：]*[:：]\s*$)"#
    private static let jsonProperty = #"^\s*["“”][^"“”]+["“”]\s*[:：]\s*\S"#
    private static let braceDeclaration = #"^\s*(?:(?:func|function|class|struct|enum)\s+\w+|(?:let|const|var)\s+\w+\s*=)"#

    private static func regularLinePitch(_ pairs: Zip2Sequence<[OCRTextLine], ArraySlice<OCRTextLine>>) -> CGFloat? {
        let pitches = pairs.compactMap { a, b -> CGFloat? in
            let height = max(a.boundingBox.height, b.boundingBox.height)
            let pitch = a.boundingBox.midY - b.boundingBox.midY
            guard height <= min(a.boundingBox.height, b.boundingBox.height) * 1.25,
                  pitch >= height * 0.65, pitch <= height * 1.7 else { return nil }
            return pitch
        }
        guard pitches.count >= 4, let pitch = median(pitches),
              pitches.filter({ abs($0 - pitch) <= pitch * 0.2 }).count >= 4 else { return nil }
        return pitch
    }

    private static func recordRows(_ rows: [OCRTextLine], advance: CGFloat) -> Set<Int> {
        let candidates = rows.indices.filter { isRecord(rows[$0].text) }
        var protected: Set<Int> = []
        var start = 0
        while start < candidates.count {
            var end = start + 1
            let anchor = rows[candidates[start]].boundingBox.minX
            while end < candidates.count,
                  candidates[end] - candidates[end - 1] <= 2,
                  abs(rows[candidates[end]].boundingBox.minX - anchor) <= advance * 4 {
                end += 1
            }
            if end - start >= 3 {
                let first = candidates[start], last = candidates[end - 1]
                protected.formUnion(first...last)
                // Compact labels immediately next to a record run also need a physical break.
                for index in [first - 2, first - 1, last + 1] where rows.indices.contains(index) {
                    let line = rows[index]
                    if line.text.count <= 32, abs(line.boundingBox.minX - anchor) <= advance * 4 {
                        protected.insert(index)
                    }
                }
            }
            start = end
        }
        return protected
    }

    private static func isRecord(_ text: String) -> Bool {
        let fields = text.split(whereSeparator: { "|｜│".contains($0) })
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if fields.count >= 3 { return true }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let hasColumnSpacing = trimmed.contains("\t") || trimmed.contains("  ")
        if hasColumnSpacing,
           trimmed.range(of: #"\S(?:\t+| {2,})\S.*(?:\t+| {2,})\S"#, options: .regularExpression) != nil {
            return true
        }
        guard fields.count == 2 || hasColumnSpacing else { return false }
        return trimmed.range(of: #"^(?:[A-Za-z]{1,4}-?)?[0-9]{1,8}[ ]*(?:[|｜│]|\t| {2,})\s*\S"#,
                          options: .regularExpression) != nil
    }

    private static func isParagraphItem(_ text: String) -> Bool {
        text.range(of: #"^\s*(?:[-*•·]|\d+[.)、]|[一二三四五六七八九十]+[、.])[ \t]+\S"#,
                   options: .regularExpression) != nil
    }

    private static func reflow(_ lines: ArraySlice<OCRTextLine>, advance: CGFloat, protected: Set<Int>) -> String {
        let rows = lines.map(\.text)
        let codeLines = rows.filter { $0.range(of: codeSyntax, options: .regularExpression) != nil }.count
        if codeLines >= 2 && codeLines * 3 >= rows.count { return rows.joined(separator: "\n") }

        let prose = lines.indices.filter { !protected.contains($0) && !isStructured(lines[$0].text) }.map { lines[$0] }
        let left = median(prose.map { $0.boundingBox.minX }) ?? 0
        let rightEdges = prose.filter { abs($0.boundingBox.minX - left) <= advance * 2 }
            .map { $0.boundingBox.maxX }.sorted(by: >)
        // Ignore a lone wide outlier such as a URL before allowing ragged prose wraps.
        let right = rightEdges.count >= 3 && rightEdges[0] - rightEdges[1] > advance * 4
            ? rightEdges[1] : rightEdges.first ?? 0
        let raggedAllowance = min(advance * 5, max(advance * 2, (right - left) * 0.14))
        return reflow(rows) { index in
            let next = lines.startIndex + index
            let a = lines[next - 1].boundingBox
            let b = lines[next].boundingBox
            return protected.contains(next - 1) || protected.contains(next)
                || preservesBreak(rows[index - 1], rows[index]) || rightEdges.count < 2
                || a.height > b.height * 1.25 || right - a.maxX > raggedAllowance
                || abs(b.minX - left) > advance * 1.5
        }
    }

    private static let codeSyntax = [
        #"^\s*(?:[$#]\s|>\s*(?:[=]{2,}|\w+\s*<-))"#,
        #"(?:<-|=>|->|\|>)\s*\S|\w\s*=(?!=)\s*[^\s=]+[,)]"#,
        #"^\s*(?:for|while|if)\s*[(（]|\b\w+[（(]["'“]|\w\([^)]*\)\s*[{;]"#,
        #"\\[\\$\[\]s]|^\s*[{}]\s*$"#
    ].joined(separator: "|")

    private static func median(_ values: [CGFloat]) -> CGFloat? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        return sorted[(sorted.count - 1) / 2]
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func preservesBreak(_ a: String, _ b: String) -> Bool {
        isBlank(a) || isBlank(b) || isStructured(a) || isStructured(b)
    }

    private static func isStructured(_ text: String) -> Bool {
        if text.contains("\t") || text.hasPrefix("http://") || text.hasPrefix("https://") || text.hasPrefix("/") { return true }
        if text.hasPrefix("\t") || text.hasPrefix("  ") { return true }
        return text.range(of: #"^\s*(?:[-*•·]|\d+[.)、]|[一二三四五六七八九十]+[、.])\s*"#, options: .regularExpression) != nil
    }
    private static func endsSentence(_ text: String) -> Bool {
        text.last.map { "。！？.!?：:".contains($0) } ?? false
    }
    private static func joinFragments(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        if ",.;:!?%)]}，。；：！？、）】".contains(first) || "([{（【\\$".contains(last) {
            return a + b
        }
        return join(a, b)
    }
    private static func join(_ a: String, _ b: String) -> String {
        guard let last = a.last else { return b }
        guard let first = b.first else { return a }
        if last.isWhitespace || first.isWhitespace { return a + b }
        func eastAsian(_ c: Character) -> Bool {
            c.unicodeScalars.contains { (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }
        }
        // Do not guess hyphenated word breaks; join CJK directly and insert a space between Latin words.
        return a + (eastAsian(last) || eastAsian(first) ? "" : " ") + b
    }
}

enum OCRRecognitionLanguages {
    static let preferenceKey = "ocr.recognitionLanguage.v1"
    static func supported() -> [String] {
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }
    static func name(_ code: String) -> String {
        let catalog = LanguageCatalog.codes.first { equivalent($0, code) }
        return catalog.map(LanguageCatalog.name) ?? L10n.locale.localizedString(forIdentifier: code) ?? code
    }
    static func equivalent(_ a: String, _ b: String) -> Bool {
        let lhs = Locale.Language(identifier: a), rhs = Locale.Language(identifier: b)
        return lhs.languageCode == rhs.languageCode && lhs.script == rhs.script
    }
    static func ordered(_ supported: [String], common: [String]) -> (common: [String], other: [String]) {
        var preferred: [String] = []
        for code in common {
            if let match = supported.first(where: { equivalent($0, code) }), !preferred.contains(match) { preferred.append(match) }
        }
        return (preferred, supported.filter { !preferred.contains($0) })
    }
}
