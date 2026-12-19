import AppKit
import ApplicationServices
import Foundation

/// Rebuilds diagnostic log lines from an allowlist before they leave the Mac.
/// The diagnostic call sites are already restricted to these keys by `RepositoryPolicyLintTests`;
/// export checks the written values again so a malformed or older line cannot carry free text, paths or private hosts.
enum DiagnosticLogExport {
    /// Keys export keeps, matching the call-site allowlist in `RepositoryPolicyLintTests`; a key missing here is dropped from exports.
    static let allowedKeys: Set<String> = [
        "bytes", "build", "characters", "confidence", "elapsed_ms", "enabled", "endpoint", "engine",
        "error_type", "errorType", "has_bounds", "host", "language", "primary", "reason",
        "route", "screen_sizes_px", "secondary", "shortcut", "version"
    ]
    static let tailLineCount = 1_000
    /// Lines this close before or after a crash are kept even when they fall outside the tail.
    static let crashContext: (before: TimeInterval, after: TimeInterval) = (600, 60)

    /// Hosts Seven ships with. Any other host belongs to a service the user configured and is replaced by `custom`.
    static var builtInHosts: Set<String> {
        var hosts: Set<String> = ["system"]
        let urls = ServiceProvider.keyProviders.compactMap { URL(string: $0.baseAddress) } + [
            GoogleTranslationService.endpoint, YoudaoTranslationService.translationEndpoint,
            GoogleLanguageDetector.endpoint, BaiduLanguageDetector.endpoint
        ]
        for url in urls { if let host = url.host(percentEncoded: false)?.lowercased() { hosts.insert(host) } }
        return hosts
    }

    struct Line: Equatable {
        var date: Date
        var text: String
    }

    static func sanitize(_ raw: String, builtInHosts: Set<String> = builtInHosts) -> [Line] {
        let timestamps = ISO8601DateFormatter()
        return raw.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let tokens = rawLine.split(separator: " ", omittingEmptySubsequences: true)
            guard tokens.count >= 3, let date = timestamps.date(from: String(tokens[0])),
                  ["[INFO]", "[WARN]", "[ERROR]"].contains(String(tokens[1])),
                  tokens[2].wholeMatch(of: #/[a-z0-9_]{1,64}/#) != nil else { return nil }
            var fields: [String] = []
            for token in tokens.dropFirst(3) {
                guard let separator = token.firstIndex(of: "=") else { continue }
                let key = String(token[..<separator])
                var value = String(token[token.index(after: separator)...])
                guard allowedKeys.contains(key) else { continue }
                if key == "host" {
                    value = builtInHosts.contains(value.lowercased()) ? value.lowercased() : "custom"
                } else if !isSafeValue(value) {
                    continue
                }
                fields.append("\(key)=\(value)")
            }
            return Line(date: date, text: ([String(tokens[0]), String(tokens[1]), String(tokens[2])] + fields).joined(separator: " "))
        }
    }

    /// The newest lines plus the minutes leading up to each crash, in log order.
    static func select(_ lines: [Line], around crashes: [Date]) -> [Line] {
        let tailStart = max(0, lines.count - tailLineCount)
        return lines.enumerated().filter { index, line in
            index >= tailStart || crashes.contains {
                line.date >= $0.addingTimeInterval(-crashContext.before) && line.date <= $0.addingTimeInterval(crashContext.after)
            }
        }.map(\.element)
    }

    private static func isSafeValue(_ value: String) -> Bool {
        value.count <= 64 && !value.contains(where: { "/\\~@\"'`".contains($0) })
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

/// The current environment, collected on the main actor because screens and permissions are read from AppKit.
struct DiagnosticEnvironment: Sendable {
    var appVersion: String
    var build: String
    var bundleID: String
    var macOS: String
    var architecture: String
    var screenRecording: Bool
    var accessibility: Bool
    var displays: [String]
    var interfaceLanguage: String
    var translationServices: [String]
    var ocrServices: [String]

    @MainActor static func current() -> DiagnosticEnvironment {
        let info = Bundle.main.infoDictionary ?? [:]
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        return DiagnosticEnvironment(
            appVersion: info["CFBundleShortVersionString"] as? String ?? "development",
            build: info["CFBundleVersion"] as? String ?? "development",
            bundleID: Bundle.main.bundleIdentifier ?? "none",
            macOS: systemVersion(),
            architecture: architecture,
            screenRecording: CGPreflightScreenCaptureAccess(),
            accessibility: AXIsProcessTrusted(),
            displays: NSScreen.screens.map { screen in
                let size = screen.frame.size
                return "\(Int(size.width))x\(Int(size.height)) @\(Int(screen.backingScaleFactor))x"
            },
            interfaceLanguage: InterfaceLanguageState.shared.selection.rawValue,
            translationServices: (SettingsStore().serviceInstances ?? []).filter(\.enabled).map(\.provider.rawValue),
            ocrServices: OCRAIServiceStore.shared.services.filter(\.enabled).map(\.provider.rawValue)
        )
    }

    /// `operatingSystemVersionString` follows the interface language, so build the version from numbers and the kernel's build string.
    static func systemVersion() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        let hasBuild = size > 0 && sysctlbyname("kern.osversion", &build, &size, nil, 0) == 0
        let number = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return hasBuild ? "\(number) (\(String(cString: build)))" : number
    }

    func summary(crashes: CrashReportCollection, generated: Date) -> String {
        var lines = [
            "Seven diagnostics",
            "Generated: \(DiagnosticFormat.timestamp(generated))",
            "",
            "Current app: \(appVersion) (\(build)) \(bundleID)",
            "macOS: \(macOS)",
            "Architecture: \(architecture)",
            "Screen Recording permission: \(screenRecording ? "granted" : "not granted")",
            "Accessibility permission: \(accessibility ? "granted" : "not granted")",
            "Displays: \(displays.isEmpty ? "none" : displays.joined(separator: ", "))",
            "Interface language: \(interfaceLanguage)",
            "Translation services: \(translationServices.isEmpty ? "none" : translationServices.joined(separator: ", "))",
            "AI OCR services: \(ocrServices.isEmpty ? "none" : ocrServices.joined(separator: ", "))",
            ""
        ]
        if crashes.reports.isEmpty {
            lines.append("Crash reports (last \(DiagnosticArchive.crashWindowDays) days): none found")
        } else {
            lines.append("Crash reports (last \(DiagnosticArchive.crashWindowDays) days): \(crashes.reports.count)")
            for (index, report) in crashes.reports.enumerated() {
                let time = report.captured.map(DiagnosticFormat.timestamp) ?? "unknown time"
                lines.append("  crash-\(index + 1).txt: \(time), app \(report.appVersion ?? "?") (\(report.build ?? "?")), \(report.exceptionType ?? "?")")
            }
        }
        if crashes.unreadable > 0 {
            lines.append("Unreadable or unsupported crash reports: \(crashes.unreadable)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Builds the shareable ZIP: a summary, the rebuilt log and one summary per recent crash.
enum DiagnosticArchive {
    static let crashWindowDays = 14

    struct Contents: Sendable {
        var files: [(name: String, data: Data)]
    }

    static func contents(
        environment: DiagnosticEnvironment,
        logFiles: [URL],
        crashes: CrashReportCollection,
        generated: Date = Date()
    ) -> Contents {
        let raw = logFiles.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let lines = DiagnosticLogExport.select(DiagnosticLogExport.sanitize(raw), around: crashes.reports.compactMap(\.captured))
        var files: [(name: String, data: Data)] = [
            ("summary.txt", Data(environment.summary(crashes: crashes, generated: generated).utf8)),
            ("log.txt", Data((lines.map(\.text).joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8))
        ]
        for (index, report) in crashes.reports.enumerated() {
            files.append(("crash-\(index + 1).txt", Data(report.text.utf8)))
        }
        return Contents(files: files)
    }

    /// Writes the files into a private staging folder, compresses it with `ditto` and moves the archive into `directory`
    /// under a name that does not overwrite an existing file. The staging folder is always removed.
    static func write(_ contents: Contents, named baseName: String, into directory: URL) throws -> URL {
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appending(path: "SevenDiagnostics-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: staging) }
        let folder = staging.appending(path: baseName, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for file in contents.files {
            try file.data.write(to: folder.appending(path: file.name, directoryHint: .notDirectory), options: .atomic)
        }
        let archive = staging.appending(path: baseName + ".zip", directoryHint: .notDirectory)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--noqtn", "--keepParent",
                             folder.fileSystemPath, archive.fileSystemPath]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        for attempt in 1...100 {
            let name = attempt == 1 ? baseName : "\(baseName) \(attempt)"
            let destination = directory.appending(path: name + ".zip", directoryHint: .notDirectory)
            do {
                try manager.moveItem(at: archive, to: destination)
                return destination
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func baseName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return L10n.format("diagnostics.archiveName", formatter.string(from: date))
    }
}
