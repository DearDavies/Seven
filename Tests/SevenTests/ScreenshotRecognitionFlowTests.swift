import AppKit
import XCTest
@testable import Seven

private actor RecordingLogger: DiagnosticLogging {
    nonisolated let fileURL = URL(filePath: "/dev/null", directoryHint: .checkFileSystem)
    private(set) var lines: [(event: String, metadata: [String: String])] = []
    func record(_ level: DiagnosticLevel, _ event: String, metadata: [String: String]) async { lines.append((event, metadata)) }
    func contents() async -> String { "" }
    func clear() async {}
}

/// The panel opens before a framed screenshot is recognized; these cover who may still fill it.
@MainActor final class ScreenshotRecognitionFlowTests: XCTestCase {
    private func makeModel() throws -> TranslationModel {
        let suite = "SevenTests.RecognitionFlow." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return TranslationModel(settings: SettingsStore(defaults: defaults))
    }

    func testRecognizedTextReplacesThePendingState() throws {
        let model = try makeModel()
        var dismissals = 0
        model.onScreenshotRecognitionDismissed = { dismissals += 1 }
        model.updateInput("previous")
        model.beginScreenshotRecognition()
        XCTAssertTrue(model.isRecognizingScreenshot)
        XCTAssertEqual(model.input, "")
        model.prepareScreenshotText("recognized")
        XCTAssertFalse(model.isRecognizingScreenshot)
        XCTAssertEqual(model.input, "recognized")

        model.beginScreenshotRecognition()
        model.presentScreenshotError(.noText)
        XCTAssertFalse(model.isRecognizingScreenshot)
        XCTAssertNotNil(model.issue)
        XCTAssertEqual(dismissals, 0)
    }

    func testHidingOrTypingAbandonsThePendingRecognitionOnce() throws {
        for abandon in [{ $0.hide() }, { $0.updateInput("typed") }, { $0.clear() }] as [(TranslationModel) -> Void] {
            let model = try makeModel()
            var dismissals = 0
            model.onScreenshotRecognitionDismissed = { dismissals += 1 }
            model.beginScreenshotRecognition()
            abandon(model); model.hide()
            XCTAssertFalse(model.isRecognizingScreenshot)
            XCTAssertEqual(dismissals, 1)
        }
    }

    func testLogShowsStartAndOutcomeWithoutRecognizedText() async throws {
        struct Failure: Error {}
        let logger = RecordingLogger()
        let log = OCRRecognitionLog(logger: logger, entry: .window)
        _ = try await log.measure { .init(text: "private words", averageConfidence: 0.5) }
        do { _ = try await log.measure { throw Failure() }; XCTFail("应抛出错误") } catch {}
        let cancelled = Task { try await log.measure { .init(text: "late", averageConfidence: 1) } }
        cancelled.cancel()
        _ = await cancelled.result

        let lines = await logger.lines
        XCTAssertEqual(lines.map(\.event), ["window_ocr_started", "window_ocr_succeeded", "window_ocr_started", "window_ocr_failed",
                                            "window_ocr_started", "window_ocr_cancelled"])
        XCTAssertEqual(lines[1].metadata["characters"], "13")
        for index in [1, 3, 5] { XCTAssertNotNil(lines[index].metadata["elapsed_ms"].flatMap(Int.init)) }
        XCTAssertFalse(lines.contains { $0.metadata.values.contains { $0.contains("private") || $0.contains("late") } })
    }
}
