import Foundation
import XCTest

/// Repository rules that used to live only as prose in AGENTS.md.
/// Each test is the primary definition of its rule; change the rule here, not in documentation.
final class RepositoryPolicyLintTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let selfName = URL(fileURLWithPath: #filePath).lastPathComponent

    // MARK: - Code safety

    func testSourcesAndTestsAvoidForceTryAndForceCast() throws {
        let pattern = try NSRegularExpression(pattern: #"\btry!|\bas!"#)
        for file in try Self.swiftFiles(in: ["Sources", "Tests"]) {
            for line in try Self.matchingLines(pattern, in: file) {
                XCTFail("\(Self.relative(file)):\(line) uses try! or as!; handle the failure or use as?/try?")
            }
        }
    }

    func testRemovedLegacyTypesStayDeleted() throws {
        // The SwiftUI panel and the old capture coordinator were replaced by the AppKit panel and
        // FrozenScreenshotCaptureCoordinator; reintroducing them splits ownership of the same windows.
        let pattern = try NSRegularExpression(
            pattern: #"\b(?:struct|class|enum|actor|typealias)\s+(?:TranslationView|ScreenshotCaptureCoordinator)\b"#)
        for file in try Self.swiftFiles(in: ["Sources"]) {
            for line in try Self.matchingLines(pattern, in: file) {
                XCTFail("\(Self.relative(file)):\(line) reintroduces a deleted legacy type")
            }
        }
    }

    func testSwiftCommentsAreEnglish() throws {
        let pattern = try NSRegularExpression(
            pattern: #"(?:^|[ \t])//[^\n]*[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]"#, options: [.anchorsMatchLines])
        for file in try Self.swiftFiles(in: ["Sources", "Tests"]) {
            for line in try Self.matchingLines(pattern, in: file) {
                XCTFail("\(Self.relative(file)):\(line) has a non-English code comment")
            }
        }
    }

    // MARK: - Secrets and private data

    func testRepositoryTextContainsNoCredentialsOrHomeDirectoryPaths() throws {
        // Public, non-credential parameters served by third-party web pages may live in the service
        // implementation with a source and check date; real keys never enter the repository.
        let patterns: [(String, String)] = [
            (#"\bsk-[A-Za-z0-9_-]{20,}"#, "OpenAI-style secret key"),
            (#"\bsk-ant-[A-Za-z0-9_-]{20,}"#, "Anthropic secret key"),
            (#"\bAIza[0-9A-Za-z_-]{30,}"#, "Google API key"),
            (#"\b[0-9a-f]{32}\.[A-Za-z0-9]{16}\b"#, "Zhipu-style id.secret key"),
            (#"\bgh[pousr]_[A-Za-z0-9]{30,}"#, "GitHub token"),
            (#"\bxox[abprs]-[A-Za-z0-9-]{10,}"#, "Slack token"),
            (#"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, "private key block"),
            (#"\bBearer [A-Za-z0-9._-]{24,}"#, "literal bearer token"),
            (#"/Users/(?!Shared/)[A-Za-z0-9._-]+/"#, "local home directory path")
        ]
        let compiled = try patterns.map { (try NSRegularExpression(pattern: $0.0), $0.1) }
        for file in try Self.repositoryTextFiles() where file.lastPathComponent != Self.selfName {
            for (pattern, label) in compiled {
                for line in try Self.matchingLines(pattern, in: file) {
                    XCTFail("\(Self.relative(file)):\(line) contains a \(label)")
                }
            }
        }
    }

    // MARK: - Offline tests

    func testTestsStayOfflineAndAwayFromRealCredentialStores() throws {
        let forbidden: [(String, String)] = [
            (#"\bSecItem[A-Za-z]+\("#, "touches the real keychain"),
            (#"\bURLSession\.shared\b"#, "uses the shared network session; inject a mock transport"),
            (#"\bFileCredentialStore\(\s*\)"#, "opens the real credentials file; pass a temporary directory"),
            (#"\bFileDiagnosticLogger\.shared\b"#, "writes the real diagnostics log; pass a temporary directory")
        ]
        let compiled = try forbidden.map { (try NSRegularExpression(pattern: $0.0), $0.1) }
        let liveGate = try NSRegularExpression(pattern: #"SEVEN_LIVE_[A-Z_]+_TESTS"#)
        var liveGates = Set<String>()

        for file in try Self.swiftFiles(in: ["Tests"]) where file.lastPathComponent != Self.selfName {
            for (pattern, message) in compiled {
                for line in try Self.matchingLines(pattern, in: file) {
                    XCTFail("\(Self.relative(file)):\(line) \(message)")
                }
            }
            let source = try String(contentsOf: file, encoding: .utf8)
            let gates = Self.matches(liveGate, in: source)
            liveGates.formUnion(gates)
            if !gates.isEmpty {
                XCTAssertTrue(source.contains("XCTSkip"),
                              "\(Self.relative(file)) reads \(gates.sorted()) but never skips when it is unset")
            }
        }

        XCTAssertFalse(liveGates.isEmpty, "expected at least one opt-in live test gate")
        let workflow = try String(contentsOf: Self.root.appendingPathComponent(".github/workflows/ci.yml"), encoding: .utf8)
        for gate in liveGates.sorted() {
            XCTAssertTrue(workflow.contains("-u \(gate)"), "CI must unset \(gate) so live tests stay off")
        }
    }

    // MARK: - Diagnostics privacy

    /// Metadata keys allowed in the diagnostic log. Every value must be a redacted technical measure:
    /// counts, durations, pixel sizes, language codes, hosts, enum states or error types.
    /// Never add a key that carries user text, clipboard or OCR text, window titles, images,
    /// credentials, or file paths that may contain the local user name.
    private static let allowedDiagnosticKeys: Set<String> = [
        "bytes", "characters", "confidence", "elapsed_ms", "enabled", "endpoint", "engine",
        "error_type", "errorType", "has_bounds", "host", "language", "primary", "reason",
        "screen_sizes_px", "secondary", "shortcut", "version"
    ]

    func testDiagnosticMetadataUsesAllowlistedRedactedFields() throws {
        let call = try NSRegularExpression(pattern: #"\brecord\(\s*(?:\.info|\.warning|\.error|level)\b"#)
        let literalKey = try NSRegularExpression(pattern: #""([A-Za-z_][A-Za-z0-9_]*)":"#)
        let subscriptKey = try NSRegularExpression(pattern: #"\[\s*"([A-Za-z_][A-Za-z0-9_]*)"\s*\]\s*="#)
        let forwarded = try NSRegularExpression(pattern: #"\b(?:metadata|extra):\s*[A-Za-z_]"#)
        let unsafeValue = try NSRegularExpression(
            pattern: #"localizedDescription|String\(describing:\s*error\)|\\\(error\)|\.path\b|absoluteString"#)
        var calls = 0

        for file in try Self.swiftFiles(in: ["Sources"]) {
            let source = try String(contentsOf: file, encoding: .utf8)
            let text = source as NSString
            for match in call.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                calls += 1
                let open = match.range.location + text.substring(with: match.range).count
                    - text.substring(with: match.range).drop(while: { $0 != "(" }).count
                let span = Self.balancedCall(in: text, openParen: open)
                var region = text.substring(with: span)
                if forwarded.firstMatch(in: region, range: NSRange(location: 0, length: (region as NSString).length)) != nil {
                    // Metadata built earlier in the same function: inspect the function body up to the call.
                    let head = text.substring(to: span.location) as NSString
                    let start = head.range(of: "func ", options: .backwards).location
                    region = text.substring(with: NSRange(location: start == NSNotFound ? 0 : start,
                                                          length: NSMaxRange(span) - (start == NSNotFound ? 0 : start)))
                }
                let line = text.substring(to: span.location).components(separatedBy: "\n").count
                let keys = Self.matches(literalKey, in: region).union(Self.matches(subscriptKey, in: region))
                for key in keys.subtracting(Self.allowedDiagnosticKeys).sorted() {
                    XCTFail("\(Self.relative(file)):\(line) logs unlisted diagnostic field \"\(key)\"")
                }
                if unsafeValue.firstMatch(in: region, range: NSRange(location: 0, length: (region as NSString).length)) != nil {
                    XCTFail("\(Self.relative(file)):\(line) logs an error description, URL or path that may contain private data")
                }
            }
        }
        XCTAssertGreaterThan(calls, 20, "diagnostic call scanner found too few call sites; the pattern is probably stale")
    }

    // MARK: - README translations

    func testReadmeTranslationsShareStructureAndLocalTargets() throws {
        let names = ["README.md", "README.zh-CN.md", "README.zh-TW.md", "README.ja.md", "README.ko.md", "README.es.md"]
        let target = try NSRegularExpression(
            pattern: ##"\]\((?:\./)?([A-Za-z][^):#]*)\)|(?:href|src|srcset)="(?:\./)?([A-Za-z][^"#:]*)""##)
        func shape(_ name: String) throws -> (h2: Int, h3: Int, targets: Set<String>) {
            let source = try String(contentsOf: Self.root.appendingPathComponent(name), encoding: .utf8)
            let lines = source.components(separatedBy: "\n")
            let text = source as NSString
            var targets: Set<String> = [name]
            for match in target.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                for group in 1...2 where match.range(at: group).location != NSNotFound {
                    // Localized screenshots (ui-overview-zh-CN.png) stand in for the same image.
                    let path = text.substring(with: match.range(at: group)).replacingOccurrences(
                        of: #"-(?:zh-CN|zh-TW|ja|ko|es)(?=\.[A-Za-z]+$)"#, with: "", options: .regularExpression)
                    targets.insert(path)
                }
            }
            return (lines.filter { $0.hasPrefix("## ") }.count, lines.filter { $0.hasPrefix("### ") }.count, targets)
        }
        let reference = try shape(names[0])
        for name in names.dropFirst() {
            let other = try shape(name)
            XCTAssertEqual(other.h2, reference.h2, "\(name) section count differs from README.md")
            XCTAssertEqual(other.h3, reference.h3, "\(name) subsection count differs from README.md")
            XCTAssertEqual(other.targets, reference.targets, "\(name) links or media differ from README.md")
        }
    }

    // MARK: - Helpers

    private static func relative(_ url: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
    }

    private static func swiftFiles(in directories: [String]) throws -> [URL] {
        try directories.flatMap { directory -> [URL] in
            let base = root.appendingPathComponent(directory, isDirectory: true)
            return try FileManager.default.subpathsOfDirectory(atPath: base.path)
                .filter { $0.hasSuffix(".swift") }
                .sorted()
                .map { base.appendingPathComponent($0) }
        }
    }

    private static func repositoryTextFiles() throws -> [URL] {
        let skippedDirectories: Set<String> = [".build", ".git", ".swiftpm", "dist", "Seven.app", "node_modules", ".vscode"]
        let textExtensions: Set<String> = ["swift", "md", "sh", "yml", "yaml", "plist", "strings", "stringsdict",
                                           "json", "xml", "html", "txt", "c", "h", "entitlements", "rb", "py"]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if skippedDirectories.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            if textExtensions.contains(url.pathExtension.lowercased()) { files.append(url) }
        }
        return files.sorted { $0.path < $1.path }
    }

    private static func matchingLines(_ pattern: NSRegularExpression, in file: URL) throws -> [Int] {
        guard file.lastPathComponent != selfName else { return [] }
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let text = source as NSString
        return pattern.matches(in: source, range: NSRange(location: 0, length: text.length)).map {
            text.substring(to: $0.range.location).components(separatedBy: "\n").count
        }
    }

    private static func matches(_ pattern: NSRegularExpression, in source: String) -> Set<String> {
        let text = source as NSString
        return Set(pattern.matches(in: source, range: NSRange(location: 0, length: text.length)).map {
            text.substring(with: $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? $0.range(at: 1) : $0.range)
        })
    }

    /// Range from `openParen` to its matching close parenthesis, ignoring parentheses inside string literals.
    private static func balancedCall(in text: NSString, openParen: Int) -> NSRange {
        var depth = 0
        var inString = false
        var index = openParen
        while index < text.length {
            let character = text.character(at: index)
            if character == 0x22, index == 0 || text.character(at: index - 1) != 0x5C {
                inString.toggle()
            } else if !inString, character == 0x28 {
                depth += 1
            } else if !inString, character == 0x29 {
                depth -= 1
                if depth == 0 { return NSRange(location: openParen, length: index - openParen + 1) }
            }
            index += 1
        }
        return NSRange(location: openParen, length: text.length - openParen)
    }
}
