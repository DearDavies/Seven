import CoreGraphics
import Foundation

struct ScreenshotRedactionFragment: Codable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case tokenStart, tokenContinuation, emailStart, emailContinuation
        case assignmentLabel(hasSeparator: Bool), assignmentValue(hasSeparator: Bool)
    }

    let kind: Kind
    let value: String
    let box: CGRect
    let line: CGRect

    // Fold only known prefixes with a defined shape. Standalone value-like lines supply no label on their own.
    private static let tokenStart = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])((?:gh[pousr]_|AKIA|ASIA|AIza)[\p{L}\p{Nd}_.-]{0,1024})\h*$"#)
    private static let tokenContinuation = try? NSRegularExpression(
        pattern: #"^\h*([\p{L}\p{Nd}_.-]{8,1024})["'”’]?,?\h*$"#)
    private static let fixedToken = try? NSRegularExpression(
        pattern: #"^(?:gh[pousr]_[A-Za-z0-9АВЕКМНОРСТУХІЈЅаеорсухіјѕ]{36}|(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{35})$"#)

    private static let emailStart = try? NSRegularExpression(
        pattern: #"(?i)"# + ScreenshotRedactionRules.emailField + #"\s*[:=]\s*["'“‘]?("#
            + ScreenshotRedactionRules.emailAtom + #"(?:\h*\.\h*"# + ScreenshotRedactionRules.emailAtom
            + #")*\h*[.@])\h*$"#)
    private static let emailContinuation = try? NSRegularExpression(
        pattern: #"(?i)^\h*["'“‘]?([A-Z0-9.!#$%&'*+/=?^_{}|~@-]+\.[A-Z]{2,63})(?![A-Z0-9_-])"#)
    private static let assignmentLabel = try? NSRegularExpression(
        pattern: #"^\h*["'“‘]?("# + ScreenshotRedactionRules.credentialField + #")\h*([:=]?)\h*$"#)
    private static let assignmentValue = try? NSRegularExpression(
        pattern: #"^\h*([:=]?)\h*["'“‘]?("# + ScreenshotRedactionRules.credentialValue + #")["'”’]?,?\h*$"#)

    static func ranges(in text: String) -> [(Kind, Range<String.Index>)] {
        let range = NSRange(text.startIndex..., in: text)
        var fragments: [(Kind, Range<String.Index>)] = []
        for (regex, kind) in [(tokenStart, Kind.tokenStart), (tokenContinuation, .tokenContinuation),
                              (emailStart, .emailStart), (emailContinuation, .emailContinuation)] {
            guard let match = regex?.firstMatch(in: text, range: range),
                  let part = Range(match.range(at: 1), in: text) else { continue }
            if kind == .tokenContinuation, !ScreenshotRedactionRules.isLabeledCredential(text[part]) { continue }
            fragments.append((kind, part))
        }
        if let match = assignmentLabel?.firstMatch(in: text, range: range),
           let label = Range(match.range(at: 1), in: text) {
            fragments.append((.assignmentLabel(hasSeparator: match.range(at: 2).length > 0), label))
        }
        if let match = assignmentValue?.firstMatch(in: text, range: range),
           let value = Range(match.range(at: 2), in: text), ScreenshotRedactionRules.isLabeledCredential(text[value]) {
            fragments.append((.assignmentValue(hasSeparator: match.range(at: 1).length > 0), value))
        }
        return fragments
    }

    static func joinedBoxes(_ fragments: [Self], lines: [CGRect]) throws -> [CGRect] {
        let tokenTails = fragments.filter { $0.kind == .tokenContinuation }.sorted { $0.line.midY > $1.line.midY }
        let emailTails = fragments.filter { $0.kind == .emailContinuation }
        let assignmentValues = fragments.filter { if case .assignmentValue = $0.kind { return true }; return false }
        var boxes: [CGRect] = []
        for fragment in fragments {
            try Task.checkCancellation()
            switch fragment.kind {
            case .tokenStart:
                boxes.append(contentsOf: wrappedTokenBoxes(start: fragment, tails: tokenTails, lines: lines))
            case .emailStart:
                let tail = nearestOnLine(to: fragment, in: emailTails, lines: lines, maxGapInHeights: 3) {
                    let address = (fragment.value + $0.value).filter { !$0.isWhitespace }
                    return ScreenshotRedactionRules.isCompleteEmail(address)
                }
                if let tail { boxes.append(fragment.box); boxes.append(tail.box) }
            case .assignmentLabel(let labelHasSeparator):
                let value = nearestOnLine(to: fragment, in: assignmentValues, lines: lines, maxGapInHeights: 24) {
                    guard case .assignmentValue(let valueHasSeparator) = $0.kind else { return false }
                    return labelHasSeparator || valueHasSeparator
                }
                if let value { boxes.append(value.box) }
            case .tokenContinuation, .emailContinuation, .assignmentValue:
                break
            }
        }
        return boxes
    }

    private static func nearestOnLine(to head: Self, in candidates: [Self], lines: [CGRect],
                                      maxGapInHeights: CGFloat, matching fits: (Self) -> Bool) -> Self? {
        candidates.filter { tail in
            let height = max(head.line.height, tail.line.height)
            let gap = tail.box.minX - head.box.maxX
            guard abs(head.line.midY - tail.line.midY) <= height * 0.45,
                  gap >= -height * 0.25, gap <= height * maxGapInHeights, fits(tail) else { return false }
            return !lines.contains {
                abs($0.midY - head.line.midY) <= height * 0.45
                    && $0.minX > head.box.maxX && $0.maxX < tail.box.minX
            }
        }.min { $0.box.minX < $1.box.minX }
    }

    private static func wrappedTokenBoxes(start: Self, tails: [Self], lines: [CGRect]) -> [CGRect] {
        let appTokenStart = start.value.dropFirst(4)
        let appID = appTokenStart.prefix { $0.isASCII && $0.isNumber }
        let possibleAppToken = start.value.hasPrefix("ghs_") && !appID.isEmpty
            && (appID.count == appTokenStart.count || appTokenStart.dropFirst(appID.count).first == "_")
        guard !matchesEntire(start.value, pattern: fixedToken),
              !matchesEntire(start.value, pattern: ScreenshotRedactionRules.githubAppToken) else { return [] }
        var value = start.value
        var chain = [start]
        var matched: [CGRect] = []
        for _ in 0..<7 {
            guard let last = chain.last,
                  let next = nextTokenRow(after: last, start: start, tails: tails, lines: lines, first: chain.count == 1) else { break }
            value += next.value
            if value.count > (possibleAppToken ? 6_800 : 40) { break }
            chain.append(next)
            if matchesEntire(value, pattern: fixedToken) { return chain.map(\.box) }
            if possibleAppToken, matchesEntire(value, pattern: ScreenshotRedactionRules.githubAppToken) {
                matched = chain.map(\.box)
                // Extend a complete variable-length token only when consecutive rows reach the same right edge.
                if abs(next.box.maxX - last.box.maxX) > max(last.box.height, next.box.height) * 2 { break }
            }
        }
        return matched
    }

    private static func nextTokenRow(after previous: Self, start: Self, tails: [Self],
                                     lines: [CGRect], first: Bool) -> Self? {
        tails.first { candidate in
            let height = max(previous.line.height, candidate.line.height)
            let vertical = previous.line.midY - candidate.line.midY
            guard height > 0, vertical >= height * 0.6, vertical <= height * 3.5 else { return false }
            let minimumX = (first ? start.line.minX : previous.line.minX) - height * 2
            let maximumX = (first ? start.box.minX : previous.line.minX) + height * 2
            guard (minimumX...maximumX).contains(candidate.line.minX) else { return false }
            let left = min(previous.line.minX, candidate.line.minX)
            let right = max(previous.line.maxX, candidate.line.maxX)
            return !lines.contains {
                $0.midY < previous.line.midY - height * 0.45
                    && $0.midY > candidate.line.midY + height * 0.45
                    && $0.minX < right && $0.maxX > left
            }
        }
    }

    private static func matchesEntire(_ value: String, pattern: NSRegularExpression?) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return pattern?.firstMatch(in: value, range: range)?.range == range
    }
}
