import AppKit
import XCTest
@testable import Seven

@MainActor
final class StreamingResultTextViewLifetimeTests: XCTestCase {
    func testDefaultAndFrameInitializersReleaseStreamingBuffers() throws {
        let fixtureKey = "SEVEN_TEST_STREAMING_TEXT_LIFETIME_READY"
        if let readyPath = ProcessInfo.processInfo.environment[fixtureKey] {
            _ = NSApplication.shared
            for _ in 0..<4 {
                autoreleasepool {
                    let frame = NSRect(x: 0, y: 0, width: 240, height: 80)
                    for view in [StreamingResultTextView(), StreamingResultTextView(frame: frame)] {
                        XCTAssertNotNil(view.textStorage)
                    }
                }
            }
            try String(ProcessInfo.processInfo.processIdentifier).write(
                to: URL(fileURLWithPath: readyPath), atomically: true, encoding: .utf8
            )
            // Keep the fixture alive until the parent finishes scanning its heap.
            _ = FileHandle.standardInput.readData(ofLength: 1)
            return
        }

        // Scan an isolated XCTest process so allocations from other tests cannot affect this check.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ready = directory.appendingPathComponent("ready")

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        fixture.arguments = [
            "xctest", "-XCTest",
            "SevenTests.StreamingResultTextViewLifetimeTests/testDefaultAndFrameInitializersReleaseStreamingBuffers",
            Bundle(for: Self.self).bundlePath
        ]
        fixture.environment = ProcessInfo.processInfo.environment.merging([
            fixtureKey: ready.path, "MallocStackLogging": "lite"
        ]) { _, fixture in fixture }
        let input = Pipe()
        let output = Pipe()
        fixture.standardInput = input
        fixture.standardOutput = output
        fixture.standardError = output
        try fixture.run()
        defer {
            if fixture.isRunning {
                fixture.terminate()
                fixture.waitUntilExit()
            }
        }

        let deadline = Date.now.addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready.path), fixture.isRunning, Date.now < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let pid = try String(contentsOf: ready, encoding: .utf8)
        let scanner = Process()
        scanner.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        scanner.arguments = ["leaks", "--fullStacks", "--noContent", pid]
        let reportPipe = Pipe()
        scanner.standardOutput = reportPipe
        scanner.standardError = reportPipe
        try scanner.run()
        let report = String(decoding: reportPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        scanner.waitUntilExit()
        try input.fileHandleForWriting.close()
        let fixtureReport = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        fixture.waitUntilExit()

        XCTAssertEqual(fixture.terminationStatus, 0, fixtureReport)
        XCTAssertTrue([0, 1].contains(scanner.terminationStatus), report)
        XCTAssertTrue(report.contains("total leaked bytes"), report)
        XCTAssertFalse(
            report.contains("StreamingResultTextView.init(frame:"),
            "A streaming text view initializer left an unreachable allocation.\n\(report)"
        )
    }
}
