import Foundation

/// A crash report rebuilt from an allowlist of `.ips` fields, so it can be shared publicly.
/// Free text that may carry user data is never copied: exception reasons and application-specific
/// information, thread and queue names, registers, process and image paths, parent processes and
/// device or user identifiers. Frames keep image index and offset so `atos` can symbolicate them with the archived dSYM.
struct CrashReportSummary: Equatable, Sendable {
    struct Frame: Equatable, Sendable {
        var imageIndex: Int
        var imageOffset: UInt64
        var symbol: String?
    }

    struct Image: Equatable, Sendable {
        var name: String
        var arch: String
        var base: UInt64
        var uuid: String
    }

    var bugType: String
    var appVersion: String?
    var build: String?
    var bundleID: String?
    var osVersion: String?
    var captured: Date?
    var processLaunched: Date?
    var pid: Int?
    var cpuType: String?
    var translated: Bool?
    var exceptionType: String?
    var signal: String?
    var exceptionCodes: String?
    var exceptionSubtype: String?
    var terminationNamespace: String?
    var terminationCode: Int?
    var crashedThread: [Frame] = []
    var exceptionBacktrace: [Frame] = []
    /// Only the images the kept frames refer to; frame indices point into this list.
    var images: [Image] = []

    /// Bug type 309 is a process crash; hangs, resource reports and other diagnostics use other types.
    var isCrash: Bool { bugType == "309" }

    static let maximumFrames = 64

    /// Parses the modern two-part `.ips` format: a one-line JSON header followed by a JSON body.
    /// Returns nil for any other layout, including legacy plain-text `.crash` reports.
    static func parse(_ data: Data) -> CrashReportSummary? {
        guard let newline = data.firstIndex(of: 0x0A),
              let header = (try? JSONSerialization.jsonObject(with: data[..<newline])) as? [String: Any],
              let body = (try? JSONSerialization.jsonObject(with: data[data.index(after: newline)...])) as? [String: Any]
        else { return nil }
        guard let bugType = token(header["bug_type"]) else { return nil }
        var summary = CrashReportSummary(bugType: bugType)
        let bundleInfo = body["bundleInfo"] as? [String: Any]
        summary.appVersion = token(header["app_version"]) ?? token(bundleInfo?["CFBundleShortVersionString"])
        summary.build = token(header["build_version"]) ?? token(bundleInfo?["CFBundleVersion"])
        summary.bundleID = token(header["bundleID"]) ?? token(bundleInfo?["CFBundleIdentifier"])
        summary.osVersion = token(header["os_version"])
        summary.captured = date(body["captureTime"]) ?? date(header["timestamp"])
        summary.processLaunched = date(body["procLaunch"])
        summary.pid = (body["pid"] as? NSNumber)?.intValue
        summary.cpuType = token(body["cpuType"])
        summary.translated = body["translated"] as? Bool

        if let exception = body["exception"] as? [String: Any] {
            summary.exceptionType = token(exception["type"])
            summary.signal = token(exception["signal"])
            summary.exceptionCodes = token(exception["codes"], limit: 120)
            summary.exceptionSubtype = token(exception["subtype"], limit: 120)
        }
        if let termination = body["termination"] as? [String: Any] {
            summary.terminationNamespace = token(termination["namespace"])
            summary.terminationCode = (termination["code"] as? NSNumber)?.intValue
        }

        let sourceImages = body["usedImages"] as? [[String: Any]] ?? []
        var remapped: [Int: Int] = [:]
        func frames(_ raw: Any?) -> [Frame] {
            guard let raw = raw as? [[String: Any]] else { return [] }
            return raw.prefix(maximumFrames).compactMap { frame in
                guard let index = (frame["imageIndex"] as? NSNumber)?.intValue,
                      let offset = (frame["imageOffset"] as? NSNumber)?.uint64Value,
                      sourceImages.indices.contains(index) else { return nil }
                let image = sourceImages[index]
                guard let base = (image["base"] as? NSNumber)?.uint64Value,
                      let uuid = token(image["uuid"]) else { return nil }
                if remapped[index] == nil {
                    remapped[index] = summary.images.count
                    summary.images.append(Image(
                        name: token(image["name"]) ?? "?", arch: token(image["arch"]) ?? "?", base: base, uuid: uuid
                    ))
                }
                return Frame(imageIndex: remapped[index] ?? 0, imageOffset: offset, symbol: token(frame["symbol"], limit: 160))
            }
        }
        let threads = body["threads"] as? [[String: Any]] ?? []
        let faulting = (body["faultingThread"] as? NSNumber)?.intValue
        let crashed = faulting.flatMap { threads.indices.contains($0) ? threads[$0] : nil }
            ?? threads.first { $0["triggered"] as? Bool == true }
        summary.crashedThread = frames(crashed?["frames"])
        summary.exceptionBacktrace = frames(body["lastExceptionBacktrace"])
        return summary
    }

    var text: String {
        var lines = ["Crash report summary (allowlisted fields only)"]
        if let captured { lines.append("Captured: \(DiagnosticFormat.timestamp(captured))") }
        lines.append("Type: \(bugType)")
        lines.append("App: \(appVersion ?? "?") (\(build ?? "?")) \(bundleID ?? "?")")
        if let osVersion { lines.append("macOS: \(osVersion)") }
        if let cpuType { lines.append("CPU: \(cpuType)" + (translated.map { $0 ? " (Rosetta)" : "" } ?? "")) }
        if exceptionType != nil || signal != nil {
            var exception = "Exception: \(exceptionType ?? "?")"
            if let signal { exception += " (\(signal))" }
            if let exceptionCodes { exception += " codes: \(exceptionCodes)" }
            if let exceptionSubtype { exception += " subtype: \(exceptionSubtype)" }
            lines.append(exception)
        }
        if let terminationNamespace {
            lines.append("Termination: \(terminationNamespace)" + (terminationCode.map { " \($0)" } ?? ""))
        }
        func append(_ title: String, _ frames: [Frame]) {
            guard !frames.isEmpty else { return }
            lines.append("")
            lines.append(title)
            for (number, frame) in frames.enumerated() {
                let image = images[frame.imageIndex]
                let address = image.base &+ frame.imageOffset
                var line = "  \(number) [\(frame.imageIndex)] \(image.name) \(DiagnosticFormat.hex(address)) +\(frame.imageOffset)"
                if let symbol = frame.symbol { line += " \(symbol)" }
                lines.append(line)
            }
        }
        append("Crashed thread:", crashedThread)
        append("Last exception backtrace:", exceptionBacktrace)
        if !images.isEmpty {
            lines.append("")
            lines.append("Binary images:")
            for (index, image) in images.enumerated() {
                lines.append("  [\(index)] \(image.name) \(image.arch) base \(DiagnosticFormat.hex(image.base)) uuid \(image.uuid)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Keeps short technical values only. Anything that could be a path, an address with a user name or free text is dropped.
    static func token(_ value: Any?, limit: Int = 80) -> String? {
        let string: String
        if let value = value as? String { string = value }
        else if let value = value as? NSNumber { string = value.stringValue }
        else { return nil }
        guard !string.isEmpty, string.count <= limit,
              string.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }),
              !string.contains(where: { "/\\~@\"'`".contains($0) }) else { return nil }
        return string
    }

    /// Reads `.ips` times such as `2026-12-19 10:34:26.1234 +0800`.
    static func date(_ value: Any?) -> Date? {
        guard let string = value as? String,
              let match = string.wholeMatch(of: #/(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})(\.\d+)? ([+-]\d{4})/#) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        guard let whole = formatter.date(from: "\(match.1) \(match.3)") else { return nil }
        let fraction = match.2.flatMap { Double("0" + $0) } ?? 0
        return whole.addingTimeInterval(fraction)
    }
}

enum DiagnosticFormat {
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func hex(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return "0x" + String(repeating: "0", count: max(0, 16 - digits.count)) + digits
    }
}

/// Finds this app's crash reports in the per-user DiagnosticReports folders. The executable is named
/// `Seven` in every build and helper process, so the bundle identifier inside the report decides ownership.
struct CrashReportCollection: Equatable, Sendable {
    var reports: [CrashReportSummary] = []
    /// Candidate files that could not be read or parsed, such as legacy plain-text reports.
    var unreadable = 0

    static func directories(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let root = homeDirectory.appending(path: "Library/Logs/DiagnosticReports", directoryHint: .isDirectory)
        return [root, root.appending(path: "Retired", directoryHint: .isDirectory)]
    }

    static func load(
        bundleIdentifier: String,
        since: Date,
        limit: Int = 5,
        directories: [URL] = directories(),
        fileManager: FileManager = .default
    ) -> CrashReportCollection {
        var collection = CrashReportCollection()
        var seen = Set<String>()
        for directory in directories {
            let entries = (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in entries where url.lastPathComponent.hasPrefix("Seven") {
                let ext = url.pathExtension.lowercased()
                guard ext == "ips" || ext == "crash",
                      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true,
                      (values.contentModificationDate ?? .distantPast) >= since else { continue }
                guard let data = try? Data(contentsOf: url), let summary = CrashReportSummary.parse(data) else {
                    collection.unreadable += 1
                    continue
                }
                guard summary.bundleID == bundleIdentifier, summary.isCrash,
                      (summary.captured ?? .distantPast) >= since else { continue }
                // A report moved to Retired is the same incident; keep one copy.
                let identity = "\(summary.pid ?? -1)|\(summary.captured.map { $0.timeIntervalSince1970 } ?? 0)"
                guard seen.insert(identity).inserted else { continue }
                collection.reports.append(summary)
            }
        }
        collection.reports.sort { ($0.captured ?? .distantPast) > ($1.captured ?? .distantPast) }
        collection.reports = Array(collection.reports.prefix(limit))
        return collection
    }
}
