import Foundation
import XCTest

/// Colors, font sizes and animation durations come from DesignSystem and the Theme* files.
/// Anywhere else a literal value must be a listed exception with a reason, so new interface code
/// composes from the shared tokens instead of inventing its own values.
/// Any literal assigned to a `*Duration` name counts as an animation duration; name other intervals differently
/// (for example `*Timeout`) or use `Duration` values.
final class DesignTokenLintTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Hit: Hashable, CustomStringConvertible {
        let rule: String
        let file: String
        let line: Int
        let declaration: String
        var description: String { "\(file):\(line) [\(rule)] in \(declaration)" }
    }

    struct Exception: Hashable {
        let rule: String
        let file: String
        let declaration: String
        let reason: String
    }

    /// An exception covers one rule in one `Type.member` declaration of one file; a new use elsewhere fails.
    static let exceptions: [Exception] = [
        // Pixel content, not interface styling.
        Exception(rule: "color", file: "Sources/Seven/ImageTranslationRenderer.swift", declaration: "ImageTranslationRenderer.RGB.color",
                  reason: "Colors sampled from the source image pixels"),
        Exception(rule: "color", file: "Sources/Seven/ImageTranslationRenderer.swift", declaration: "ImageTranslationRenderer.Background.textColor",
                  reason: "Text color derived from sampled source pixels"),
        Exception(rule: "color", file: "Sources/Seven/OCRAIServiceVerification.swift", declaration: "OCRAIServiceVerification.fixture",
                  reason: "Black-on-white pixels of the built-in OK test image"),
        // Interface colors that predate this lint.
        Exception(rule: "color", file: "Sources/Seven/SettingsView.swift", declaration: "SettingsSection.serviceIconTint",
                  reason: "Identification color of the settings sidebar group"),
        Exception(rule: "color", file: "Sources/Seven/SettingsView.swift", declaration: "SettingsSection.sidebarIcon",
                  reason: "Identification colors of the settings sidebar groups"),
        Exception(rule: "color", file: "Sources/Seven/SettingsSidebarIcon.swift", declaration: "SettingsSidebarIcon.body",
                  reason: "Neutral gray plate of untinted sidebar icons"),
        Exception(rule: "color", file: "Sources/Seven/ScreenshotEditorWindowController.swift",
                  declaration: "ScreenshotEditorCanvas.setImageTranslationScanning",
                  reason: "Scan veil gray, accent fallback and white scan-line fallback; not yet moved into DesignSystem"),
        // Self-contained SceneKit motion of the onboarding mascot.
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "ShibaPortrait.tilt",
                  reason: "SceneKit idle tilt sequence"),
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "ShibaPortrait.stopIdleTilt",
                  reason: "SceneKit settle action"),
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "ShibaPortrait.blink",
                  reason: "SceneKit blink sequence"),
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "ShibaPortrait.nod",
                  reason: "SceneKit nod sequence")
    ]

    // MARK: - Tests

    func testDesignValuesComeFromTokensOrListedExceptions() throws {
        let hits = try Self.repositoryHits()
        let unlisted = hits.filter { hit in !Self.exceptions.contains { $0.covers(hit) } }
        XCTAssertTrue(unlisted.isEmpty, """
            Use DesignSystem / Theme tokens, or ask the user before adding an exception:
            \(unlisted.map(\.description).joined(separator: "\n"))
            """)
    }

    func testEveryExceptionStillMatchesAndIsUnique() throws {
        let hits = try Self.repositoryHits()
        for exception in Self.exceptions {
            XCTAssertFalse(exception.reason.trimmingCharacters(in: .whitespaces).isEmpty, "\(exception) needs a reason")
            XCTAssertTrue(hits.contains { exception.covers($0) }, "Stale exception, remove it: \(exception)")
        }
        let keys = Self.exceptions.map { "\($0.rule)|\($0.file)|\($0.declaration)" }
        XCTAssertEqual(Set(keys).count, keys.count, "Duplicate exceptions")
    }

    func testScannerFindsLiteralsAndIgnoresTokensCommentsAndStrings() {
        let sample = """
        struct Sample {
            let tint = NSColor(
                calibratedRed: 0.1, green: 0, blue: 0, alpha: 1)
            let label = "Color(red: 1, green: 1, blue: 1)" // Color(white: 1)
            func draw(_ context: CGContext, token: Token) {
                context.setFillColor(gray: 1, alpha: 1)
                let swatch = Color(.sRGB, red: 1, green: 0, blue: 0)
                let wide = Color(.displayP3, red: 0.25, green: 0, blue: 0)
                let themed = Color(red: tokens[0].r, green: tokens[ 0 ].g, blue: tokens[
                    2 * offsets[1]].b)
                let picked = Color(red: [0.2, 0.4][variant], green: token.g, blue: token.b)
                let optional = Color(red: tokens?[0].r ?? fallback.r, green: tokens![1].g, blue: fallback.b)
                let ternary = Color(red: dark ? [0.3][i] : fallback.r, green: fallback.g, blue: fallback.b)
                let font = NSFont.systemFont(ofSize: 13)
                let named = NSFont(name: "Helvetica", size: 13)
                let menu = NSFont.menuFont(ofSize: 0)
                let body = Font.system(size: Design.Font.body)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.duration = 0.25
                }
                CATransaction.setAnimationDuration(0.25)
                withAnimation(.easeInOut(duration: Design.Motion.fast)) {}
                let wait: Duration = .milliseconds(200)
                let rotationDuration: TimeInterval = 0.25
            }
            static let fadeDuration = 0.2
        }
        enum Other {
            struct Sample {
        #if DEBUG
        #endif
        \t\tfunc draw() { let pause = 1; SCNAction.wait(duration: 0.2) }
            }
        }
        extension Other.Sample {
            func nod() { CATransaction.setAnimationDuration(0.3) }
        }
        """
        let hits = Self.hits(in: sample, file: "Sample.swift")
        XCTAssertEqual(hits.map(\.rule), ["color", "color", "color", "color", "color", "font-size", "font-size",
                                          "duration", "duration", "duration", "duration", "duration", "duration"])
        XCTAssertEqual(hits.map(\.line), [2, 7, 8, 11, 13, 14, 15, 20, 22, 25, 27, 33, 37])
        XCTAssertEqual(hits.map(\.declaration), [
            "Sample.tint", "Sample.draw", "Sample.draw", "Sample.draw", "Sample.draw", "Sample.draw", "Sample.draw",
            "Sample.draw", "Sample.draw", "Sample.draw", "Sample.fadeDuration", "Other.Sample.draw", "Other.Sample.nod"
        ])
    }

    // MARK: - Scanner

    private enum ValueCheck { case literalArgument, positiveNumber(group: Int) }

    private static let number = #"([0-9]+(?:\.[0-9]+)?|\.[0-9]+)"#
    private static let rules: [(id: String, pattern: NSRegularExpression, check: ValueCheck)] = {
        func regex(_ pattern: String) -> NSRegularExpression {
            (try? NSRegularExpression(pattern: pattern)) ?? NSRegularExpression()
        }
        let fontCalls = #"(?:systemFont|boldSystemFont|monospacedSystemFont|monospacedDigitSystemFont|menuFont|labelFont|messageFont|titleBarFont|toolTipsFont|userFont|userFixedPitchFont)"#
        return [
            ("color", regex(#"\b(?:NSColor|CGColor|Color)\s*\(\s*(?:\.(?:sRGB|sRGBLinear|displayP3)\s*,\s*)?(?:calibrated|srgb|device|displayP3|generic)?(?:[Rr]ed|[Ww]hite|[Gg]ray|[Hh]ue)\s*:"#), .literalArgument),
            ("font-size", regex(#"\b"# + fontCalls + #"\s*\(\s*ofSize\s*:\s*"# + number), .positiveNumber(group: 1)),
            ("font-size", regex(#"(?:\bNSFont\s*\(\s*name\s*:|\.(?:system|custom)\s*\()[^)]*?\bsize\s*:\s*"# + number), .positiveNumber(group: 1)),
            ("duration", regex(#"\b(?:duration|withDuration|response|[A-Za-z_]\w*Duration)\s*(?::\s*(?:TimeInterval|Double|CGFloat|CFTimeInterval)\s*)?[:=]\s*"# + number), .positiveNumber(group: 1)),
            ("duration", regex(#"\bsetAnimationDuration\s*\(\s*"# + number), .positiveNumber(group: 1))
        ]
    }()

    private static let declaration = (try? NSRegularExpression(
        pattern: #"\b(?:func|var|let|init|subscript|struct|class|enum|extension|actor)\b\s*([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)?"#
    )) ?? NSRegularExpression()
    private static let numericLiteral = (try? NSRegularExpression(pattern: #"(?<![\w.])[0-9]"#)) ?? NSRegularExpression()

    static func hits(in source: String, file: String) -> [Hit] {
        let code = SwiftSourceLayers(source: source).code
        let text = code as NSString
        let lines = code.components(separatedBy: "\n")
        var found: [Hit] = []
        for rule in rules {
            for match in rule.pattern.matches(in: code, range: NSRange(location: 0, length: text.length)) {
                switch rule.check {
                case let .positiveNumber(group):
                    guard (Double(text.substring(with: match.range(at: group))) ?? 0) > 0 else { continue }
                case .literalArgument:
                    let arguments = removingSubscripts(argumentsRemaining(in: text, from: NSMaxRange(match.range)))
                    guard numericLiteral.firstMatch(in: arguments, range: NSRange(location: 0, length: (arguments as NSString).length)) != nil
                    else { continue }
                }
                let line = text.substring(to: match.range.location).components(separatedBy: "\n").count
                let column = match.range.location - (text.substring(to: match.range.location) as NSString)
                    .range(of: "\n", options: .backwards).upperBound
                found.append(Hit(rule: rule.id, file: file, line: line,
                                 declaration: enclosingDeclaration(lines: lines, line: line, column: column)))
            }
        }
        return found.sorted { ($0.line, $0.rule) < ($1.line, $1.rule) }
    }

    /// Text from `start` up to the parenthesis that closes the call the match is inside.
    private static func argumentsRemaining(in text: NSString, from start: Int) -> String {
        var depth = 1
        var index = start
        while index < text.length {
            switch text.character(at: index) {
            case 0x28: depth += 1
            case 0x29:
                depth -= 1
                if depth == 0 { return text.substring(with: NSRange(location: start, length: index - start)) }
            default: break
            }
            index += 1
        }
        return text.substring(from: start)
    }

    /// Drops subscript indexes, nested ones included, since they are not color values. A `[` right after an
    /// identifier, `)` or `]` (spaces and line breaks allowed between) opens a subscript; any other `[` opens an
    /// array literal, whose elements stay.
    static func removingSubscripts(_ arguments: String) -> String {
        var kept: [Character] = []
        var depth = 0
        for character in arguments {
            if depth > 0 {
                if character == "[" { depth += 1 } else if character == "]" { depth -= 1 }
                continue
            }
            if character == "[", opensSubscript(after: kept) {
                depth = 1
                continue
            }
            kept.append(character)
        }
        return String(kept)
    }

    /// `?` or `!` written right after a receiver (`tokens?[0]`, `tokens![0]`) is optional chaining or a force
    /// unwrap; with a space before it, `?` is a ternary operator and the bracket that follows is an array literal.
    private static func opensSubscript(after kept: [Character]) -> Bool {
        func isReceiverEnd(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "_" || character == ")" || character == "]"
        }
        guard let index = kept.lastIndex(where: { !$0.isWhitespace }) else { return false }
        let previous = kept[index]
        if previous == "?" || previous == "!" {
            return index > 0 && isReceiverEnd(kept[index - 1])
        }
        return isReceiverEnd(previous)
    }

    /// `Outer.Type.member`: the innermost enclosing function, initializer or subscript, or outside one the property
    /// that holds the hit, qualified by every enclosing type. Scopes are found by walking up to lines
    /// indented less than the last one (a tab counts as four spaces; compiler directives are skipped).
    private static func enclosingDeclaration(lines: [String], line: Int, column: Int) -> String {
        func indent(_ text: String) -> Int {
            text.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        }
        func declarations(in text: String, before limit: Int = .max) -> [(keyword: String, name: String)] {
            let nsText = text as NSString
            return declaration.matches(in: text, range: NSRange(location: 0, length: nsText.length))
                .filter { $0.range.location < limit }
                .map { match in
                    let keyword = nsText.substring(with: match.range).split(separator: " ").first.map(String.init) ?? ""
                    let group = match.range(at: 1)
                    return (keyword, group.location == NSNotFound ? keyword : nsText.substring(with: group))
                }
        }
        let scopes: Set<String> = ["func", "init", "subscript"]
        let types: Set<String> = ["struct", "class", "enum", "extension", "actor"]
        let own = declarations(in: lines[line - 1], before: column)
        var member = own.last { scopes.contains($0.keyword) }?.name ?? own.last?.name
        var memberIsScope = own.contains { scopes.contains($0.keyword) }
        var limit = indent(lines[line - 1])
        var path: [String] = []
        for index in stride(from: line - 2, through: 0, by: -1) {
            let text = lines[index]
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), indent(text) < limit else { continue }
            limit = indent(text)
            guard let found = declarations(in: text).first else { continue }
            if types.contains(found.keyword) {
                path.insert(found.name, at: 0)
                continue
            }
            guard path.isEmpty, !memberIsScope else { continue }
            member = found.name
            memberIsScope = scopes.contains(found.keyword)
        }
        let qualified = (path + [member].compactMap { $0 }).joined(separator: ".")
        return qualified.isEmpty ? "<file>" : qualified
    }

    private static func repositoryHits() throws -> [Hit] {
        let sources = root.appendingPathComponent("Sources/Seven", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") && $0 != "DesignSystem.swift" && !$0.hasPrefix("Theme") }
            .sorted()
        return try names.flatMap { name in
            hits(in: try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8),
                 file: "Sources/Seven/\(name)")
        }
    }
}

private extension DesignTokenLintTests.Exception {
    func covers(_ hit: DesignTokenLintTests.Hit) -> Bool {
        hit.rule == rule && hit.file == file && hit.declaration == declaration
    }
}
