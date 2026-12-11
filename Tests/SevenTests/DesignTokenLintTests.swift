import Foundation
import XCTest

/// Colors, font sizes and animation durations come from DesignSystem and the Theme* files.
/// Anywhere else a literal value must be a listed exception with a reason, so new interface code
/// composes from the shared tokens instead of inventing its own values.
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

    /// An exception covers one rule in one named declaration of one file; a new use elsewhere fails.
    static let exceptions: [Exception] = [
        // Pixel content, not interface styling.
        Exception(rule: "color", file: "Sources/Seven/ImageTranslationRenderer.swift", declaration: "color",
                  reason: "Colors sampled from the source image pixels"),
        Exception(rule: "color", file: "Sources/Seven/ImageTranslationRenderer.swift", declaration: "textColor",
                  reason: "Text color derived from sampled source pixels"),
        Exception(rule: "color", file: "Sources/Seven/OCRAIServiceVerification.swift", declaration: "fixture",
                  reason: "Black-on-white pixels of the built-in OK test image"),
        // Interface colors that predate this lint.
        Exception(rule: "color", file: "Sources/Seven/SettingsView.swift", declaration: "serviceIconTint",
                  reason: "Identification color of the settings sidebar group"),
        Exception(rule: "color", file: "Sources/Seven/SettingsView.swift", declaration: "sidebarIcon",
                  reason: "Identification colors of the settings sidebar groups"),
        Exception(rule: "color", file: "Sources/Seven/SettingsSidebarIcon.swift", declaration: "body",
                  reason: "Neutral gray plate of untinted sidebar icons"),
        Exception(rule: "color", file: "Sources/Seven/ScreenshotEditorWindowController.swift",
                  declaration: "setImageTranslationScanning",
                  reason: "Scan veil gray and accent fallback; not yet moved into DesignSystem"),
        // Self-contained SceneKit motion of the onboarding mascot.
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "tilt",
                  reason: "SceneKit idle tilt sequence"),
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "stopIdleTilt",
                  reason: "SceneKit settle action"),
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "blink",
                  reason: "SceneKit blink sequence"),
        Exception(rule: "duration", file: "Sources/Seven/ShibaPortrait.swift", declaration: "nod",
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
            func draw(_ context: CGContext) {
                context.setFillColor(gray: 1, alpha: 1)
                let swatch = Color(.sRGB, red: 1, green: 0, blue: 0)
                let font = NSFont.systemFont(ofSize: 13)
                let menu = NSFont.menuFont(ofSize: 0)
                let body = Font.system(size: Design.Font.body)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.duration = 0.25
                }
                withAnimation(.easeInOut(duration: Design.Motion.fast)) {}
                let wait: Duration = .milliseconds(200)
            }
            static let fadeDuration = 0.2
        }
        """
        let hits = Self.hits(in: sample, file: "Sample.swift")
        XCTAssertEqual(hits.map(\.rule), ["color", "color", "font-size", "duration", "duration"])
        XCTAssertEqual(hits.map(\.line), [2, 7, 8, 13, 18])
        XCTAssertEqual(hits.map(\.declaration), ["tint", "draw", "draw", "draw", "fadeDuration"])
    }

    // MARK: - Scanner

    private static let number = #"([0-9]+(?:\.[0-9]+)?|\.[0-9]+)"#
    private static let rules: [(id: String, pattern: NSRegularExpression, positiveNumberGroup: Int?)] = {
        func regex(_ pattern: String) -> NSRegularExpression {
            (try? NSRegularExpression(pattern: pattern)) ?? NSRegularExpression()
        }
        let fontCalls = #"(?:systemFont|boldSystemFont|monospacedSystemFont|monospacedDigitSystemFont|menuFont|labelFont|messageFont|titleBarFont|toolTipsFont|userFont|userFixedPitchFont)"#
        return [
            ("color", regex(#"\b(?:NSColor|CGColor|Color)\s*\(\s*(?:\.sRGB\s*,\s*)?(?:calibrated|srgb|device|displayP3|generic)?(?:[Rr]ed|[Ww]hite|[Gg]ray|[Hh]ue)\s*:"#), nil),
            ("font-size", regex(#"\b"# + fontCalls + #"\s*\(\s*ofSize\s*:\s*"# + number), 1),
            ("font-size", regex(#"(?:\bNSFont\s*\(\s*name|\.(?:system|custom))\s*\([^)]*?\bsize\s*:\s*"# + number), 1),
            ("duration", regex(#"\b(?:duration|withDuration|response|[A-Za-z_]\w*Duration)\s*(?::\s*(?:TimeInterval|Double|CGFloat|CFTimeInterval)\s*)?[:=]\s*"# + number), 1)
        ]
    }()

    private static let declaration = (try? NSRegularExpression(
        pattern: #"\b(?:func|var|let|init|subscript|struct|class|enum|extension|actor)\b\s*([A-Za-z_]\w*)?"#
    )) ?? NSRegularExpression()

    static func hits(in source: String, file: String) -> [Hit] {
        let code = SwiftSourceLayers(source: source).code
        let text = code as NSString
        let lines = code.components(separatedBy: "\n")
        var found: [Hit] = []
        for rule in rules {
            for match in rule.pattern.matches(in: code, range: NSRange(location: 0, length: text.length)) {
                if let group = rule.positiveNumberGroup {
                    let value = Double(text.substring(with: match.range(at: group))) ?? 0
                    guard value > 0 else { continue }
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

    /// The innermost enclosing function, initializer or subscript; outside one, the property (or type)
    /// that holds the hit. Enclosing scopes are found by walking up to lines indented less than the last one.
    private static func enclosingDeclaration(lines: [String], line: Int, column: Int) -> String {
        func indent(_ text: String) -> Int { text.prefix { $0 == " " }.count }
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
        var candidate = declarations(in: lines[line - 1], before: column).last?.name
        var limit = indent(lines[line - 1])
        for index in stride(from: line - 2, through: 0, by: -1) {
            let text = lines[index]
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty, indent(text) < limit else { continue }
            limit = indent(text)
            guard let found = declarations(in: text).first else { continue }
            if scopes.contains(found.keyword) { return found.name }
            if types.contains(found.keyword) { return candidate ?? found.name }
            candidate = found.name
        }
        return candidate ?? "<file>"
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
