import AppKit
import XCTest
@testable import Seven

private actor HeldAITranscription: TextRecognizing {
    private var continuation: CheckedContinuation<RecognizedOCRText, Error>?
    private(set) var invocations = 0
    var started: Bool { continuation != nil }
    private(set) var returnedAfterCancellation = false

    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        invocations += 1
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
    func testOnlyCompletedDisplayedRecognitionAutoCopiesFormattedText() async throws {
        let suite = "SevenTests.OCRAutoCopy." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var copied: [String] = []
        let controller = try makeController(defaults: defaults, copy: { copied.append($0); return true })
        defer { controller.close() }
        let local = L10n.text("ocr.localResult")
        let ai = HeldAITranscription()
        let config = choice("Fixture", ai)
        controller.aiServices = { [config] }

        XCTAssertTrue(copied.isEmpty)
        defaults.set("en-US", forKey: OCRRecognitionLanguages.preferenceKey)
        controller.selectLanguage("en-US")
        try await waitForFinish(controller)
        XCTAssertEqual(copied, ["Local result"])

        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(ai)
        XCTAssertEqual(copied.count, 1)
        await ai.finish("First line\nSecond line")
        try await waitForFinish(controller)
        XCTAssertEqual(copied, ["Local result", controller.textView.string])
        controller.applyLayout(.merged)
        XCTAssertEqual(copied.count, 2)
        try choose(L10n.text("recognizeAgain"), in: controller.aiServiceMenu())
        try await waitForStart(ai)
        await ai.finish("New first line\nNew second line")
        try await waitForFinish(controller)
        XCTAssertEqual(copied.count, 3)
        XCTAssertEqual(copied.last, "New first line New second line")
        try choose(local, in: controller.aiServiceMenu())
        XCTAssertEqual(copied.count, 3, "Switching to a cached result must not write it to the clipboard.")

        defaults.set(false, forKey: OCRPreferences.autoCopyResult.rawValue)
        defaults.set(LanguageCatalog.automatic, forKey: OCRRecognitionLanguages.preferenceKey)
        controller.selectLanguage(LanguageCatalog.automatic)
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, "Local result")
        XCTAssertEqual(copied.count, 3)
    }

    func testFailedAndCancelledRecognitionDoNotAutoCopy() async throws {
        var copied: [String] = []
        let controller = try makeController(copy: { copied.append($0); return true })
        defer { controller.close() }
        let failed = HeldAITranscription()
        let cancelled = HeldAITranscription()
        let configured = [choice("Fail", failed), choice("Cancel", cancelled)]
        controller.aiServices = { configured }

        try choose("Fail", in: controller.aiServiceMenu())
        try await waitForStart(failed)
        await failed.fail()
        try await waitForFinish(controller)
        XCTAssertTrue(copied.isEmpty)

        try choose("Cancel", in: controller.aiServiceMenu())
        try await waitForStart(cancelled)
        controller.close()
        await cancelled.finish("Late")
        try await waitForCancellation(cancelled)
        XCTAssertTrue(copied.isEmpty)
    }

    func testChoosingServiceStartsAIAndLayoutSwitchesPreserveExactTranscription() async throws {
        let controller = try makeController()
        defer { controller.close() }
        let service = HeldAITranscription()
        var loads = 0
        let item = OCRAIService(name: "Fixture", host: "example.invalid") {
            loads += 1
            return service
        }
        controller.aiServices = { [item] }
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
        let controller = try makeController(failureFeedbackDuration: .milliseconds(250))
        defer { controller.close() }
        let service = HeldAITranscription()
        let item = choice("Fixture", service)
        controller.aiServices = { [item] }
        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(service)
        await service.fail()
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, "Current result")
        let view = try XCTUnwrap(controller.window?.contentView)
        let status = try XCTUnwrap(screenshotDescendants(of: view).compactMap { $0 as? NSTextField }
            .first { $0.stringValue == L10n.text("ocr.aiFailed") && !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertEqual(status.textColor, ThemeManager.shared.palette.error)
        for _ in 0..<100 where !status.isHiddenOrHasHiddenAncestor {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(status.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(controller.textView.string, "Current result")
    }

    func testEachAIServiceKeepsItsOwnCacheAndRerunRefreshesOnlyCurrentSource() async throws {
        let controller = try makeController()
        defer { controller.close() }
        let first = HeldAITranscription(), second = HeldAITranscription()
        let firstItem = choice("First", first), secondItem = choice("Second", second)
        controller.aiServices = { [firstItem, secondItem] }
        try choose("First", in: controller.aiServiceMenu())
        try await waitForStart(first)
        await first.finish("First original")
        try await waitForFinish(controller)
        try choose("Second", in: controller.aiServiceMenu())
        try await waitForStart(second)
        await second.finish("Second original")
        try await waitForFinish(controller)
        let menu = controller.aiServiceMenu()
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       [L10n.text("ocr.localResult"), "First", "Second", L10n.text("recognizeAgain")])
        XCTAssertEqual(menu.item(withTitle: "Second")?.state, .on)
        try choose("First", in: menu)
        XCTAssertEqual(controller.textView.string, "First original")
        XCTAssertFalse(controller.isRecognizing)
        let callsBeforeRerun = await first.invocations
        XCTAssertEqual(callsBeforeRerun, 1)

        try choose(L10n.text("recognizeAgain"), in: controller.aiServiceMenu())
        try await waitForStart(first)
        XCTAssertEqual(controller.textView.string, "First original")
        await first.finish("First updated")
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, "First updated")
        try choose("Second", in: controller.aiServiceMenu())
        XCTAssertEqual(controller.textView.string, "Second original")
        let callsAfterSwitch = await second.invocations
        XCTAssertEqual(callsAfterSwitch, 1)
    }

    func testChangedConfigurationInvalidatesCacheAndRejectsOldMenu() async throws {
        let controller = try makeController()
        defer { controller.close() }
        let first = HeldAITranscription(), second = HeldAITranscription()
        let id = UUID()
        func item(model: String, worker: HeldAITranscription) -> OCRAIService {
            OCRAIService(id: id, name: "Fixture", host: "fixture.invalid",
                identity: .init(ServiceConfiguration(endpoint: "https://fixture.invalid/v1/chat/completions", model: model))) { worker }
        }
        var selected = item(model: "old", worker: first)
        controller.aiServices = { [selected] }
        let oldMenu = controller.aiServiceMenu()
        try choose("Fixture", in: oldMenu)
        try await waitForStart(first)
        await first.finish("Old result")
        try await waitForFinish(controller)
        selected = item(model: "new", worker: second)
        try choose("Fixture", in: oldMenu)
        XCTAssertFalse(controller.isRecognizing)
        try choose("Fixture", in: controller.aiServiceMenu())
        XCTAssertTrue(controller.isRecognizing)
        try await waitForStart(second)
        await second.finish("New result")
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, "New result")
    }

    func testCloseCancelsAIAndIgnoresLateResult() async throws {
        let controller = try makeController()
        defer { controller.close() }
        let service = HeldAITranscription()
        let item = choice("Fixture", service)
        controller.aiServices = { [item] }
        controller.showWindow(nil)
        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(service)

        controller.hide()
        XCTAssertFalse(controller.isRecognizing)
        await service.finish("Obsolete result")
        try await waitForCancellation(service)
        XCTAssertEqual(controller.textView.string, "Current result")
        XCTAssertFalse(controller.window?.isVisible == true)
    }

    func testCachedResultsSwitchWithoutSendingAndUndoRestoresEditedAISource() async throws {
        let controller = try makeController()
        defer { controller.close() }
        let worker = HeldAITranscription()
        let service = choice("Fixture", worker)
        var requests = 0
        controller.aiServices = { [OCRAIService(id: service.id, name: service.name, host: service.host) {
            requests += 1
            return worker
        }] }
        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(worker)
        await worker.finish("Remote result")
        try await waitForFinish(controller)

        let undo = try XCTUnwrap(controller.textView.undoManager)
        undo.removeAllActions()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        controller.replaceText("Edited remote", action: "Edit")
        undo.endUndoGrouping()
        XCTAssertEqual(controller.aiServiceMenu().item(withTitle: "Fixture")?.state, .on)
        undo.beginUndoGrouping()
        try choose(L10n.text("ocr.localResult"), in: controller.aiServiceMenu())
        undo.endUndoGrouping()
        XCTAssertEqual(controller.textView.string, "Current result")
        XCTAssertFalse(controller.isRecognizing)
        undo.undo()
        XCTAssertEqual(controller.textView.string, "Edited remote")
        XCTAssertEqual(controller.aiServiceMenu().item(withTitle: "Fixture")?.state, .on)
        undo.redo()
        XCTAssertEqual(controller.textView.string, "Current result")
        undo.beginUndoGrouping()
        try choose("Fixture", in: controller.aiServiceMenu())
        undo.endUndoGrouping()
        XCTAssertEqual(controller.textView.string, "Remote result")
        XCTAssertEqual(requests, 1)
        controller.showWindow(nil)
        controller.close()
        XCTAssertTrue(controller.textView.string.isEmpty)
        XCTAssertFalse(controller.textView.undoManager?.canUndo == true)
        XCTAssertFalse(controller.aiServiceMenu().item(withTitle: "Fixture")?.isEnabled ?? true)
    }

    func testLocalLanguageRefreshKeepsAIDisplayedAndCachesTheNewLanguage() async throws {
        let local = HeldAITranscription()
        let controller = try makeController(recognizer: local)
        defer { controller.close() }
        let remote = HeldAITranscription()
        let service = choice("Fixture", remote)
        controller.aiServices = { [service] }
        try choose("Fixture", in: controller.aiServiceMenu())
        try await waitForStart(remote)
        await remote.finish("Remote result")
        try await waitForFinish(controller)

        controller.selectLanguage("en-US")
        try await waitForStart(local)
        XCTAssertEqual(controller.textView.string, "Remote result")
        await local.finish("Refreshed local")
        try await waitForFinish(controller)
        XCTAssertEqual(controller.textView.string, "Remote result")
        try choose(L10n.text("ocr.localResult"), in: controller.aiServiceMenu())
        XCTAssertEqual(controller.textView.string, "Refreshed local")

    }

    func testEmptyResultCannotOpenLayoutAndOnlyLocalSourceCanOpenItsMenu() throws {
        let empty = ScreenshotOCRWindowController(defaults: nil, copy: { _ in true })
        defer { empty.close() }
        let emptyContent = try XCTUnwrap(empty.window?.contentView)
        let layout = try XCTUnwrap(screenshotDescendants(of: emptyContent).compactMap { $0 as? NSButton }
            .first { $0.accessibilityLabel() == L10n.text("layout") })
        XCTAssertFalse(layout.isEnabled)
        empty.textView.insertText("Manual transcription", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(layout.isEnabled)

        let local = try makeController()
        defer { local.close() }
        let content = try XCTUnwrap(local.window?.contentView)
        let source = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? LanguageMenuButton }
            .first { $0.accessibilityLabel() == L10n.text("ocr.source") })
        XCTAssertTrue(source.isEnabled)
        var opened = false
        local.onOpenOCRServices = { opened = true }
        try choose(L10n.text("ocr.addService"), in: local.aiServiceMenu())
        XCTAssertTrue(opened)
        XCTAssertFalse(local.isRecognizing)
        XCTAssertEqual(local.textView.string, "Current result")
    }

    func testCommandWheelChangesFontWithoutEditingAndRestoresItInNextWindow() throws {
        let suite = "OCRFontTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let seed = RecognizedOCRText(text: "Existing text", averageConfidence: 1)
        let controller = ScreenshotOCRWindowController(result: seed, defaults: defaults, copy: { _ in true })
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let initialSize = try XCTUnwrap(controller.textView.font).pointSize
        controller.textView.setSelectedRange(NSRange(location: 0, length: 8))
        controller.textView.isEditable = false

        let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: 1, wheel2: 0, wheel3: 0))
        window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: scroll)))
        XCTAssertEqual(controller.textView.font?.pointSize, initialSize)
        scroll.flags = .maskCommand
        window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: scroll)))
        let largeSize = try XCTUnwrap(controller.textView.font).pointSize
        XCTAssertGreaterThan(largeSize, initialSize)
        let storage = try XCTUnwrap(controller.textView.textStorage)
        XCTAssertEqual((storage.attribute(.font, at: storage.length - 1, effectiveRange: nil) as? NSFont)?.pointSize, largeSize)
        XCTAssertFalse(controller.textView.isEditable)
        XCTAssertEqual(controller.textView.selectedRange(), NSRange(location: 0, length: 8))
        XCTAssertEqual(controller.textView.string, seed.text)
        XCTAssertFalse(controller.textView.undoManager?.canUndo == true)

        let reopened = ScreenshotOCRWindowController(result: seed, defaults: defaults, copy: { _ in true })
        defer { reopened.close() }
        XCTAssertEqual(reopened.textView.font?.pointSize, largeSize)

        for _ in 0..<5 {
            window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: scroll)))
        }
        XCTAssertEqual(controller.textView.font?.pointSize, 18)
    }

    func testLegacyOCRFontUsesNearestSharedSettingUntilChanged() throws {
        let suite = "OCRFontTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(28, forKey: "ocr.fontSize.v1")
        let preference = ContentFontSize(defaults: defaults)
        XCTAssertEqual(preference.points, 18)
        preference.adjust(by: -1)
        XCTAssertEqual(ContentFontSize(defaults: defaults).points, 17)
    }

    func testToolbarSourceSelectorLeavesNativeCloseControlReachable() throws {
        let controller = try makeController()
        defer { controller.close() }
        let item = choice("Fixture", HeldAITranscription())
        controller.aiServices = { [item] }
        controller.showWindow(nil)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let selector = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? LanguageMenuButton }
            .first { $0.accessibilityLabel() == L10n.text("ocr.source") })
        for showOriginal in [false, true, false] {
            if showOriginal != controller.showsOriginal { controller.toggleOriginal() }
            content.layoutSubtreeIfNeeded()
            XCTAssertFalse(selector.convert(selector.bounds, to: nil).intersects(close.convert(close.bounds, to: nil)))
        }
    }

    func testExplicitLocalRerunUpdatesCacheButReselectingLocalIsInstant() async throws {
        let worker = HeldAITranscription()
        let controller = try makeController(recognizer: worker)
        defer { controller.close() }
        let localName = L10n.text("ocr.localResult")
        try choose(localName, in: controller.aiServiceMenu())
        XCTAssertFalse(controller.isRecognizing)
        try choose(L10n.text("recognizeAgain"), in: controller.aiServiceMenu())
        try await waitForStart(worker)
        await worker.finish("Updated local")
        try await waitForFinish(controller)
        try choose(localName, in: controller.aiServiceMenu())
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(controller.textView.string, "Updated local")
        let localCalls = await worker.invocations
        XCTAssertEqual(localCalls, 1)
    }

    func testRecognitionIsReadOnlyAndCancelKeepsTextAndRestoresEditing() async throws {
        let local = HeldAITranscription()
        let controller = try makeController(recognizer: local)
        defer { controller.close() }
        controller.showWindow(nil)
        controller.toggleOriginal()
        let content = try XCTUnwrap(controller.window?.contentView)
        let preview = try XCTUnwrap(controller.imagePreview)
        content.layoutSubtreeIfNeeded()
        let originalPreview = preview.convert(preview.bounds, to: content)

        controller.selectLanguage("en-US")
        try await waitForStart(local)
        XCTAssertFalse(controller.textView.isEditable)
        XCTAssertTrue(controller.textView.isSelectable)
        let toolbar = try XCTUnwrap(controller.window?.contentView)
        let pickers = screenshotDescendants(of: toolbar).compactMap { $0 as? LanguageMenuButton }
        for key in ["layout", "ocr.source"] {
            let picker = try XCTUnwrap(pickers.first { $0.accessibilityLabel() == L10n.text(key) })
            XCTAssertFalse(picker.isEnabled)
            XCTAssertFalse(picker.accessibilityPerformPress())
        }
        let before = try XCTUnwrap(controller.textView.font).pointSize
        let fontScroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                              wheel1: 1, wheel2: 0, wheel3: 0))
        fontScroll.flags = .maskCommand
        try XCTUnwrap(controller.window).sendEvent(try XCTUnwrap(NSEvent(cgEvent: fontScroll)))
        XCTAssertGreaterThan(try XCTUnwrap(controller.textView.font).pointSize, before)
        XCTAssertTrue(controller.isRecognizing)
        XCTAssertFalse(controller.textView.isEditable)
        controller.textView.insertText("Blocked", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(controller.textView.string, "Current result")
        XCTAssertTrue(controller.isRecognizing)

        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(preview.convert(preview.bounds, to: content), originalPreview)
        let cancel = try XCTUnwrap(screenshotDescendants(of: content).compactMap { $0 as? NSButton }
            .first { $0.title == L10n.text("cancel") && !$0.isHiddenOrHasHiddenAncestor })
        let center = cancel.convert(NSPoint(x: cancel.bounds.midX, y: cancel.bounds.midY), to: content.superview)
        let hit = content.hitTest(center)
        XCTAssertTrue(hit === cancel || hit?.isDescendant(of: cancel) == true)
        cancel.performClick(nil)
        XCTAssertTrue(controller.textView.isEditable)
        await local.finish("Late local")
        try await waitForCancellation(local)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(preview.convert(preview.bounds, to: content), originalPreview)
        XCTAssertEqual(controller.textView.string, "Current result")
    }

    private func makeController(recognizer: any TextRecognizing = FixedLocalTranscription(),
                                failureFeedbackDuration: Duration = Design.OCR.failureFeedbackDuration,
                                defaults: UserDefaults? = nil,
                                copy: @escaping (String) -> Bool = { _ in true }) throws -> ScreenshotOCRWindowController {
        _ = NSApplication.shared
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: 24, height: 16))
        return ScreenshotOCRWindowController(image: image, result: .init(text: "Current result", averageConfidence: 1),
                                              recognizer: recognizer, defaults: defaults, supportedLanguages: ["en-US"], copy: copy,
                                              failureFeedbackDuration: failureFeedbackDuration)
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
