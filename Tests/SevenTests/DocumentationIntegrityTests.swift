import Foundation
import XCTest

final class DocumentationIntegrityTests: XCTestCase {
    func testRepositoryLinksAndTaskRoutesResolve() throws {
        let files = FileManager.default
        // Canonicalize every path the same way: Foundation drops /private from /private/tmp paths,
        // so a checkout under /tmp would otherwise report every link as escaping the repository.
        func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let root = URL(fileURLWithPath: canonical(URL(fileURLWithPath: #filePath)))
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        let entry = root.appendingPathComponent("AGENTS.md")
        let documents = try files.subpathsOfDirectory(atPath: docs.path)
            .filter { $0.lowercased().hasSuffix(".md") }
            .sorted()
            .map { docs.appendingPathComponent($0) }
        let readmes = [
            "README.md",
            "README.zh-CN.md",
            "README.zh-TW.md",
            "README.ja.md",
            "README.ko.md",
            "README.es.md"
        ].map { root.appendingPathComponent($0) }
        var routes = Set<String>()

        for file in [entry] + readmes + documents {
            let source = try String(contentsOf: file, encoding: .utf8)
            let markdown = try AttributedString(markdown: source, baseURL: file)
            for run in markdown.runs {
                for link in [run.link, run.imageURL].compactMap({ $0 }) where link.isFileURL {
                    let path = canonical(link.absoluteURL)
                    XCTAssertTrue(path.hasPrefix(root.path + "/") || path == root.path,
                                  "\(file.lastPathComponent) 中的链接超出了仓库：\(link.relativeString)")
                    XCTAssertTrue(files.fileExists(atPath: path),
                                  "\(file.lastPathComponent) 中的目标不存在：\(link.relativeString)")
                    if file == entry { routes.insert(path) }
                }
            }
            // Also validate relative HTML href/src/srcset targets (e.g., language switchers and demo media).
            let htmlPattern = try NSRegularExpression(pattern: #"\b(?:href|src|srcset)="([^"]+)""#)
            let nsSource = source as NSString
            for match in htmlPattern.matches(in: source, range: NSRange(location: 0, length: nsSource.length)) {
                let target = nsSource.substring(with: match.range(at: 1))
                if target.hasPrefix("http://") || target.hasPrefix("https://") || target.hasPrefix("#") || target.hasPrefix("mailto:") {
                    continue
                }
                let resolved = canonical(URL(fileURLWithPath: target, relativeTo: file.deletingLastPathComponent()))
                XCTAssertTrue(resolved.hasPrefix(root.path + "/") || resolved == root.path,
                              "\(file.lastPathComponent) HTML link escapes repository: \(target)")
                XCTAssertTrue(files.fileExists(atPath: resolved),
                              "\(file.lastPathComponent) HTML link target missing: \(target)")
            }
        }

        let modulePages = documents.filter { $0.deletingLastPathComponent().lastPathComponent == "modules" }
        let overviews = ["Seven代码结构.md", "Seven设计规范.md"].map { docs.appendingPathComponent($0) }
        for page in overviews + modulePages {
            XCTAssertTrue(routes.contains(page.path), "AGENTS.md 缺少任务入口：\(page.lastPathComponent)")
        }
    }
}
