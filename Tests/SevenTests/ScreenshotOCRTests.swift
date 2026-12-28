import AppKit
import XCTest
@testable import Seven

private actor HeldScreenshotRecognizer: TextRecognizing {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private(set) var returnedWhileCancelled = false
    func recognizeText(in image: CGImage) async throws -> RecognizedOCRText {
        started = true
        await withCheckedContinuation { continuation = $0 }
        returnedWhileCancelled = Task.isCancelled
        return RecognizedOCRText(text: "late result", averageConfidence: 1)
    }
    func release() { continuation?.resume(); continuation = nil }
}

@MainActor final class ScreenshotOCRTests: XCTestCase {
    private func fixture() throws -> NSImage {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let image = NSImage(size: NSSize(width: 2, height: 2)); image.addRepresentation(bitmap)
        return image
    }

    func testOCRPreferencesDefaultOnAndHonorExplicitOff() throws {
        let suite = "SevenTests.OCRPreferences." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for preference in [OCRPreferences.recognizeQR, .autoCopyResult, .selectOriginalText] {
            XCTAssertTrue(preference.isEnabled(in: defaults))
            defaults.set(false, forKey: preference.rawValue)
            XCTAssertFalse(preference.isEnabled(in: defaults))
        }
    }

    func testDisabledQRPreferenceSkipsPreflightAndFallsThroughToTextRecognition() async throws {
        let suite = "SevenTests.OCRQRPreference." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let blank = try recognitionRaster(width: 480, height: 240)
        let enabled = ScreenshotImageTextRecognizer(prioritizesQRCode: OCRPreferences.recognizeQR.isEnabled(in: defaults),
                                                   detectQRCodes: { _ in ["fixture QR"] })
        let result = try await enabled.recognizeText(in: blank)
        XCTAssertEqual(result.text, "fixture QR")
        defaults.set(false, forKey: OCRPreferences.recognizeQR.rawValue)
        let disabled = ScreenshotImageTextRecognizer(prioritizesQRCode: OCRPreferences.recognizeQR.isEnabled(in: defaults),
                                                    worker: OCRWorkerClient.testing,
                                                    detectQRCodes: { _ in
            XCTFail("Disabled QR recognition must not start the detector.")
            return ["fixture QR"]
        })
        do {
            _ = try await disabled.recognizeText(in: blank)
            XCTFail("A textless image should produce no result when QR detection is disabled.")
        } catch {
            XCTAssertEqual(error as? ScreenshotTranslationError, .noText)
        }
    }

    func testEmptyOCRWindowUsesThemeInkAfterAsyncRecognition() async throws {
        _ = NSApplication.shared
        let theme = ThemeManager.shared
        let previousMode = theme.appearanceMode
        let storedMode = UserDefaults.standard.object(forKey: AppearanceMode.storageKey)
        theme.selectAppearanceMode(.dark)
        XCTAssertEqual(theme.palette.variant, .dark)
        defer {
            theme.selectAppearanceMode(previousMode)
            UserDefaults.standard.set(storedMode, forKey: AppearanceMode.storageKey)
        }

        let recognizer = HeldScreenshotRecognizer()
        let controller = ScreenshotOCRWindowController(
            image: try fixture(), recognizer: recognizer, defaults: nil, copy: { _ in true })
        defer { controller.close() }
        XCTAssertEqual(controller.textView.textStorage?.length, 0)
        for _ in 0..<100 where !(await recognizer.started) { try await Task.sleep(for: .milliseconds(5)) }
        await recognizer.release()
        for _ in 0..<100 where controller.isRecognizing { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.textView.string, "late result")
        let storage = try XCTUnwrap(controller.textView.textStorage)
        XCTAssertGreaterThan(storage.length, 0)
        guard storage.length > 0 else { return }
        XCTAssertEqual(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, theme.palette.ink)
        XCTAssertEqual(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, controller.textView.font)
        XCTAssertEqual(controller.textView.typingAttributes[.foregroundColor] as? NSColor, theme.palette.ink)
    }

    func testOpeningLocalImageForEditingHidesOnlyTheUnpinnedOCRWindow() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        try XCTUnwrap(fixture().tiffRepresentation).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for pinned in [false, true] {
            let delegate = AppDelegate()
            let ocr = ScreenshotOCRWindowController(defaults: nil, copy: { _ in true })
            defer { ocr.close() }
            if pinned { ocr.togglePin() }
            ocr.showWindow(nil)
            delegate.ocrWindowController = ocr
            delegate.openImageFiles([url], forOCR: false)
            let editor = try XCTUnwrap(delegate.screenshotEditors.first)
            defer { editor.close() }
            XCTAssertTrue(editor.window?.isVisible == true)
            XCTAssertEqual(ocr.window?.isVisible, pinned)
        }
    }

    func testClosingOCRWindowCancelsRecognitionAndDiscardsItsLateResult() async throws {
        _ = NSApplication.shared
        for closeNatively in [false, true] {
            let recognizer = HeldScreenshotRecognizer()
            let controller = ScreenshotOCRWindowController(image: try fixture(), recognizer: recognizer, defaults: nil, copy: { _ in true })
            defer { controller.close() }
            if closeNatively { controller.showWindow(nil) }
            for _ in 0..<100 where !(await recognizer.started) { try await Task.sleep(for: .milliseconds(5)) }
            let started = await recognizer.started
            XCTAssertTrue(started, "native close: \(closeNatively)")

            if closeNatively {
                try XCTUnwrap(controller.window).performClose(nil)
            } else {
                controller.close()
            }
            await recognizer.release()
            for _ in 0..<100 where !(await recognizer.returnedWhileCancelled) { try await Task.sleep(for: .milliseconds(5)) }
            let cancelled = await recognizer.returnedWhileCancelled
            XCTAssertTrue(cancelled, "native close: \(closeNatively)")
            XCTAssertFalse(controller.isRecognizing)
            XCTAssertEqual(controller.textView.string, "")
            XCTAssertNil(controller.imagePreview?.image)
        }
    }

    func testCloseButtonClearsAppDelegateSessionAndReopensBlankUnpinnedWindow() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let affectedKeys = [OCRWindowPreferences.frame, OCRWindowPreferences.splitRatio, "serviceInstances.v2", OCRPreferences.autoCopyResult.rawValue]
        let originalValues = affectedKeys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(affectedKeys, originalValues) { defaults.set(value, forKey: key) }
        }
        // Copying the results would replace what the user has on the clipboard.
        defaults.set(false, forKey: OCRPreferences.autoCopyResult.rawValue)
        let delegate = AppDelegate()
        delegate.logger = NoopDiagnosticLogger()
        delegate.showScreenshotOCR(try fixture())
        defer { delegate.ocrWindowController?.close() }
        let previous = try XCTUnwrap(delegate.ocrWindowController)
        previous.togglePin()
        previous.hide()
        XCTAssertTrue(delegate.ocrWindowController === previous)

        delegate.showScreenshotOCR(try fixture())
        let controller = try XCTUnwrap(delegate.ocrWindowController)
        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(controller === previous)
        XCTAssertTrue(controller.isPinned)
        XCTAssertNil(previous.imagePreview?.image)
        // The editor is locked while the image is still being recognized.
        controller.cancelPendingRecognition()
        controller.replaceText("edited", action: "Edit")
        XCTAssertTrue(controller.textView.undoManager?.canUndo == true)

        let button = try XCTUnwrap(window.standardWindowButton(.closeButton))
        button.performClick(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(delegate.ocrWindowController)
        XCTAssertNil(controller.imagePreview?.image)
        XCTAssertTrue(controller.textView.string.isEmpty)
        XCTAssertFalse(controller.textView.undoManager?.canUndo == true)

        delegate.openOCRWindow()
        let reopened = try XCTUnwrap(delegate.ocrWindowController)
        XCTAssertFalse(reopened === controller)
        XCTAssertFalse(reopened.isPinned)
        XCTAssertEqual(reopened.window?.level, .normal)
        XCTAssertEqual(reopened.window?.frame, window.frame)
        XCTAssertTrue(reopened.textView.string.isEmpty)
        XCTAssertFalse(reopened.textView.undoManager?.canUndo == true)
        XCTAssertNil(reopened.imagePreview)
    }

    func testClosingHiddenOCRCancelsPendingCompression() async throws {
        _ = NSApplication.shared
        let controller = ScreenshotOCRWindowController(
            image: try fixture(), result: .init(text: "result", averageConfidence: 1), defaults: nil, copy: { _ in true }
        )
        controller.showWindow(nil)
        controller.dismissForOutsideClick(nil)
        let compression = try XCTUnwrap(controller.compressionTask)
        XCTAssertFalse(compression.isCancelled)

        controller.close()
        XCTAssertTrue(compression.isCancelled)
        await compression.value
        XCTAssertNil(controller.compressionTask)
        XCTAssertNil(controller.imagePreview?.image)
    }

    func testAlreadyCancelledRecognitionReturnsCancellationWithoutStartingWork() async throws {
        let image = try fixture()
        var rect = CGRect(origin: .zero, size: image.size)
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        let task = Task { try await ScreenshotImageTextRecognizer(worker: OCRWorkerClient.testing).recognizeText(in: cg) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("已取消任务不应开始二维码或文字识别")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testSmallOCRRasterDoublesBothAxesAndPreservesTransparencyAndColorSpace() throws {
        let source = try recognitionRaster(width: 320, height: 190)
        let bitmap = ScreenshotImageTextRecognizer.imageForRecognition(source)
        XCTAssertEqual(bitmap.width, 640)
        XCTAssertEqual(bitmap.height, 380)
        XCTAssertEqual(bitmap.colorSpace?.name, source.colorSpace?.name)

        let pixels = NSBitmapImageRep(cgImage: bitmap)
        XCTAssertEqual(pixels.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        let center = try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2))
        XCTAssertEqual(center.alphaComponent, 1)
    }

    func testOCRUsesOriginalSamplesForTallAndWideRasters() throws {
        for size in [(width: 440, height: 440), (width: 705, height: 100)] {
            let source = try recognitionRaster(width: size.width, height: size.height)
            XCTAssertTrue(ScreenshotImageTextRecognizer.imageForRecognition(source) === source)
        }
    }

    private func recognitionRaster(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return try XCTUnwrap(context.makeImage())
    }
}

extension ScreenshotOCRTests {
    func testHiddenLargeOCRReleasesOriginalAndRestoresSameImageAndEdits() async throws {
        _ = NSApplication.shared
        weak var original: NSImage?
        var expectedPixel: [UInt8] = []
        let recognizer = HeldScreenshotRecognizer()
        let controller = try autoreleasepool {
            let size = NSSize(width: 2100, height: 1800)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            let raster = try XCTUnwrap(context.makeImage())
            expectedPixel = Array((try XCTUnwrap(raster.dataProvider?.data) as Data).prefix(4))
            let image = NSImage(cgImage: raster, size: size)
            original = image
            return ScreenshotOCRWindowController(image: image, result: .init(text: "before", averageConfidence: 1),
                                                 recognizer: recognizer, defaults: nil, supportedLanguages: ["en"], copy: { _ in true })
        }
        defer { controller.close() }
        controller.showWindow(nil)
        controller.replaceText("edited", action: "编辑")
        controller.hide()
        for _ in 0..<60 where original != nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(original, "已收起的可压缩原图不应继续持有展开的像素")
        controller.showWindow(nil)
        controller.toggleOriginal()
        let restoredImage = try XCTUnwrap(controller.imagePreview?.image)
        let restored = try XCTUnwrap(restoredImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(restored.width, 2100)
        XCTAssertEqual(restored.height, 1800)
        XCTAssertEqual(restored.colorSpace?.name, CGColorSpace.displayP3)
        let restoredPixel = try XCTUnwrap(restored.dataProvider?.data) as Data
        XCTAssertEqual(Array(restoredPixel.prefix(4)), expectedPixel)
        XCTAssertEqual(controller.textView.string, "edited")
        controller.textView.undoManager?.undo()
        XCTAssertEqual(controller.textView.string, "before")
        controller.toggleOriginal()
        controller.hide()
        controller.showWindow(nil)
        XCTAssertTrue(controller.imagePreview?.image === restoredImage, "快速重开保留已解码的图片")
        controller.hide()
        for _ in 0..<60 where controller.imagePreview?.image != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(controller.imagePreview?.image)
        controller.showWindow(nil)
        XCTAssertNil(controller.imagePreview?.image, "文字栏重开不需要解码原图")
        controller.selectLanguage("en")
        for _ in 0..<100 where !(await recognizer.started) { try await Task.sleep(for: .milliseconds(5)) }
        let started = await recognizer.started
        XCTAssertTrue(started)
        await recognizer.release()
        for _ in 0..<100 where controller.isRecognizing { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.textView.string, "late result")
    }

    func testHidingWhileRecognizingRetainsResultWithoutShowingWindowAndCanReopen() async throws {
        let recognizer = HeldScreenshotRecognizer()
        let controller = ScreenshotOCRWindowController(image: try fixture(), recognizer: recognizer, defaults: nil, copy: { _ in true })
        defer { controller.close() }
        controller.showWindow(nil)
        for _ in 0..<100 where !(await recognizer.started) { try await Task.sleep(for: .milliseconds(5)) }
        controller.hide()
        XCTAssertFalse(controller.window?.isVisible == true)
        await recognizer.release()
        for _ in 0..<100 where controller.isRecognizing { try await Task.sleep(for: .milliseconds(5)) }
        let wasCancelled = await recognizer.returnedWhileCancelled
        XCTAssertFalse(wasCancelled)
        XCTAssertEqual(controller.textView.string, "late result")
        XCTAssertFalse(controller.window?.isVisible == true, "隐藏时完成识别不能自己弹出")
        controller.showWindow(nil)
        XCTAssertTrue(controller.window?.isVisible == true)
        XCTAssertEqual(controller.textView.string, "late result")
    }
}
