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
    /// Set when the report says it is non-fatal or simulated, or carries such a flag in an unknown form.
    var notFatal = false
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
    /// Non-fatal and simulated reports share the type but the process kept running.
    var isCrash: Bool { bugType == "309" && !notFatal }

    /// The same incident keeps its process identifier and capture time when the report moves to Retired.
    var identity: String { "\(pid ?? -1)|\(captured.map { $0.timeIntervalSince1970 } ?? 0)" }

    static let maximumFrames = 64

    /// Every kept field must match the shape the system writes; anything else is dropped rather than trimmed.
    enum Field {
        static var bugType: Regex<Substring> { #/\d{1,4}/# }
        static var version: Regex<Substring> { #/\d{1,6}(?:\.\d{1,6}){0,3}(?:[-+][0-9A-Za-z.]{1,16})?/# }
        static var build: Regex<Substring> { #/[0-9A-Za-z]{1,12}(?:\.\d{1,6}){0,3}/# }
        static var bundleID: Regex<Substring> { #/[A-Za-z0-9-]{1,40}(?:\.[A-Za-z0-9-]{1,40}){1,6}/# }
        static var osVersion: Regex<Substring> { #/macOS \d{1,3}(?:\.\d{1,3}){0,2} \([0-9A-Za-z]{4,12}\)/# }
        static var cpuType: Regex<Substring> { #/[A-Za-z0-9_-]{1,16}/# }
        static var exceptionType: Regex<Substring> { #/EXC_[A-Z_]{1,40}/# }
        static var signal: Regex<Substring> { #/SIG[A-Z0-9]{2,10}/# }
        static var codes: Regex<Substring> { #/0x[0-9a-fA-F]{1,16}(?:, 0x[0-9a-fA-F]{1,16}){0,3}/# }
        static var subtype: Regex<Substring> { #/[A-Z][A-Z0-9_]{0,40}(?:_0x[0-9a-fA-F]{1,16})?(?: at 0x[0-9a-fA-F]{1,16})?/# }
        static var namespace: Regex<Substring> { #/[A-Z][A-Z_]{0,31}/# }
        static var uuid: Regex<Substring> { #/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/# }
        static var arch: Regex<Substring> { #/[a-z0-9_]{2,12}/# }
        static var imageName: Regex<Substring> { #/[A-Za-z0-9._+-]{1,64}/# }
        /// Objective-C methods, C and mangled names, and demangled Swift names without spaces such as `SevenApp.main()`.
        /// Anything with free-form words, such as `closure #1 in`, is left out; `atos` recovers it from the address.
        static var symbol: Regex<Substring> {
            #/[-+]\[[A-Za-z_][A-Za-z0-9_]{0,80}(?:\([A-Za-z0-9_]{1,80}\))? [A-Za-z_][A-Za-z0-9_:]{0,120}\]|[A-Za-z_$][A-Za-z0-9_$.:<>,()\[\]]{0,159}/#
        }
    }

    /// Image names and symbols are kept only for Apple system images and Seven's own executable;
    /// a third-party or injected image could be named after user data.
    /// `/System/Volumes/` is excluded because the data volume is reachable through it.
    static let systemImagePrefixes = ["/System/Library/", "/System/iOSSupport/", "/usr/lib/", "/Library/Apple/System/"]

    static func namesAreSafe(path: String?, name: String?) -> Bool {
        guard let path, let name, !path.contains("/../"), !path.contains("/./"),
              (path as NSString).lastPathComponent == name else { return false }
        if systemImagePrefixes.contains(where: path.hasPrefix) { return true }
        return name == "Seven" && path.hasSuffix(".app/Contents/MacOS/Seven")
    }

    /// Parses the modern two-part `.ips` format: a one-line JSON header followed by a JSON body.
    /// Returns nil for any other layout, including legacy plain-text `.crash` reports.
    static func parse(_ data: Data) -> CrashReportSummary? {
        guard let newline = data.firstIndex(of: 0x0A),
              let header = (try? JSONSerialization.jsonObject(with: data[..<newline])) as? [String: Any],
              let body = (try? JSONSerialization.jsonObject(with: data[data.index(after: newline)...])) as? [String: Any]
        else { return nil }
        guard let bugType = field(header["bug_type"], Field.bugType) else { return nil }
        var summary = CrashReportSummary(bugType: bugType)
        summary.notFatal = ["isNonFatal", "isSimulated"].contains { flag(body[$0]) || flag(header[$0]) }
        let bundleInfo = body["bundleInfo"] as? [String: Any]
        summary.appVersion = field(header["app_version"], Field.version)
            ?? field(bundleInfo?["CFBundleShortVersionString"], Field.version)
        summary.build = field(header["build_version"], Field.build) ?? field(bundleInfo?["CFBundleVersion"], Field.build)
        summary.bundleID = field(header["bundleID"], Field.bundleID) ?? field(bundleInfo?["CFBundleIdentifier"], Field.bundleID)
        summary.osVersion = field(header["os_version"], Field.osVersion)
        summary.captured = date(body["captureTime"]) ?? date(header["timestamp"])
        summary.processLaunched = date(body["procLaunch"])
        summary.pid = integer(body["pid"])
        summary.cpuType = field(body["cpuType"], Field.cpuType)
        summary.translated = body["translated"] as? Bool

        if let exception = body["exception"] as? [String: Any] {
            summary.exceptionType = field(exception["type"], Field.exceptionType)
            summary.signal = field(exception["signal"], Field.signal)
            summary.exceptionCodes = field(exception["codes"], Field.codes)
            summary.exceptionSubtype = field(exception["subtype"], Field.subtype)
        }
        if let termination = body["termination"] as? [String: Any] {
            summary.terminationNamespace = field(termination["namespace"], Field.namespace)
            summary.terminationCode = integer(termination["code"])
        }

        let sourceImages = body["usedImages"] as? [[String: Any]] ?? []
        var remapped: [Int: (index: Int, namesAreSafe: Bool)] = [:]
        func frames(_ raw: Any?) -> [Frame] {
            guard let raw = raw as? [[String: Any]] else { return [] }
            return raw.prefix(maximumFrames).compactMap { frame in
                guard let index = integer(frame["imageIndex"]),
                      let offset = (frame["imageOffset"] as? NSNumber)?.uint64Value,
                      sourceImages.indices.contains(index) else { return nil }
                let image = sourceImages[index]
                guard let base = (image["base"] as? NSNumber)?.uint64Value,
                      let uuid = field(image["uuid"], Field.uuid) else { return nil }
                if remapped[index] == nil {
                    let name = field(image["name"], Field.imageName)
                    let safe = namesAreSafe(path: image["path"] as? String, name: name)
                    remapped[index] = (summary.images.count, safe)
                    summary.images.append(Image(
                        name: safe ? name ?? "?" : "?", arch: field(image["arch"], Field.arch) ?? "?", base: base, uuid: uuid
                    ))
                }
                guard let kept = remapped[index] else { return nil }
                return Frame(
                    imageIndex: kept.index, imageOffset: offset,
                    symbol: kept.namesAreSafe ? field(frame["symbol"], Field.symbol) : nil
                )
            }
        }
        let threads = body["threads"] as? [[String: Any]] ?? []
        let faulting = integer(body["faultingThread"])
        let crashed = faulting.flatMap { threads.indices.contains($0) ? threads[$0] : nil }
            ?? threads.first { $0["triggered"] as? Bool == true }
        summary.crashedThread = frames(crashed?["frames"])
        summary.exceptionBacktrace = frames(body["lastExceptionBacktrace"])
        return summary
    }

    /// A missing flag means fatal. A flag in an unexpected form is treated as set, so no prompt is shown for it.
    private static func flag(_ value: Any?) -> Bool {
        guard let value else { return false }
        return (value as? NSNumber)?.boolValue ?? true
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.intValue
    }

    static func field(_ value: Any?, _ format: Regex<Substring>) -> String? {
        guard let value = value as? String, value.count <= 160, (try? format.wholeMatch(in: value)) != nil else { return nil }
        return value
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

    /// Real crash reports are well under a megabyte; a larger file is not read.
    static let maximumReportBytes = 2 * 1_024 * 1_024

    static func load(
        bundleIdentifier: String,
        since: Date,
        limit: Int = 5,
        including: CrashReportSummary? = nil,
        directories: [URL] = directories(),
        fileManager: FileManager = .default
    ) -> CrashReportCollection {
        var collection = CrashReportCollection()
        var seen = Set<String>()
        for directory in directories {
            let entries = (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in entries where url.lastPathComponent.hasPrefix("Seven") {
                let ext = url.pathExtension.lowercased()
                guard ext == "ips" || ext == "crash",
                      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      (values.contentModificationDate ?? .distantPast) >= since else { continue }
                guard values.fileSize.map({ $0 <= maximumReportBytes }) ?? false,
                      let data = try? Data(contentsOf: url), let summary = CrashReportSummary.parse(data) else {
                    collection.unreadable += 1
                    continue
                }
                guard summary.bundleID == bundleIdentifier, summary.isCrash,
                      (summary.captured ?? .distantPast) >= since else { continue }
                // A report moved to Retired is the same incident; keep one copy.
                guard seen.insert(summary.identity).inserted else { continue }
                collection.reports.append(summary)
            }
        }
        collection.reports.sort { ($0.captured ?? .distantPast) > ($1.captured ?? .distantPast) }
        collection.reports = Array(collection.reports.prefix(limit))
        // The crash the prompt offered takes the oldest place when newer crashes would otherwise leave it out.
        if let including, limit > 0, !collection.reports.contains(where: { $0.identity == including.identity }) {
            if collection.reports.count >= limit { collection.reports.removeLast() }
            collection.reports.append(including)
            collection.reports.sort { ($0.captured ?? .distantPast) > ($1.captured ?? .distantPast) }
        }
        return collection
    }
}
