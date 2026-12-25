import Foundation

/// Logs when an on-device recognition starts and how it ends, so an exported log shows a recognition that never came back.
/// Only counts, durations, confidence and error types are written, never recognized text.
struct OCRRecognitionLog: Sendable {
    enum Entry: String, Sendable {
        case translation = "screenshot_ocr", window = "window_ocr", silent = "silent_ocr"
    }
    var logger: any DiagnosticLogging
    let entry: Entry

    @MainActor
    func measure(_ recognize: @MainActor () async throws -> RecognizedOCRText) async throws -> RecognizedOCRText {
        await logger.record(.info, "\(entry.rawValue)_started", metadata: [:])
        let started = ProcessInfo.processInfo.systemUptime
        func elapsed() -> String { String(Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)) }
        do {
            let result = try await recognize()
            try Task.checkCancellation()
            await logger.record(.info, "\(entry.rawValue)_succeeded", metadata: [
                "characters": String(result.text.count),
                "confidence": String(format: "%.3f", result.averageConfidence),
                "elapsed_ms": elapsed()
            ])
            return result
        } catch {
            if Task.isCancelled {
                await logger.record(.info, "\(entry.rawValue)_cancelled", metadata: ["elapsed_ms": elapsed()])
            } else {
                await logger.record(.warning, "\(entry.rawValue)_failed", metadata: [
                    "reason": String(describing: type(of: error)), "elapsed_ms": elapsed()
                ])
            }
            throw error
        }
    }
}
