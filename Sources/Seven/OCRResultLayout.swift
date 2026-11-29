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
            return Self.columns(lines, advance: advance).map { column in
                let physicalRows = Self.physicalRows(column, advance: advance)
                return Self.blocks(physicalRows).map { Self.reflow($0, advance: advance) }.joined(separator: "\n")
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

    private static func blocks(_ rows: [OCRTextLine]) -> [[OCRTextLine]] {
        guard let first = rows.first else { return [] }
        let pairs = zip(rows, rows.dropFirst())
        let gaps = pairs.compactMap { a, b -> CGFloat? in
            let height = max(a.boundingBox.height, b.boundingBox.height)
            let gap = a.boundingBox.minY - b.boundingBox.maxY
            return gap >= 0 && gap <= height * 0.8 ? gap : nil
        }
        let typicalGap = median(gaps) ?? 0
        var blocks = [[first]]
        for (a, b) in pairs {
            let height = max(a.boundingBox.height, b.boundingBox.height)
            let gap = a.boundingBox.minY - b.boundingBox.maxY
            if b.boundingBox.midY >= a.boundingBox.midY || gap > max(height * 0.8, typicalGap * 1.8)
                || height > min(a.boundingBox.height, b.boundingBox.height) * 1.4 {
                blocks.append([b])
            } else {
                blocks[blocks.count - 1].append(b)
            }
        }
        return blocks
    }

    private static func reflow(_ lines: [OCRTextLine], advance: CGFloat) -> String {
        let rows = lines.map(\.text)
        let codeLines = rows.filter { $0.range(of: codeSyntax, options: .regularExpression) != nil }.count
        if codeLines >= 2 && codeLines * 3 >= rows.count { return rows.joined(separator: "\n") }

        let prose = lines.filter { !isStructured($0.text) }
        let left = median(prose.map { $0.boundingBox.minX }) ?? 0
        let rightEdges = prose.filter { abs($0.boundingBox.minX - left) <= advance * 2 }
            .map { $0.boundingBox.maxX }.sorted(by: >)
        // Ignore a lone wide outlier such as a URL before allowing ragged prose wraps.
        let right = rightEdges.count >= 3 && rightEdges[0] - rightEdges[1] > advance * 4
            ? rightEdges[1] : rightEdges.first ?? 0
        let raggedAllowance = min(advance * 5, max(advance * 2, (right - left) * 0.14))
        return reflow(rows) { index in
            let a = lines[index - 1].boundingBox
            let b = lines[index].boundingBox
            return preservesBreak(rows[index - 1], rows[index]) || rightEdges.count < 2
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
