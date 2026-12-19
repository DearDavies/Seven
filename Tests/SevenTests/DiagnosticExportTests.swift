import XCTest
@testable import Seven

final class DiagnosticExportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "SevenDiagnosticExportTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Crash report summary

    private static let privateMarkers = [
        "alice", "Secret clipboard text", "My Window Title", "com.apple.main-thread", "0xDEADBEEF",
        "CRASH-REPORTER-KEY", "SLEEP-WAKE-UUID", "BOOT-SESSION", "Finder", "launchd", "Users"
    ]

    private func report(
        bundleID: String = "com.crissun.seven", bugType: String = "309", pid: Int = 4242,
        launched: String = "2026-12-19 10:00:00.5000 +0800", captured: String = "2026-12-19 10:05:00.2500 +0800",
        header headerChanges: [String: Any] = [:], body bodyChanges: (inout [String: Any]) -> Void = { _ in }
    ) throws -> Data {
        var header: [String: Any] = [
            "app_name": "Seven", "app_version": "0.21.0", "build_version": "87", "bundleID": bundleID,
            "bug_type": bugType, "os_version": "macOS 26.3.1 (25D2128)", "timestamp": "2026-12-19 10:05:01.00 +0800",
            "incident_id": "INCIDENT-1", "name": "Seven", "slice_uuid": "SLICE"
        ]
        let images: [[String: Any]] = [
            ["source": "P", "arch": "arm64", "base": 4_294_967_296, "size": 100, "uuid": "11111111-2222-3333-4444-555555555555",
             "path": "/Users/Shared/alice/Applications/Seven.app/Contents/MacOS/Seven", "name": "Seven"],
            ["source": "P", "arch": "arm64e", "base": 6_000_000_000, "size": 100, "uuid": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
             "path": "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit", "name": "AppKit"],
            ["source": "P", "arch": "arm64e", "base": 7_000_000_000, "size": 100, "uuid": "UNUSED-UUID",
             "path": "/usr/lib/unused.dylib", "name": "unused.dylib"]
        ]
        var body: [String: Any] = [
            "bug_type": bugType, "pid": pid, "procLaunch": launched, "captureTime": captured,
            "procPath": "/Users/Shared/alice/Applications/Seven.app/Contents/MacOS/Seven", "procName": "Seven",
            "parentProc": "launchd", "responsibleProc": "Finder", "userID": 501,
            "crashReporterKey": "CRASH-REPORTER-KEY", "sleepWakeUUID": "SLEEP-WAKE-UUID", "bootSessionUUID": "BOOT-SESSION",
            "cpuType": "ARM-64", "translated": false, "modelCode": "Mac16,10",
            "bundleInfo": ["CFBundleShortVersionString": "0.21.0", "CFBundleVersion": "87", "CFBundleIdentifier": bundleID],
            "exception": ["type": "EXC_CRASH", "signal": "SIGABRT", "codes": "0x0000000000000000, 0x0000000000000000"],
            "asi": ["AppKit": ["Secret clipboard text in an exception reason"]],
            "termination": ["namespace": "SIGNAL", "code": 6, "indicator": "Abort trap: 6",
                            "reasons": ["My Window Title"], "byProc": "Seven"],
            "faultingThread": 1,
            "threads": [
                ["id": 1, "queue": "com.apple.main-thread", "frames": [["imageIndex": 0, "imageOffset": 10]]],
                ["id": 2, "triggered": true, "name": "My Window Title", "threadState": ["x": [["value": 0xDEADBEEF]]],
                 "frames": [
                    ["imageIndex": 1, "imageOffset": 4096, "symbol": "-[NSApplication run]", "symbolLocation": 12],
                    ["imageIndex": 0, "imageOffset": 2048],
                    ["imageIndex": 0, "imageOffset": 999, "symbol": "/Users/Shared/alice/secret"]
                 ]]
            ],
            "lastExceptionBacktrace": [["imageIndex": 1, "imageOffset": 8192]],
            "usedImages": images,
            "vmSummary": "Users alice", "extMods": ["caller": "Finder"]
        ]
        bodyChanges(&body)
        header.merge(headerChanges) { $1 }
        let headerData = try JSONSerialization.data(withJSONObject: header)
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: .prettyPrinted)
        return headerData + Data("\n".utf8) + bodyData
    }

    func testCrashSummaryKeepsSymbolicationFieldsAndDropsFreeTextAndIdentity() throws {
        let summary = try XCTUnwrap(CrashReportSummary.parse(report()))
        XCTAssertTrue(summary.isCrash)
        XCTAssertEqual(summary.bundleID, "com.crissun.seven")
        XCTAssertEqual(summary.pid, 4242)
        XCTAssertEqual(summary.exceptionType, "EXC_CRASH")
        XCTAssertEqual(summary.terminationNamespace, "SIGNAL")
        XCTAssertEqual(summary.terminationCode, 6)
        XCTAssertEqual(summary.crashedThread.count, 3, "the triggered thread is the faulting one")
        XCTAssertEqual(summary.crashedThread[0].symbol, "-[NSApplication run]")
        XCTAssertNil(summary.crashedThread[2].symbol, "a symbol that looks like a path is dropped")
        XCTAssertEqual(summary.images.map(\.name), ["AppKit", "Seven"], "only referenced images are kept, renumbered in use order")
        XCTAssertEqual(summary.crashedThread[1].imageIndex, 1)
        XCTAssertEqual(summary.exceptionBacktrace, [.init(imageIndex: 0, imageOffset: 8192, symbol: nil)])

        let text = summary.text
        XCTAssertTrue(text.contains("[1] Seven 0x0000000100000800 +2048"), "address is base plus offset for atos")
        XCTAssertTrue(text.contains("uuid 11111111-2222-3333-4444-555555555555"))
        XCTAssertFalse(text.contains("unused.dylib"))
        for marker in Self.privateMarkers {
            XCTAssertFalse(text.contains(marker), "summary leaks \(marker)")
        }
    }

    func testOnlyTwoPartIPSReportsParse() {
        XCTAssertNil(CrashReportSummary.parse(Data("Process: Seven [42]\nPath: /Users/Shared/alice\n".utf8)))
        XCTAssertNil(CrashReportSummary.parse(Data()))
        XCTAssertNotNil(CrashReportSummary.date("2026-12-19 10:05:00.2500 +0800"))
        XCTAssertNil(CrashReportSummary.date("yesterday"))
    }

    func testCollectionKeepsThisAppsRecentCrashesOnceAndCountsUnreadableReports() throws {
        let reports = directory.appending(path: "DiagnosticReports")
        let retired = reports.appending(path: "Retired")
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        try report().write(to: reports.appending(path: "Seven-2026-12-19-100500.ips"))
        try report().write(to: retired.appending(path: "Seven-2026-12-19-100500.ips"))
        try report(pid: 7, captured: "2026-12-18 09:00:00.0000 +0800").write(to: reports.appending(path: "Seven-2026-12-18-090000.ips"))
        try report(bundleID: "com.crissun.seven.trial").write(to: reports.appending(path: "Seven-2026-12-19-100501.ips"))
        try report(bugType: "288").write(to: reports.appending(path: "Seven-2026-12-19-100502.ips"))
        try report().write(to: reports.appending(path: "Other-2026-12-19-100500.ips"))
        try Data("Process: Seven\n".utf8).write(to: reports.appending(path: "Seven-2026-12-19-100503.crash"))
        try (report(pid: 8) + Data(repeating: 0x20, count: CrashReportCollection.maximumReportBytes))
            .write(to: reports.appending(path: "Seven-2026-12-19-100504.ips"))
        // Modification times follow the capture times, independent of when the test runs.
        let captured = try XCTUnwrap(CrashReportSummary.date("2026-12-19 10:05:00 +0800"))
        for folder in [reports, retired] {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where !file.hasDirectoryPath {
                let time = file.lastPathComponent.contains("12-18") ? captured.addingTimeInterval(-90_000) : captured
                try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.fileSystemPath)
            }
        }

        let since = try XCTUnwrap(CrashReportSummary.date("2026-12-01 00:00:00 +0800"))
        let collection = CrashReportCollection.load(bundleIdentifier: "com.crissun.seven", since: since, directories: [reports, retired])
        XCTAssertEqual(collection.reports.map(\.pid), [4242, 7], "newest first, Retired copy counted once, other apps and types ignored")
        XCTAssertEqual(collection.unreadable, 2, "the legacy text report and the oversized report")
        XCTAssertEqual(CrashReportCollection.load(bundleIdentifier: "com.crissun.seven", since: since, limit: 1,
                                                  directories: [reports, retired]).reports.count, 1)
        let later = try XCTUnwrap(CrashReportSummary.date("2026-12-19 00:00:00 +0800"))
        XCTAssertEqual(CrashReportCollection.load(bundleIdentifier: "com.crissun.seven", since: later,
                                                  directories: [reports, retired]).reports.map(\.pid), [4242])
    }

    // MARK: - Log export

    func testLogExportRebuildsAllowlistedLinesAndMasksCustomHosts() {
        let raw = """
        2026-12-19T02:00:00Z [INFO] translation_succeeded characters=25 elapsed_ms=542 host=dict.youdao.com
        2026-12-19T02:00:01Z [INFO] translation_succeeded elapsed_ms=10 host=api.private-relay.example
        2026-12-19T02:00:02Z [WARN] selection_read_failed reason=/Users/Shared/alice/Desktop title=Secret
        2026-12-19T02:00:03Z [INFO] Secret clipboard text
        not a log line
        2026-12-19T02:00:04Z [DEBUG] app_launched version=1
        2026-12-19T02:00:05Z [INFO] app_launched version=0.21.0 build=87
        """
        let lines = DiagnosticLogExport.sanitize(raw).map(\.text)
        XCTAssertEqual(lines, [
            "2026-12-19T02:00:00Z [INFO] translation_succeeded characters=25 elapsed_ms=542 host=dict.youdao.com",
            "2026-12-19T02:00:01Z [INFO] translation_succeeded elapsed_ms=10 host=custom",
            "2026-12-19T02:00:02Z [WARN] selection_read_failed",
            "2026-12-19T02:00:05Z [INFO] app_launched version=0.21.0 build=87"
        ])
        XCTAssertNotNil(DiagnosticEnvironment.systemVersion().wholeMatch(of: #/\d+\.\d+\.\d+ \([0-9A-Za-z]+\)/#),
                        "the system version must not follow the interface language")
        XCTAssertTrue(DiagnosticLogExport.builtInHosts.isSuperset(of: ["api.deepseek.com", "translate.google.com", "system"]))
    }

    func testLogSelectionKeepsTheTailAndTheMinutesBeforeEachCrash() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let lines = (0..<(DiagnosticLogExport.tailLineCount + 200)).map {
            DiagnosticLogExport.Line(date: start.addingTimeInterval(Double($0) * 60), text: "line \($0)")
        }
        let crash = start.addingTimeInterval(50 * 60)
        let selected = DiagnosticLogExport.select(lines, around: [crash]).map(\.text)
        XCTAssertEqual(selected.count, DiagnosticLogExport.tailLineCount + 12, "ten minutes before and one after the crash")
        XCTAssertEqual(selected.first, "line 40")
        XCTAssertEqual(selected[11], "line 51")
        XCTAssertEqual(selected.last, "line \(DiagnosticLogExport.tailLineCount + 199)")
    }

    // MARK: - Archive

    func testArchiveContainsSummaryLogAndCrashFilesWithoutOverwriting() throws {
        let environment = DiagnosticEnvironment(
            appVersion: "0.21.0", build: "87", bundleID: "com.crissun.seven", macOS: "Version 26.3.1", architecture: "arm64",
            screenRecording: true, accessibility: false, displays: ["3840x2160 @2x"], interfaceLanguage: "zh-Hans",
            translationServices: "youdao, custom", ocrServices: []
        )
        let log = "2026-12-19T02:05:00Z [INFO] app_launched version=0.21.0 host=evil.example\n"
        var crashes = CrashReportCollection()
        crashes.reports = [try XCTUnwrap(CrashReportSummary.parse(report()))]
        let contents = DiagnosticArchive.contents(environment: environment, log: log,
                                                  crashes: crashes)
        XCTAssertEqual(contents.files.map(\.name), ["summary.txt", "log.txt", "crash-1.txt"])
        let summary = String(decoding: contents.files[0].data, as: UTF8.self)
        XCTAssertTrue(summary.contains("Accessibility permission: not granted"))
        XCTAssertTrue(summary.contains("crash-1.txt"))
        XCTAssertEqual(String(decoding: contents.files[1].data, as: UTF8.self),
                       "2026-12-19T02:05:00Z [INFO] app_launched version=0.21.0 host=custom\n")

        let output = directory.appending(path: "out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let first = try DiagnosticArchive.write(contents, named: "Seven-Diagnostics", into: output)
        let second = try DiagnosticArchive.write(contents, named: "Seven-Diagnostics", into: output)
        XCTAssertEqual(first.lastPathComponent, "Seven-Diagnostics.zip")
        XCTAssertEqual(second.lastPathComponent, "Seven-Diagnostics 2.zip")

        let unzip = Process()
        let listing = Pipe()
        unzip.executableURL = URL(filePath: "/usr/bin/unzip")
        unzip.arguments = ["-Z1", first.fileSystemPath]
        unzip.standardOutput = listing
        try unzip.run()
        unzip.waitUntilExit()
        let entries = String(decoding: listing.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/") }.sorted()
        XCTAssertEqual(entries, ["Seven-Diagnostics/crash-1.txt", "Seven-Diagnostics/log.txt", "Seven-Diagnostics/summary.txt"])
    }

    // MARK: - Crash prompt

    func testCrashPromptOnlyMatchesTheRecordedPreviousLaunch() throws {
        let summary = try XCTUnwrap(CrashReportSummary.parse(report()))
        let launched = try XCTUnwrap(CrashReportSummary.date("2026-12-19 10:00:00.5000 +0800"))
        XCTAssertNotNil(CrashPrompt.crash(of: .init(pid: 4242, launched: launched.addingTimeInterval(1)), in: [summary]))
        XCTAssertNil(CrashPrompt.crash(of: .init(pid: 4243, launched: launched), in: [summary]), "a different process")
        XCTAssertNil(CrashPrompt.crash(of: .init(pid: 4242, launched: launched.addingTimeInterval(3_600)), in: [summary]),
                     "a reused process identifier from an earlier run")
        let hang = try XCTUnwrap(CrashReportSummary.parse(report(bugType: "288")))
        XCTAssertNil(CrashPrompt.crash(of: .init(pid: 4242, launched: launched), in: [hang]))
        let nonFatal = try XCTUnwrap(CrashReportSummary.parse(report { $0["isNonFatal"] = true }))
        XCTAssertNil(CrashPrompt.crash(of: .init(pid: 4242, launched: launched), in: [nonFatal]), "the process kept running")

    }

    func testLaunchRecordReturnsThePreviousLaunchAndStoresTheCurrentOne() throws {
        let suite = "SevenTests.CrashPrompt.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = CrashPrompt.Launch(pid: 1, launched: Date(timeIntervalSince1970: 100))
        let second = CrashPrompt.Launch(pid: 2, launched: Date(timeIntervalSince1970: 200))
        XCTAssertNil(CrashPrompt.exchange(first, defaults: defaults), "the first launch has nothing to report")
        XCTAssertEqual(CrashPrompt.exchange(second, defaults: defaults), first)
        XCTAssertEqual(CrashPrompt.exchange(nil, defaults: defaults), second)
        XCTAssertNil(CrashPrompt.exchange(nil, defaults: defaults))
        let current = try XCTUnwrap(CrashPrompt.currentLaunch())
        XCTAssertEqual(current.pid, Int(ProcessInfo.processInfo.processIdentifier))
        XCTAssertLessThan(abs(current.launched.timeIntervalSinceNow), 24 * 3_600)
    }

    // MARK: - Legacy crash reporting

    func testLegacyCleanupKeepsReportingOffAndRemovesQueuedReports() throws {
        let suite = "SevenTests.LegacyCrashReporting.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = directory.appending(path: "Seven")
        let cache = data.appending(path: "SentryCache/generation")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("envelope".utf8).write(to: cache.appending(path: "envelope"))
        defaults.set(true, forKey: LegacyCrashReportingCleanup.enabledKey)
        defaults.set("generation", forKey: "diagnostics.crashConsentGeneration.v1")
        defaults.set(["old"], forKey: "diagnostics.retiredCrashGenerations.v1")

        LegacyCrashReportingCleanup.run(defaults: defaults, dataDirectory: data)
        XCTAssertEqual(defaults.object(forKey: LegacyCrashReportingCleanup.enabledKey) as? Bool, false,
                       "older builds treat a missing value as on, so off must stay stored")
        XCTAssertNil(defaults.object(forKey: "diagnostics.crashConsentGeneration.v1"))
        XCTAssertNil(defaults.object(forKey: "diagnostics.retiredCrashGenerations.v1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: data.appending(path: "SentryCache").fileSystemPath))

        let outside = directory.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: data.appending(path: "SentryCache"), withDestinationURL: outside)
        LegacyCrashReportingCleanup.run(defaults: defaults, dataDirectory: data)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.fileSystemPath), "a linked cache is unlinked, never followed")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: data.appending(path: "SentryCache").fileSystemPath))
    }

    // MARK: - Review regressions

    func testLogExportRebuildsEachValueByItsFieldType() {
        let raw = """
        2026-12-19T10:00:00+08:00 [WARN] selection_read_failed reason=内部项目 endpoint=relay.private.example characters=Secret123 host=relay.private.example
        2026-12-19T02:00:01Z [INFO] translation_succeeded characters=25 characters=Secret elapsed_ms=12ms reason=URLError route=copy
        2026-12-19T02:00:02Z [INFO] screenshot_requested shortcut=Password screen_sizes_px=3840x2160 language=zh-Hans enabled=yes
        2026-12-19T02:00:03Z [INFO] speech_online_played endpoint=dictvoice shortcut=⌥S enabled=true confidence=0.912
        """
        XCTAssertEqual(DiagnosticLogExport.sanitize(raw).map(\.text), [
            "2026-12-19T02:00:00Z [WARN] selection_read_failed host=custom",
            "2026-12-19T02:00:01Z [INFO] translation_succeeded characters=25 reason=URLError route=copy",
            "2026-12-19T02:00:02Z [INFO] screenshot_requested screen_sizes_px=3840x2160 language=zh-Hans",
            "2026-12-19T02:00:03Z [INFO] speech_online_played endpoint=dictvoice shortcut=⌥S enabled=true confidence=0.912"
        ])
    }

    func testCrashSummaryValidatesEachFieldAndKeepsNamesOnlyForSystemAndAppImages() throws {
        let data = try report(header: ["app_version": "My Secret", "build_version": "Secret clipboard text"]) { body in
            body["exception"] = ["type": "My Window Title", "signal": "SIGABRT", "codes": "Secret clipboard text",
                                 "subtype": "Secret clipboard text"]
            var images = body["usedImages"] as? [[String: Any]] ?? []
            images[1]["name"] = "alice.private.dylib"
            images[1]["path"] = "/Users/Shared/alice/alice.private.dylib"
            images.append(["source": "P", "arch": "arm64", "base": 8_000_000_000, "uuid": "not a uuid", "name": "Other"])
            body["usedImages"] = images
            body["threads"] = [["triggered": true, "frames": [
                ["imageIndex": 0, "imageOffset": 1, "symbol": "SevenApp.main()"],
                ["imageIndex": 1, "imageOffset": 2, "symbol": "My Window Title"],
                ["imageIndex": 3, "imageOffset": 3]
            ]]]
            body["faultingThread"] = 0
        }
        let summary = try XCTUnwrap(CrashReportSummary.parse(data))
        let text = summary.text
        for marker in ["My Secret", "Secret clipboard text", "My Window Title", "alice", "not a uuid"] {
            XCTAssertFalse(text.contains(marker), "crash summary leaks \(marker)")
        }
        XCTAssertEqual(summary.crashedThread.count, 2, "a frame whose image has no valid UUID cannot be symbolicated")
        XCTAssertEqual(summary.images.map(\.name), ["Seven", "?"])
        XCTAssertEqual(summary.signal, "SIGABRT")
        XCTAssertEqual(summary.crashedThread.map(\.symbol), ["SevenApp.main()", nil], "Seven's own code keeps its symbols")
    }

    func testNonFatalAndSimulatedReportsAreNotCrashes() throws {
        for flag in ["isNonFatal", "isSimulated"] {
            let summary = try XCTUnwrap(CrashReportSummary.parse(report { $0[flag] = true }))
            XCTAssertFalse(summary.isCrash, flag)
        }
        XCTAssertTrue(try XCTUnwrap(CrashReportSummary.parse(report { $0["isCorpse"] = true })).isCrash)
    }

    func testLegacyCleanupNeverDeletesThroughALinkedDataDirectory() throws {
        let suite = "SevenTests.LegacyCrashReporting.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let outside = directory.appending(path: "elsewhere")
        let sentinel = outside.appending(path: "SentryCache/keep.txt")
        try FileManager.default.createDirectory(at: sentinel.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sentinel)
        let linkedRoot = directory.appending(path: "Seven")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: outside)
        LegacyCrashReportingCleanup.run(defaults: defaults, dataDirectory: linkedRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.fileSystemPath))

        let realRoot = directory.appending(path: "Real")
        try FileManager.default.createDirectory(at: realRoot, withIntermediateDirectories: true)
        try Data("file".utf8).write(to: realRoot.appending(path: "SentryCache"))
        LegacyCrashReportingCleanup.run(defaults: defaults, dataDirectory: realRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: realRoot.appending(path: "SentryCache").fileSystemPath),
                      "an unexpected file with the cache name is left alone")
        XCTAssertEqual(defaults.object(forKey: LegacyCrashReportingCleanup.enabledKey) as? Bool, false)
    }

    // MARK: - Second review regressions

    func testLogExportChecksCategoricalValuesAgainstTheValuesSevenWrites() {
        let raw = """
        2026-12-19T02:00:00Z [INFO] screenshot_requested shortcut=⌥/Users/Shared/alice
        2026-12-19T02:00:01Z [INFO] screenshot_requested shortcut=⌃⌥Space
        2026-12-19T02:00:02Z [INFO] screenshot_requested shortcut=⌘/
        2026-12-19T02:00:03Z [WARN] input_replacement_rejected error_type=private.example characters=3
        2026-12-19T02:00:04Z [WARN] input_replacement_rejected error_type=paste.focusChanged characters=3
        2026-12-19T02:00:05Z [INFO] input_replacement_capture error_type=focus.system.resolved
        2026-12-19T02:00:06Z [INFO] input_replacement_capture error_type=focus.app.-25204
        2026-12-19T02:00:07Z [INFO] input_replacement_capture error_type=focus.private.example
        2026-12-19T02:00:08Z [WARN] screenshot_ocr_failed reason=Secret123
        2026-12-19T02:00:09Z [WARN] screenshot_ocr_failed reason=URLError
        2026-12-19T02:00:10Z [WARN] selection_read_failed reason=noSelection
        2026-12-19T02:00:11Z [WARN] translation_failed error_type=paste.focusChanged
        """
        XCTAssertEqual(DiagnosticLogExport.sanitize(raw).map(\.text), [
            "2026-12-19T02:00:00Z [INFO] screenshot_requested",
            "2026-12-19T02:00:01Z [INFO] screenshot_requested shortcut=⌃⌥Space",
            "2026-12-19T02:00:02Z [INFO] screenshot_requested shortcut=⌘/",
            "2026-12-19T02:00:03Z [WARN] input_replacement_rejected characters=3",
            "2026-12-19T02:00:04Z [WARN] input_replacement_rejected error_type=paste.focusChanged characters=3",
            "2026-12-19T02:00:05Z [INFO] input_replacement_capture error_type=focus.system.resolved",
            "2026-12-19T02:00:06Z [INFO] input_replacement_capture error_type=focus.app.-25204",
            "2026-12-19T02:00:07Z [INFO] input_replacement_capture",
            "2026-12-19T02:00:08Z [WARN] screenshot_ocr_failed",
            "2026-12-19T02:00:09Z [WARN] screenshot_ocr_failed reason=URLError",
            "2026-12-19T02:00:10Z [WARN] selection_read_failed reason=noSelection",
            "2026-12-19T02:00:11Z [WARN] translation_failed"
        ])
    }

    func testTrustedImagesKeepOnlyRecognizableSymbols() throws {
        let data = try report { body in
            var images = body["usedImages"] as? [[String: Any]] ?? []
            images[2]["uuid"] = "99999999-2222-3333-4444-555555555555"
            images[2]["path"] = "/System/Volumes/Data/Users/Shared/alice/alice.private.dylib"
            images[2]["name"] = "alice.private.dylib"
            body["usedImages"] = images
            body["threads"] = [["triggered": true, "frames": [
                ["imageIndex": 0, "imageOffset": 1, "symbol": "My Window Title"],
                ["imageIndex": 1, "imageOffset": 2, "symbol": "Secret clipboard text"],
                ["imageIndex": 0, "imageOffset": 3, "symbol": "SevenApp.main()"],
                ["imageIndex": 1, "imageOffset": 4, "symbol": "-[NSApplication run]"],
                ["imageIndex": 2, "imageOffset": 5, "symbol": "leak"]
            ]]]
            body["faultingThread"] = 0
        }
        let summary = try XCTUnwrap(CrashReportSummary.parse(data))
        XCTAssertEqual(summary.crashedThread.map(\.symbol), [nil, nil, "SevenApp.main()", "-[NSApplication run]", nil])
        XCTAssertEqual(summary.images.map(\.name), ["Seven", "AppKit", "?"])
        for marker in ["My Window Title", "Secret clipboard text", "alice", "leak"] {
            XCTAssertFalse(summary.text.contains(marker), "crash summary leaks \(marker)")
        }
    }

    func testCrashPromptFindsARecentCrashOfALongRunningLaunch() throws {
        let reports = directory.appending(path: "Reports")
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let now = try XCTUnwrap(CrashReportSummary.date("2026-12-19 10:05:00.2500 +0800"))
        let launched = try XCTUnwrap(CrashReportSummary.date("2026-12-04 10:00:00.5000 +0800"))
        let launch = CrashPrompt.Launch(pid: 4242, launched: launched)
        let file = reports.appending(path: "Seven-recent.ips")
        try report(launched: "2026-12-04 10:00:00.5000 +0800", captured: "2026-12-19 10:04:00.0000 +0800").write(to: file)
        XCTAssertNotNil(CrashPrompt.matchingCrash(of: launch, bundleIdentifier: "com.crissun.seven", now: now, directories: [reports]),
                        "the app ran for 15 days and just crashed")

        try FileManager.default.removeItem(at: file)
        try report(launched: "2026-12-04 10:00:00.5000 +0800", captured: "2026-12-04 11:00:00.0000 +0800")
            .write(to: reports.appending(path: "Seven-old.ips"))
        XCTAssertNil(CrashPrompt.matchingCrash(of: launch, bundleIdentifier: "com.crissun.seven", now: now, directories: [reports]),
                     "a crash older than the export window is not offered")
    }

    func testPromptedCrashIsKeptInAnExportThatIsOtherwiseFull() throws {
        let reports = directory.appending(path: "Reports")
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        try report(pid: 4242, captured: "2026-12-19 10:00:01.0000 +0800").write(to: reports.appending(path: "Seven-a.ips"))
        for index in 1...5 {
            try report(pid: 5000 + index, captured: "2026-12-19 10:0\(index):30.0000 +0800")
                .write(to: reports.appending(path: "Seven-\(index).ips"))
        }
        let since = try XCTUnwrap(CrashReportSummary.date("2026-12-01 00:00:00 +0800"))
        let all = CrashReportCollection.load(bundleIdentifier: "com.crissun.seven", since: since, limit: .max, directories: [reports])
        let prompted = try XCTUnwrap(all.reports.first { $0.pid == 4242 })
        let exported = CrashReportCollection.load(
            bundleIdentifier: "com.crissun.seven", since: since, including: prompted, directories: [reports]
        )
        XCTAssertEqual(exported.reports.count, 5)
        XCTAssertTrue(exported.reports.contains(prompted))
        XCTAssertEqual(exported.reports.map(\.pid), [5005, 5004, 5003, 5002, 4242], "newest first, the prompted crash in place of the oldest")
    }

    func testServiceSummaryDistinguishesUnmigratedLegacySettings() throws {
        let suite = "SevenTests.DiagnosticServices.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(DiagnosticEnvironment.translationServices(in: store), "not set up (defaults)")
        defaults.set(false, forKey: "googleEnabled")
        XCTAssertEqual(DiagnosticEnvironment.translationServices(in: store), "not migrated yet (legacy settings)")
        XCTAssertNil(defaults.object(forKey: "serviceInstances.v2"), "reading the summary never migrates")
        store.serviceInstances = []
        XCTAssertEqual(DiagnosticEnvironment.translationServices(in: store), "none")
    }
}
