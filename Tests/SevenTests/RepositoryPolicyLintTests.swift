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
            for line in Self.lines(matching: pattern, in: try Self.layers(file).code) {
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
            for line in Self.lines(matching: pattern, in: try Self.layers(file).code) {
                XCTFail("\(Self.relative(file)):\(line) reintroduces a deleted legacy type")
            }
        }
    }

    func testSwiftCommentsAreEnglish() throws {
        let pattern = try NSRegularExpression(pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]"#)
        for file in try Self.swiftFiles(in: ["Sources", "Tests"]) {
            for line in Set(Self.lines(matching: pattern, in: try Self.layers(file).comments)).sorted() {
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
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for (pattern, label) in compiled {
                for line in Self.lines(matching: pattern, in: source) {
                    XCTFail("\(Self.relative(file)):\(line) contains a \(label)")
                }
            }
        }
    }

    // MARK: - Offline tests

    func testTestsStayOfflineAndAwayFromRealCredentialStores() throws {
        let forbidden: [(String, String)] = [
            (#"\bSecItem[A-Za-z]+\s*\("#, "touches the real keychain"),
            (#"\bURLSession\s*\.\s*shared\b"#, "uses the shared network session; inject a mock transport"),
            (#"\bFileCredentialStore\s*\(\s*\)"#, "opens the real credentials file; pass a temporary directory"),
            (#"\bFileDiagnosticLogger\s*\.\s*shared\b"#, "writes the real diagnostics log; pass a temporary directory")
        ]
        let compiled = try forbidden.map { (try NSRegularExpression(pattern: $0.0), $0.1) }
        let liveGate = try NSRegularExpression(pattern: #"SEVEN_LIVE_[A-Z_]+_TESTS"#)
        var liveGates = Set<String>()

        for file in try Self.swiftFiles(in: ["Tests"]) {
            let layers = try Self.layers(file)
            for (pattern, message) in compiled {
                for line in Self.lines(matching: pattern, in: layers.code) {
                    XCTFail("\(Self.relative(file)):\(line) \(message)")
                }
            }
            guard file.lastPathComponent != Self.selfName else { continue }
            let gates = Self.matches(liveGate, in: layers.source)
            liveGates.formUnion(gates)
            if !gates.isEmpty {
                XCTAssertTrue(layers.code.contains("XCTSkip"),
                              "\(Self.relative(file)) reads \(gates.sorted()) but never skips when it is unset")
            }
        }

        XCTAssertFalse(liveGates.isEmpty, "expected at least one opt-in live test gate")
        let workflow = try String(contentsOf: Self.root.appendingPathComponent(".github/workflows/ci.yml"), encoding: .utf8)
        for gate in liveGates.sorted() {
            XCTAssertTrue(workflow.contains("-u \(gate)"), "CI must unset \(gate) so live tests stay off")
        }
    }

    /// Recognition models stay in memory until their process ends, so only the worker process may load them.
    func testRecognitionModelsLoadOnlyInTheWorker() throws {
        let loading = try NSRegularExpression(pattern: #"\bVNImageRequestHandler\b|\bCIDetector\s*\(|\bOCRVision\.perform\b"#)
        for file in try Self.swiftFiles(in: ["Sources"])
        where !["OCRVision.swift", "OCRWorkerHost.swift"].contains(file.lastPathComponent) {
            let code = try Self.layers(file).code
            XCTAssertNil(loading.firstMatch(in: code, range: NSRange(location: 0, length: (code as NSString).length)),
                         "\(Self.relative(file)) must recognize through OCRWorkerClient")
        }
    }

    // MARK: - Diagnostics privacy

    /// Metadata keys allowed in the diagnostic log. Every value must be a redacted technical measure:
    /// counts, durations, pixel sizes, language codes, hosts, enum states or error types.
    /// Never add a key that carries user text, clipboard or OCR text, window titles, images,
    /// credentials, or file paths that may contain the local user name.
    /// Diagnostics export keeps only `DiagnosticLogExport.allowedKeys`; add a new key to both lists.
    private static let allowedDiagnosticKeys: Set<String> = [
        "bytes", "build", "characters", "confidence", "elapsed_ms", "enabled", "endpoint", "engine",
        "error_type", "errorType", "has_bounds", "host", "language", "primary", "reason",
        "route", "screen_sizes_px", "secondary", "shortcut", "version"
    ]

    func testDiagnosticMetadataUsesAllowlistedRedactedFields() throws {
        // A diagnostic call is any `record(` whose first argument is a DiagnosticLevel, however it is computed.
        let call = try NSRegularExpression(pattern: #"(?<!func )\brecord\s*\("#)
        let level = try NSRegularExpression(pattern: #"(?:^|[^A-Za-z0-9_)\]])\.(?:info|warning|error)\b|^\s*level\s*$"#)
        let forwarded = try NSRegularExpression(pattern: #"\b(?:metadata|extra)\s*:\s*([A-Za-z_][A-Za-z0-9_]*)\s*[,)]"#)
        let unsafeValue = try NSRegularExpression(
            pattern: #"localizedDescription|String\(describing:\s*error\)|\\\(error\)|\.path\b|absoluteString"#)
        var calls = 0

        for file in try Self.swiftFiles(in: ["Sources"]) {
            let layers = try Self.layers(file)
            let code = layers.code as NSString
            let source = layers.source as NSString
            for match in call.matches(in: layers.code, range: NSRange(location: 0, length: code.length)) {
                let open = NSMaxRange(match.range) - 1
                let span = layers.balanced(from: open)
                let firstArgument = code.substring(with: layers.firstArgument(of: span))
                guard level.firstMatch(in: firstArgument, range: NSRange(location: 0, length: (firstArgument as NSString).length)) != nil
                else { continue }
                calls += 1
                let line = Self.line(at: span.location, in: layers.source)
                var inspected = [span]

                let callCode = code.substring(with: span)
                if let ident = forwarded.firstMatch(in: callCode, range: NSRange(location: 0, length: (callCode as NSString).length)) {
                    // Metadata built earlier in the same function: follow that variable only.
                    let name = NSRegularExpression.escapedPattern(for: (callCode as NSString).substring(with: ident.range(at: 1)))
                    let funcStart = code.range(of: "func ", options: .backwards,
                                               range: NSRange(location: 0, length: span.location)).location
                    let body = NSRange(location: funcStart == NSNotFound ? 0 : funcStart,
                                       length: span.location - (funcStart == NSNotFound ? 0 : funcStart))
                    let literal = try NSRegularExpression(pattern: #"\b(?:let|var)\s+"# + name + #"\b[^=\n]*=\s*\["#)
                    for definition in literal.matches(in: layers.code, range: body) {
                        inspected.append(layers.balanced(from: NSMaxRange(definition.range) - 1))
                    }
                    let assignment = try NSRegularExpression(pattern: #"\b"# + name + #"\s*\[[^\n]*\]\s*=(?!=)[^\n]*"#)
                    for write in assignment.matches(in: layers.code, range: body) {
                        inspected.append(write.range)
                        for key in layers.subscriptKeys(in: write.range) where !Self.allowedDiagnosticKeys.contains(key) {
                            XCTFail("\(Self.relative(file)):\(line) logs unlisted diagnostic field \"\(key)\"")
                        }
                    }
                }

                for range in inspected {
                    for key in layers.dictionaryKeys(in: range) where !Self.allowedDiagnosticKeys.contains(key) {
                        XCTFail("\(Self.relative(file)):\(line) logs unlisted diagnostic field \"\(key)\"")
                    }
                    let text = source.substring(with: range)
                    if unsafeValue.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
                        XCTFail("\(Self.relative(file)):\(line) logs an error description, URL or path that may contain private data")
                    }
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

    // MARK: - Lexer self-check

    func testSourceLayersSeparateCodeCommentsAndStrings() throws {
        let sample = #"""
        let a = "try! // not a comment" // 注释 try!
        /* outer /* nested */ 块 */ let b = #"raw " \(x) "# + "\(f("as!"))" + #/re"ge/x/#
        let c = """
        multi " line try!
        """; as! Int
        """#
        let layers = SwiftSourceLayers(source: sample)
        XCTAssertEqual(layers.code.components(separatedBy: "try!").count, 1, "string or comment try! leaked into code")
        XCTAssertEqual(layers.code.components(separatedBy: "as!").count, 2, "only the trailing as! is code")
        XCTAssertTrue(layers.code.contains("f("), "interpolated expressions stay code")
        XCTAssertTrue(layers.comments.contains("注释") && layers.comments.contains("块"), "line and nested block comments")
        XCTAssertFalse(layers.comments.contains("not a comment"))
        XCTAssertEqual(layers.code.components(separatedBy: "\n").count, sample.components(separatedBy: "\n").count)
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
        // Build output, local tool state and app bundles (Seven.app, Seven-<variant>.app) are not repository text.
        let skippedDirectories: Set<String> = [".build", ".git", ".swiftpm", ".agents", ".vscode", "dist", "node_modules"]
        let textExtensions: Set<String> = ["swift", "md", "sh", "yml", "yaml", "plist", "strings", "stringsdict",
                                           "json", "xml", "html", "txt", "c", "h", "entitlements", "rb", "py"]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if skippedDirectories.contains(url.lastPathComponent) || url.pathExtension == "app" {
                enumerator.skipDescendants()
                continue
            }
            if textExtensions.contains(url.pathExtension.lowercased()) { files.append(url) }
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Every Swift file is lexed once per test run and shared across the tests above.
    private static let lexedFiles: [String: SwiftSourceLayers] = {
        let files = (try? swiftFiles(in: ["Sources", "Tests"])) ?? []
        return Dictionary(uniqueKeysWithValues: files.compactMap { file in
            (try? SwiftSourceLayers(file)).map { (file.path, $0) }
        })
    }()

    private static func layers(_ file: URL) throws -> SwiftSourceLayers {
        try lexedFiles[file.path] ?? SwiftSourceLayers(file)
    }

    private static func line(at location: Int, in source: String) -> Int {
        (source as NSString).substring(to: location).components(separatedBy: "\n").count
    }

    private static func lines(matching pattern: NSRegularExpression, in text: String) -> [Int] {
        pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map {
            line(at: $0.range.location, in: text)
        }
    }

    private static func matches(_ pattern: NSRegularExpression, in source: String) -> Set<String> {
        let text = source as NSString
        return Set(pattern.matches(in: source, range: NSRange(location: 0, length: text.length)).map {
            text.substring(with: $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? $0.range(at: 1) : $0.range)
        })
    }
}

/// Splits Swift source into same-length code and comment layers (other characters become spaces,
/// newlines are kept) so line numbers and UTF-16 offsets match the original text.
/// Handles nested block comments, raw and multiline strings, interpolation and #/regex/# literals.
struct SwiftSourceLayers {
    private enum Kind { case code, comment, string }
    private enum Context { case code(interpolationDepth: Int?), string(hashes: Int, multiline: Bool) }

    let source: String
    let code: String
    let comments: String
    private let units: [unichar]
    private let kinds: [Kind]

    init(_ file: URL) throws {
        self.init(source: try String(contentsOf: file, encoding: .utf8))
    }

    init(source: String) {
        self.source = source
        let units = Array(source.utf16)
        let kinds = Self.classify(units)
        self.units = units
        self.kinds = kinds
        code = Self.layer(.code, units: units, kinds: kinds)
        comments = Self.layer(.comment, units: units, kinds: kinds)
    }

    private static func layer(_ keep: Kind, units: [unichar], kinds: [Kind]) -> String {
        let mapped = zip(units, kinds).map { $0.0 == 0x0A || $0.1 == keep ? $0.0 : 0x20 }
        return String(utf16CodeUnits: mapped, count: mapped.count)
    }

    /// Range from an opening ( or [ to its matching close, counting only code characters.
    func balanced(from open: Int) -> NSRange {
        let (opening, closing): (unichar, unichar) = units[open] == 0x5B ? (0x5B, 0x5D) : (0x28, 0x29)
        var depth = 0
        for index in open..<units.count where kinds[index] == .code {
            if units[index] == opening { depth += 1 }
            if units[index] == closing {
                depth -= 1
                if depth == 0 { return NSRange(location: open, length: index - open + 1) }
            }
        }
        return NSRange(location: open, length: units.count - open)
    }

    /// The first top-level argument inside a call range that starts at its opening parenthesis.
    func firstArgument(of call: NSRange) -> NSRange {
        var depth = 0
        for index in call.location..<NSMaxRange(call) where kinds[index] == .code {
            switch units[index] {
            case 0x28, 0x5B, 0x7B: depth += 1
            case 0x29, 0x5D, 0x7D: depth -= 1
            case 0x2C where depth == 1:
                return NSRange(location: call.location + 1, length: index - call.location - 1)
            default: break
            }
        }
        return NSRange(location: call.location + 1, length: max(0, call.length - 2))
    }

    /// String literals used as dictionary keys: preceded by [ or , and followed by : in code.
    func dictionaryKeys(in range: NSRange) -> [String] {
        stringLiterals(in: range).compactMap { literal in
            guard previousCode(before: literal.location).map({ $0 == 0x5B || $0 == 0x2C }) == true,
                  nextCode(after: NSMaxRange(literal)) == 0x3A else { return nil }
            return content(of: literal)
        }
    }

    /// String literals used as subscripts, as in metadata["key"] = value.
    func subscriptKeys(in range: NSRange) -> [String] {
        stringLiterals(in: range).compactMap { literal in
            previousCode(before: literal.location) == 0x5B && nextCode(after: NSMaxRange(literal)) == 0x5D
                ? content(of: literal) : nil
        }
    }

    private func stringLiterals(in range: NSRange) -> [NSRange] {
        var result: [NSRange] = []
        var index = range.location
        while index < NSMaxRange(range) {
            guard kinds[index] == .string, units[index] == 0x22 || units[index] == 0x23 else { index += 1; continue }
            var end = index
            while end < units.count, kinds[end] == .string { end += 1 }
            result.append(NSRange(location: index, length: end - index))
            index = end
        }
        return result
    }

    private func content(of literal: NSRange) -> String {
        (source as NSString).substring(with: literal).trimmingCharacters(in: CharacterSet(charactersIn: "#\""))
    }

    private func previousCode(before index: Int) -> unichar? {
        var cursor = index - 1
        while cursor >= 0 {
            if kinds[cursor] == .code, !Self.isSpace(units[cursor]) { return units[cursor] }
            cursor -= 1
        }
        return nil
    }

    private func nextCode(after index: Int) -> unichar? {
        var cursor = index
        while cursor < units.count {
            if kinds[cursor] == .code, !Self.isSpace(units[cursor]) { return units[cursor] }
            cursor += 1
        }
        return nil
    }

    private static func isSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x0A || unit == 0x09 || unit == 0x0D }

    private static func classify(_ units: [unichar]) -> [Kind] {
        let slash: unichar = 0x2F, star: unichar = 0x2A, quote: unichar = 0x22, hash: unichar = 0x23
        let backslash: unichar = 0x5C, open: unichar = 0x28, close: unichar = 0x29, newline: unichar = 0x0A
        var kinds = [Kind](repeating: .code, count: units.count)
        var stack: [Context] = [.code(interpolationDepth: nil)]
        var index = 0
        func at(_ position: Int) -> unichar? { position < units.count ? units[position] : nil }
        func hashes(from position: Int) -> Int {
            var count = 0
            while at(position + count) == hash { count += 1 }
            return count
        }
        func mark(_ range: Range<Int>, _ kind: Kind) {
            for position in range where position < units.count { kinds[position] = kind }
        }

        while index < units.count {
            let unit = units[index]
            switch stack[stack.count - 1] {
            case .code(let depth):
                if unit == slash, at(index + 1) == slash {
                    while index < units.count, units[index] != newline { kinds[index] = .comment; index += 1 }
                    continue
                }
                if unit == slash, at(index + 1) == star {
                    var nesting = 0
                    repeat {
                        if at(index) == slash, at(index + 1) == star {
                            nesting += 1; mark(index..<index + 2, .comment); index += 2
                        } else if at(index) == star, at(index + 1) == slash {
                            nesting -= 1; mark(index..<index + 2, .comment); index += 2
                        } else {
                            kinds[index] = .comment; index += 1
                        }
                    } while nesting > 0 && index < units.count
                    continue
                }
                let count = hashes(from: index)
                if at(index + count) == quote {
                    let multiline = at(index + count + 1) == quote && at(index + count + 2) == quote
                    let length = count + (multiline ? 3 : 1)
                    mark(index..<index + length, .string)
                    index += length
                    stack.append(.string(hashes: count, multiline: multiline))
                    continue
                }
                if count > 0, at(index + count) == slash {
                    var end = index + count + 1
                    while end < units.count, !(units[end] == slash && hashes(from: end + 1) >= count) { end += 1 }
                    mark(index..<end + 1 + count, .string)
                    index = end + 1 + count
                    continue
                }
                if let depth {
                    if unit == open {
                        stack[stack.count - 1] = .code(interpolationDepth: depth + 1)
                    } else if unit == close {
                        if depth == 1 {
                            kinds[index] = .string; stack.removeLast(); index += 1
                            continue
                        }
                        stack[stack.count - 1] = .code(interpolationDepth: depth - 1)
                    }
                }
                index += 1
            case .string(let count, let multiline):
                kinds[index] = .string
                if unit == backslash, hashes(from: index + 1) >= count {
                    let afterHashes = index + 1 + count
                    if at(afterHashes) == open {
                        mark(index..<afterHashes + 1, .string)
                        index = afterHashes + 1
                        stack.append(.code(interpolationDepth: 1))
                        continue
                    }
                    if count == 0 {
                        mark(index..<index + 2, .string); index += 2
                        continue
                    }
                }
                let closing = multiline ? 3 : 1
                if unit == quote, (0..<closing).allSatisfy({ at(index + $0) == quote }), hashes(from: index + closing) >= count {
                    mark(index..<index + closing + count, .string)
                    index += closing + count
                    stack.removeLast()
                    continue
                }
                index += 1
            }
        }
        return kinds
    }
}
