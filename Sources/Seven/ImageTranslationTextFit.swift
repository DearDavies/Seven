import CoreGraphics
import CoreText
import Foundation

/// Shapes and measures the entire translation before the renderer erases any source pixels.
struct ImageTranslationTextFit {
    private struct Row {
        let line: CTLine
        let baseline: CGPoint
        let range: Range<Int>
        let ink: CGRect
    }

    private let rows: [Row]
    private let text: String

    func draw(in context: CGContext, selected: Range<Int>? = nil, highlight: CGColor? = nil) {
        context.textMatrix = .identity
        if let selected, let highlight {
            context.setFillColor(highlight)
            for row in rows {
                let start = max(selected.lowerBound, row.range.lowerBound)
                let end = min(selected.upperBound, row.range.upperBound)
                guard start < end else { continue }
                let left = CTLineGetOffsetForStringIndex(row.line, start, nil)
                let right = CTLineGetOffsetForStringIndex(row.line, end, nil)
                context.fill(CGRect(x: row.baseline.x + min(left, right), y: row.ink.minY - 1,
                                    width: abs(right - left), height: row.ink.height + 2))
            }
        }
        for row in rows {
            context.textPosition = row.baseline
            CTLineDraw(row.line, context)
        }
    }

    func hit(_ point: CGPoint, nearest: Bool) -> (index: Int, distance: CGFloat)? {
        guard let row = rows.min(by: { distance(point, from: $0.ink) < distance(point, from: $1.ink) }) else { return nil }
        let separation = distance(point, from: row.ink)
        guard nearest || separation <= 4 else { return nil }
        let position = CGPoint(x: point.x - row.baseline.x, y: 0)
        let resolved = CTLineGetStringIndexForPosition(row.line, position)
        let fallback = point.x < row.ink.midX ? row.range.lowerBound : row.range.upperBound
        let index = resolved == kCFNotFound ? fallback : min(row.range.upperBound, max(row.range.lowerBound, resolved))
        return (index, separation)
    }

    private func distance(_ point: CGPoint, from rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    var length: Int { text.utf16.count }

    func selectedText(_ range: Range<Int>) -> String {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= length else { return "" }
        let value = text as NSString
        return value.substring(with: value.rangeOfComposedCharacterSequences(for: NSRange(location: range.lowerBound, length: range.count)))
    }

    static func fit(_ text: String, in box: CGRect, sourceLineHeight: CGFloat, color: CGColor,
                    sourceLineGap: CGFloat? = nil, allowsShrinking: Bool = true, centered: Bool = false) -> Self? {
        let inset = min(1, box.width * 0.025)
        let area = box.insetBy(dx: inset, dy: min(0.5, box.height * 0.03))
        guard !area.isEmpty, !text.isEmpty else { return nil }
        let maximum = min(186, max(4, sourceLineHeight * 0.92))
        let minimum = min(maximum, min(8, max(4, maximum * 0.3)))
        let length = text.utf16.count

        func measure(_ size: CGFloat, sourceGap: CGFloat? = nil) -> Self? {
            let font = CTFontCreateUIFontForLanguage(.system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attributed = NSAttributedString(string: text, attributes: [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): color
            ])
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            return layout(typesetter, text: text, length: length, area: area, size: size, sourceGap: sourceGap, centered: centered)
        }

        if let sourceLineGap, let originalRhythm = measure(maximum, sourceGap: sourceLineGap) { return originalRhythm }
        if let fullSize = measure(maximum) { return fullSize }
        guard allowsShrinking, var best = measure(minimum) else { return nil }
        var low = minimum
        var high = maximum
        while high - low > 0.2 {
            let candidate = (low + high) / 2
            if let fit = measure(candidate) {
                low = candidate
                best = fit
            } else {
                high = candidate
            }
        }
        return best
    }

    private static func layout(_ typesetter: CTTypesetter, text: String, length: Int, area: CGRect, size: CGFloat,
                               sourceGap: CGFloat?, centered: Bool) -> Self? {
        var start = 0
        var rows: [Row] = []
        var bottom: CGFloat = 0
        repeat {
            let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(area.width))
            let fittedCount = count > 0 ? count : CTTypesetterSuggestClusterBreak(typesetter, start, Double(area.width))
            guard fittedCount > 0, fittedCount <= length - start else { return nil }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: fittedCount))
            let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let visible = !glyphs.isEmpty && !glyphs.isNull
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil) - CTLineGetTrailingWhitespaceWidth(line))
            let left = visible ? min(0, glyphs.minX) : 0
            let right = visible ? glyphs.maxX : advance
            let top = visible ? glyphs.maxY : ascent
            let low = visible ? glyphs.minY : -descent
            guard right - left <= area.width else { return nil }
            let baseline = rows.isEmpty ? -top : bottom - max(sourceGap ?? 0, size * 0.14, 0.45) - top
            bottom = baseline + low
            guard -bottom <= area.height else { return nil }
            let width = right - left
            let x = centered ? area.midX - width / 2 : area.minX
            rows.append(Row(line: line, baseline: CGPoint(x: x - left, y: baseline),
                            range: start..<start + fittedCount,
                            ink: CGRect(x: x, y: bottom, width: max(1, width), height: max(1, top - low))))
            start += fittedCount
        } while start < length

        let offset = area.minY + (area.height - bottom) / 2
        return Self(rows: rows.map {
            Row(line: $0.line, baseline: CGPoint(x: $0.baseline.x, y: $0.baseline.y + offset),
                range: $0.range, ink: $0.ink.offsetBy(dx: 0, dy: offset))
        }, text: text)
    }
}
