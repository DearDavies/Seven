import Foundation
import cmark_gfm
import cmark_gfm_extensions

struct ResultMarkdownDocument: Equatable, Sendable {
    struct Style: OptionSet, Equatable, Sendable {
        let rawValue: Int
        static let bold = Self(rawValue: 1)
        static let italic = Self(rawValue: 2)
        static let strike = Self(rawValue: 4)
        static let code = Self(rawValue: 8)
    }

    struct Run: Equatable, Sendable {
        let text: String
        var style: Style = []
        var link: URL?
        var speaks = true
    }

    enum Alignment: Equatable, Sendable {
        case left, center, right
    }

    struct Block: Equatable, Sendable {
        enum Content: Equatable, Sendable {
            case paragraph([Run])
            case heading(Int, [Run])
            case code(ResultMarkdownCode)
            case rule
            case table([[[Run]]], [Alignment])
        }

        let content: Content
        var indent = 0
        var quoteDepth = 0
        var listMarker: String?
    }

    let blocks: [Block]
    let speechText: String

    var hasWidthDependentLayout: Bool {
        blocks.contains { block in
            if case .table = block.content { return true }
            return false
        }
    }

    enum Fallback: String, Error, Equatable, Sendable {
        case sourceSize, complexity
    }

    static let maximumSourceBytes = 48 * 1024

    // Register GFM extensions once via dispatch_once so concurrent background parses stay safe.
    private static let registerGFMExtensions: Void = {
        cmark_gfm_core_extensions_ensure_registered()
    }()

    static func parse(_ source: String) throws -> Self {
        guard source.utf8.prefix(maximumSourceBytes + 1).count <= maximumSourceBytes else { throw Fallback.sourceSize }
        _ = registerGFMExtensions

        let options = CMARK_OPT_TABLE_SPANS | CMARK_OPT_SMART | CMARK_OPT_SOURCEPOS
        guard let parser = cmark_parser_new(options) else { throw Fallback.complexity }
        defer { cmark_parser_free(parser) }

        for name in ["table", "strikethrough", "tasklist"] {
            if let ext = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, ext)
            }
        }

        let utf8 = Array(source.utf8)
        utf8.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                base.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    cmark_parser_feed(parser, $0, buffer.count)
                }
            }
        }
        guard let document = cmark_parser_finish(parser) else { throw Fallback.complexity }
        defer { cmark_node_free(document) }

        let sourceLines = source.contains("**") ? source.split(omittingEmptySubsequences: false) {
            $0 == "\n" || $0 == "\r" || $0 == "\r\n"
        } : []
        var walker = Walker(sourceLines: sourceLines)
        let blocks = try walker.blocks(of: document)
        return Self(blocks: blocks, speechText: spokenText(blocks))
    }

    static func safeLink(_ destination: String) -> URL? {
        guard let parts = URLComponents(string: destination),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    private static let spokenURL = #/https?:\/\/[^\s<>]+/#.ignoresCase()

    private static func spokenText(_ blocks: [Block]) -> String {
        func spokenRuns(_ runs: [Run]) -> String {
            runs.filter(\.speaks).map(\.text).joined()
                .replacing(spokenURL, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return blocks.compactMap { block -> String? in
            switch block.content {
            case .paragraph(let runs), .heading(_, let runs):
                let value = spokenRuns(runs)
                return value.isEmpty ? nil : value
            case .table(let rows, _):
                return rows.map { $0.map(spokenRuns).filter { !$0.isEmpty }.joined(separator: ". ") }
                    .filter { !$0.isEmpty }.joined(separator: "\n")
            case .code, .rule:
                return nil
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private struct Walker {
        typealias Node = UnsafeMutablePointer<cmark_node>
        private static let boldLabel = #/^\*\*([\p{L}\p{M}\p{N}][\p{L}\p{M}\p{N}\p{Zs}]{0,23}[:：])([\p{Zs}\t]*)\*\*/#
        let sourceLines: [Substring]
        var remainingNodes = 3500
        var remainingCells = 360

        mutating func checkBudget(_ depth: Int) throws {
            remainingNodes -= 1
            guard depth < 24, remainingNodes >= 0 else { throw Fallback.complexity }
        }

        private func typeName(_ node: Node) -> String {
            cmark_node_get_type_string(node).map(String.init(cString:)) ?? ""
        }

        private func literal(_ node: Node) -> String {
            cmark_node_get_literal(node).map(String.init(cString:)) ?? ""
        }

        private func children(of parent: Node) -> [Node] {
            var result: [Node] = []
            var cursor = cmark_node_first_child(parent)
            while let current = cursor {
                result.append(current)
                cursor = cmark_node_next(current)
            }
            return result
        }

        mutating func blocks(of parent: Node, indent: Int = 0, quote: Int = 0, depth: Int = 0) throws -> [Block] {
            var blocks: [Block] = []
            for node in children(of: parent) {
                try checkBudget(depth)
                let content: Block.Content
                switch typeName(node) {
                case "paragraph":
                    content = .paragraph(try runs(of: node, depth: depth + 1, repairsLeadingLabels: true))
                case "heading":
                    content = .heading(Int(cmark_node_get_heading_level(node)), try runs(of: node, depth: depth + 1))
                case "code_block":
                    let rawLanguage = cmark_node_get_fence_info(node).map(String.init(cString:)) ?? ""
                    content = .code(ResultMarkdownCode(text: literal(node),
                                                       language: rawLanguage.isEmpty ? nil : rawLanguage))
                case "html_block":
                    content = .paragraph([Run(text: literal(node), speaks: false)])
                case "thematic_break":
                    content = .rule
                case "table":
                    content = try table(node, depth: depth + 1)
                case "block_quote":
                    blocks += try self.blocks(of: node, indent: indent, quote: quote + 1, depth: depth + 1)
                    continue
                case "list":
                    let isOrdered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
                    let start: UInt? = isOrdered ? UInt(max(0, Int(cmark_node_get_list_start(node)))) : nil
                    for (offset, item) in children(of: node).enumerated() {
                        try checkBudget(depth + 1)
                        var childBlocks = try self.blocks(of: item, indent: indent + 1, quote: quote, depth: depth + 2)
                        let marker: String
                        if typeName(item) == "tasklist" {
                            marker = cmark_gfm_extensions_get_tasklist_item_checked(item) ? "☑" : "☐"
                        } else {
                            marker = start.map { "\($0 + UInt(offset))." } ?? "•"
                        }
                        if let first = childBlocks.first, first.indent == indent + 1,
                           case .paragraph = first.content, first.quoteDepth == quote {
                            childBlocks[0].listMarker = marker
                        } else {
                            childBlocks.insert(Block(content: .paragraph([]), indent: indent + 1,
                                                     quoteDepth: quote, listMarker: marker), at: 0)
                        }
                        blocks += childBlocks
                    }
                    continue
                default:
                    blocks += try self.blocks(of: node, indent: indent, quote: quote, depth: depth + 1)
                    continue
                }
                blocks.append(Block(content: content, indent: indent, quoteDepth: quote))
            }
            return blocks
        }

        mutating func table(_ tableNode: Node, depth: Int) throws -> Block.Content {
            let columns = Int(cmark_gfm_extensions_get_table_columns(tableNode))
            guard columns > 0, columns <= 24,
                  let rawAlignments = cmark_gfm_extensions_get_table_alignments(tableNode) else {
                throw Fallback.complexity
            }
            let alignments = (0..<columns).map { column -> Alignment in
                switch rawAlignments[column] {
                case UInt8(ascii: "c"): return .center
                case UInt8(ascii: "r"): return .right
                default: return .left
                }
            }

            let tableChildren = children(of: tableNode)
            var headCells: [Node] = []
            var bodyRows: [Node] = []
            for row in tableChildren {
                let kind = typeName(row)
                if kind == "table_header", headCells.isEmpty {
                    headCells = children(of: row)
                } else if kind == "table_row" {
                    bodyRows.append(row)
                }
            }
            guard bodyRows.count < remainingCells / columns else { throw Fallback.complexity }
            remainingCells -= (bodyRows.count + 1) * columns

            var rows = [try headCells.map { try runs(of: $0, depth: depth) }]
            rows += try bodyRows.map { row in try children(of: row).map { try runs(of: $0, depth: depth) } }
            return .table(rows, alignments)
        }

        mutating func runs(
            of parent: Node, style: Style = [], depth: Int, repairsLeadingLabels: Bool = false
        ) throws -> [Run] {
            var runs: [Run] = []
            var isAtLineStart = repairsLeadingLabels
            for node in children(of: parent) {
                try checkBudget(depth)
                let repairLabel = isAtLineStart
                let kind = typeName(node)
                isAtLineStart = repairsLeadingLabels && (kind == "softbreak" || kind == "linebreak")
                switch kind {
                case "text":
                    if repairLabel, let label = repairedBoldLabel(node, style: style) {
                        runs += label
                    } else {
                        runs.append(Run(text: literal(node), style: style))
                    }
                case "code":
                    runs.append(Run(text: literal(node), style: style.union(.code)))
                case "html_inline":
                    runs.append(Run(text: literal(node), style: style, speaks: false))
                case "softbreak", "linebreak":
                    runs.append(Run(text: "\n", style: style))
                case "link":
                    var label = try self.runs(of: node, style: style, depth: depth + 1)
                    if let rawURL = cmark_node_get_url(node).map(String.init(cString:)), !rawURL.isEmpty {
                        let link = ResultMarkdownDocument.safeLink(rawURL)
                        let labelIsURL = label.map(\.text).joined() == rawURL
                        for index in label.indices {
                            label[index].link = link
                            if labelIsURL { label[index].speaks = false }
                        }
                    }
                    runs += label
                default:
                    var childStyle = style
                    if kind == "strong" { childStyle.insert(.bold) }
                    if kind == "emph" { childStyle.insert(.italic) }
                    if kind == "strikethrough" { childStyle.insert(.strike) }
                    // Keep only alt text for images; parsed results do not retain image URLs.
                    runs += try self.runs(of: node, style: childStyle, depth: depth + 1)
                }
            }
            return runs
        }

        /// Model responses sometimes leave a space inside the closing stars or omit the
        /// separator after a bold label. Only repair literal prose with unescaped source markers.
        private func repairedBoldLabel(_ node: Node, style: Style) -> [Run]? {
            let text = literal(node)
            let startLine = Int(cmark_node_get_start_line(node))
            let startColumn = Int(cmark_node_get_start_column(node))
            guard text.hasPrefix("**"), let match = text.prefixMatch(of: Self.boldLabel),
                  startLine > 0, startColumn > 0,
                  sourceLines.indices.contains(startLine - 1),
                  sourceLines[startLine - 1].utf8.dropFirst(startColumn - 1)
                    .starts(with: text[match.range].utf8) else { return nil }
            let remainder = text[match.range.upperBound...]
            guard remainder.first != "*" else { return nil }
            return [
                Run(text: String(match.output.1), style: style.union(.bold)),
                Run(text: String(match.output.2) + remainder, style: style)
            ]
        }
    }
}
