import Foundation
import NaturalLanguage

enum ImageTranslationTextPolicy {
    private static let literal = #"(?:https?://[^\s<>，。]+|(?<![\w@])[@][A-Za-z0-9_]{1,32}\b|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|(?<![\w.])(?:[A-Za-z0-9-]+\.)+(?:[a-z]{2,}|[0-9]{1,5})\b|\b\d{1,3}:\d{2}(?::\d{2})?\b|\bAI\b)"#
    private static let accountRow = #"^(?:(?:[A-Z][A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]+)?|[\p{Han}]{1,12})(?:\s+(?:[A-Z][A-Za-z0-9_-]*|[\p{Han}]{1,12})){0,4}\s*)?@[A-Za-z0-9_]{1,32}(?:\s*[·•‧∙⋅|]\s*)?\s*$"#
    private static let control = #"^(?:[Cc]{2}|\d+(?:[.,]\d+)?[KMBT]|\d{1,3}:\d{2}(?::\d{2})?(?:\s*/\s*\d{1,3}:\d{2}(?::\d{2})?)?(?:\s*[A-Za-z])?)$"#
    private static let iconAndCount = #"^[ilIıƖ|│┃╎\s]{1,9}\s+\d+(?:[.,]\d+)?[KkMmBbTt]$"#

    static func relativeTimeRange(in text: String) -> Range<String.Index>? {
        guard let range = text.range(of: #"\d+\s*(?:sec(?:ond)?s?|min(?:ute)?s?|hr?s?|hours?|days?|[smhdw])\.?\s*(?:ago)?\s*$"#,
                                     options: [.regularExpression, .caseInsensitive]),
              text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                .range(of: accountRow, options: .regularExpression) != nil else { return nil }
        return range
    }

    static func preservesWholeBlock(_ text: String) -> Bool {
        if text.range(of: accountRow, options: .regularExpression) != nil ||
            text.range(of: control, options: .regularExpression) != nil ||
            text.range(of: iconAndCount, options: .regularExpression) != nil || isSourceCode(text) { return true }
        return !prepare(text).hasTranslatableText
    }

    private static let sourceCode = [
        #"^\s*(?:const\s+\w+|(?:var|let)\s+\w+\s*=)"#,
        #"^\s*(?:[A-Za-z_]\w*\s*\(\s*)?[A-Za-z_]\w*\.[A-Za-z_]\w*\s*(?:\([^)]*(?:\)\s*;?|$)\s*$|;\s*$)"#,
        #"^\s*[A-Za-z_]\w*\s*(?:=\s*$|\(\s*[{])"#
    ].joined(separator: "|")

    static func isSourceCode(_ text: String) -> Bool {
        text.range(of: sourceCode, options: .regularExpression) != nil
    }

    static func isIsolatedProperName(_ text: String) -> Bool {
        guard text.range(of: #"^[A-Z][a-z]{1,23}$"#, options: .regularExpression) != nil else { return false }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        let tag = tagger.tag(at: text.startIndex, unit: .word, scheme: .nameType).0
        return tag == .personalName || tag == .placeName
    }

    static func isPlayerTimecode(_ text: String) -> Bool {
        text.range(of: #"^\d{1,3}:\d{2}(?::\d{2})?\s*/\s*\d{1,3}:\d{2}(?::\d{2})?\b"#,
                   options: .regularExpression) != nil
    }

    static func isShortPlayerGlyph(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z]{1,2}$"#, options: .regularExpression) != nil
    }

    static func prepare(_ text: String) -> ProtectedText {
        var fragments: [ProtectedText.Fragment] = []
        var tail = text.startIndex
        while tail < text.endIndex, let range = text.range(of: literal, options: .regularExpression, range: tail..<text.endIndex) {
            if range.lowerBound > tail { fragments.append(.prose(String(text[tail..<range.lowerBound]))) }
            fragments.append(.literal(String(text[range])))
            tail = range.upperBound
        }
        if tail < text.endIndex { fragments.append(.prose(String(text[tail...]))) }
        return ProtectedText(fragments: fragments)
    }

    struct ProtectedText {
        enum Fragment {
            case prose(String), literal(String)
        }
        let fragments: [Fragment]
        var hasTranslatableText: Bool {
            fragments.contains { if case .prose(let value) = $0 { return value.unicodeScalars.contains(where: CharacterSet.letters.contains) }; return false }
        }
        var masked: String {
            fragments.enumerated().map { index, fragment in
                switch fragment { case .prose(let text): return text; case .literal: return "[[SEVEN_\(index)]]" }
            }.joined()
        }
        func restore(_ text: String) -> String? {
            var text = text
            var hasLiterals = false
            var prose = text
            for (index, fragment) in fragments.enumerated() {
                guard case .literal(let value) = fragment else { continue }
                hasLiterals = true
                let token = "[[SEVEN_\(index)]]"
                guard text.components(separatedBy: token).count == 2 else { return nil }
                prose = prose.replacingOccurrences(of: token, with: "")
                text = text.replacingOccurrences(of: token, with: value)
            }
            if hasLiterals && (!prose.unicodeScalars.contains(where: CharacterSet.letters.contains)
                || prose.range(of: #"\[\[\s*SEVEN"#, options: [.regularExpression, .caseInsensitive]) != nil) { return nil }
            return text
        }
        var piecesToTranslate: [String] {
            fragments.compactMap {
                guard case .prose(let value) = $0, value.unicodeScalars.contains(where: CharacterSet.letters.contains) else { return nil }
                return value.trimmingCharacters(in: .whitespaces)
            }
        }
        func reassemble(_ translations: [String]) throws -> String {
            guard translations.count == piecesToTranslate.count else { throw TranslationError.malformed }
            var next = translations.makeIterator()
            return try fragments.map {
                switch $0 {
                case .literal(let value): return value
                case .prose(let value):
                    guard value.unicodeScalars.contains(where: CharacterSet.letters.contains) else { return value }
                    guard let rendered = next.next()?.trimmingCharacters(in: .whitespacesAndNewlines), !rendered.isEmpty else {
                        throw TranslationError.empty
                    }
                    let before = value.prefix(while: { $0.isWhitespace })
                    let after = value.reversed().prefix(while: { $0.isWhitespace }).reversed()
                    return String(before) + rendered + String(after)
                }
            }.joined()
        }
    }
}
