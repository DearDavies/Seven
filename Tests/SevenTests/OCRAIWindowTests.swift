import AppKit
import XCTest
@testable import Seven

private actor HeldAITranscription: TextRecognizing {
    private var continuation: CheckedContinuation<RecognizedOCRText, Error>?
    private(set) var started = false
    private(set) var returnedAfterCancellation = false

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        started = true
        let result = try await withCheckedThrowingContinuation { continuation = $0 }
        returnedAfterCancellation = Task.isCancelled
        return result
    }

    func finish(_ text: String) {
        continuation?.resume(returning: .init(text: text, averageConfidence: 0))
        continuation = nil
    }

    func fail() {
        continuation?.resume(throwing: TranslationError.malformed)
        continuation = nil
    }
}

private struct FixedLocalTranscription: TextRecognizing {
    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        .init(text: "Local result", averageConfidence: 1)
    }
}

@MainActor final class OCRAIWindowTests: XCTestCase {
    func testChoosingServiceStartsAIAndLayoutSwitchesPreserveExactTranscription() async throws {
        let controller = try makeController()
        defer { controller.dispose() }
        let service = HeldAITranscription()
        var loads = 0
        controller.aiServices = {
            [OCRAIService(name: "Fixture", host: "example.invalid") {
                loads += 1
                return service
            }]
        }
        let menu = controller.aiServiceMenu()
        XCTAssertEqual(loads, 0)
        XCTAssertFalse(controller.isRecognizing)
        try choose("Fixture", in: menu)
        XCTAssertEqual(loads, 1)
        try await waitForStart(service)
        XCTAssertEqual(controller.textView.string, "Current result")

        let code = "    first <- 1\n    second <- 2\n\n" + #"    grep("\\s+", input)"# + "\n"
        await service.finish(code)
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, code)
        controller.applyLayout(.lines)
        XCTAssertEqual(controller.textView.string, code)
        controller.applyLayout(.merged)
        XCTAssertNotEqual(controller.textView.string, code)
        controller.applyLayout(.smart)
        XCTAssertEqual(controller.textView.string, code)
    }

    func testAIErrorShowsStatusAndPreservesExistingText() async throws {
        let controller = try makeController()
        defer { controller.dispose() }
        let service = HeldAITranscription()
        controller.aiServices = { [choice("Fixture", service)] }
        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(service)
        await service.fail()
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, "Current result")
        let view = try XCTUnwrap(controller.window?.contentView)
        XCTAssertTrue(screenshotDescendants(of: view).compactMap { $0 as? NSTextField }
            .contains { $0.stringValue == L10n.text("ocr.aiFailed") && !$0.isHiddenOrHasHiddenAncestor })
    }

    func testReselectionThenLocalLanguageInvalidatesBothEarlierAIResults() async throws {
        let controller = try makeController()
        defer { controller.dispose() }
        let earlier = HeldAITranscription(), later = HeldAITranscription()
        controller.aiServices = { [choice("Earlier", earlier), choice("Later", later)] }

        try choose("Earlier", in: controller.aiServiceMenu())
        try await waitForStart(earlier)
        try choose("Later", in: controller.aiServiceMenu())
        try await waitForStart(later)
        await earlier.finish("Obsolete earlier result")
        try await waitForCancellation(earlier)
        XCTAssertEqual(controller.textView.string, "Current result")

        controller.selectLanguage("en-US")
        try await waitForFinish(controller)
        await later.finish("Obsolete later result")
        try await waitForCancellation(later)
        XCTAssertEqual(controller.textView.string, "Local result")
    }

    func testCloseCancelsAIAndIgnoresLateResult() async throws {
        let controller = try makeController()
        defer { controller.dispose() }
        let service = HeldAITranscription()
        controller.aiServices = { [choice("Fixture", service)] }
        controller.showWindow(nil)
        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(service)

        controller.close()
        XCTAssertFalse(controller.isRecognizing)
        await service.finish("Obsolete result")
        try await waitForCancellation(service)
        XCTAssertEqual(controller.textView.string, "Current result")
        XCTAssertFalse(controller.window?.isVisible == true)
    }

    private func makeController() throws -> ScreenshotOCRWindowController {
        _ = NSApplication.shared
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 24, height: 16))
        return ScreenshotOCRWindowController(image: image, result: .init(text: "Current result", averageConfidence: 1),
                                              recognizer: FixedLocalTranscription(), defaults: nil, supportedLanguages: ["en-US"])
    }

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.item(withTitle: title))
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
    }

    private func waitForStart(_ service: HeldAITranscription) async throws {
        for _ in 0..<100 {
            if await service.started { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Recognition did not start")
    }

    private func waitForCancellation(_ service: HeldAITranscription) async throws {
        for _ in 0..<100 {
            if await service.returnedAfterCancellation { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Recognition did not observe cancellation")
    }

    private func waitForFinish(_ controller: ScreenshotOCRWindowController) async throws {
        for _ in 0..<100 where controller.isRecognizing {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(controller.isRecognizing)
    }
}

@MainActor private func choice(_ name: String, _ recognizer: any TextRecognizing) -> OCRAIService {
    OCRAIService(name: name, host: "example.invalid") { recognizer }
}
