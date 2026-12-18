import AppKit

extension AppDelegate {
    @objc func selectionTranslate() { handleSelectionHotKey() }
    @objc func translateAndReplace() {
        selectionBubbleController.dismissImmediate()
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        cancelSelectionWork(); cancelScreenshotWork()
        crashAnalytics.recordCoreFeatureUsage()
        inputReplacement.start(pid: pid)
    }
    @objc func screenshotTranslate() { startScreenshotTranslation() }

    @objc func captureScreenshot() { startImageCapture(mode: .region) }
    @objc func captureImageTranslation() { startImageCapture(mode: .region, translateImage: true) }
    @objc func captureFullScreen() { startImageCapture(mode: .fullScreen) }
    @objc func capturePreviousArea() { startImageCapture(mode: .previousArea) }

    @objc func captureLongScreenshot() {
        guard canOpenImageEntry else { return }
        inputReplacement.cancel(); cancelSelectionWork(); cancelScreenshotWork()
        let targets = screenshotRecentApplications.snapshot()
        let token = screenshotGate.begin()
        frozenScreenshotCapture.start(purpose: .scroll) { [weak self] result in
            guard let self, self.screenshotGate.finish(token) else { return }
            switch result {
            case .success:
                self.crashAnalytics.recordCoreFeatureUsage()
                if let rect = self.frozenScreenshotCapture.lastCaptureRect {
                    self.startScrollCapture(in: rect, deliveryTargets: targets)
                }
            case .failure(.cancelled): break
            case .failure(let error):
                ScreenshotCaptureErrorAlert.show(error)
            }
        }
    }

    @objc func captureScreenRecording() {
        if let activeRecording = screenRecording {
            activeRecording.handleGlobalShortcut()
            return
        }
        guard canOpenImageEntry else { return }
        inputReplacement.cancel(); cancelSelectionWork(); cancelScreenshotWork()
        let targets = screenshotRecentApplications.snapshot()
        let token = screenshotGate.begin()
        frozenScreenshotCapture.start(purpose: .record) { [weak self] result in
            guard let self, self.screenshotGate.finish(token) else { return }
            switch result {
            case .success:
                self.crashAnalytics.recordCoreFeatureUsage()
                if let rect = self.frozenScreenshotCapture.lastCaptureRect {
                    self.startScreenRecording(in: rect, deliveryTargets: targets)
                }
            case .failure(.cancelled): break
            case .failure(let error):
                ScreenshotCaptureErrorAlert.show(error)
            }
        }
    }

    private enum ImageCaptureMode { case region, fullScreen, previousArea }
    private func startImageCapture(mode: ImageCaptureMode, translateImage: Bool = false) {
        // Skip capture when a capture or editor overlay is already active to avoid capturing the overlay in the base image.
        guard canOpenImageEntry else { return }
        inputReplacement.cancel()
        cancelSelectionWork()
        cancelScreenshotWork()
        screenshotEditors.removeAll { $0.window?.isVisible != true }
        let targets = screenshotRecentApplications.snapshot()
        let completion: FrozenScreenshotCaptureCoordinator.Completion = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let image):
                self.crashAnalytics.recordCoreFeatureUsage()
                guard let context = self.frozenScreenshotCapture.lastSelectionContext else {
                    ScreenshotCaptureErrorAlert.show(.captureFailed)
                    return
                }
                let editor = ScreenshotEditorWindowController(
                    image: image, context: .selection(context),
                    overlayPanel: self.frozenScreenshotCapture.takeEditorPanel())
                self.configureScreenshotEditor(editor, source: translateImage ? .imageTranslation : .screenshot,
                                               captureRect: self.frozenScreenshotCapture.lastCaptureRect, deliveryTargets: targets)
                if translateImage { editor.beginImageTranslation() }
                self.presentScreenshotEditor(editor)
            case .failure(.cancelled): break
            case .failure(let error):
                ScreenshotCaptureErrorAlert.show(error)
            }
        }
        switch mode {
        case .region: frozenScreenshotCapture.start(usesTextSelectionGuides: translateImage, completion: completion)
        case .fullScreen: frozenScreenshotCapture.captureFullScreen(completion: completion)
        case .previousArea: frozenScreenshotCapture.capturePreviousArea(completion: completion)

        }
    }

    internal func startSelectionBubble() {
        selectionBubbleController.isSuppressed = { [weak self] in
            guard let self else { return true }
            return !self.canOpenScreenshotShelf || self.panel?.isKeyWindow == true
        }
        selectionBubbleController.onTranslate = { [weak self] selection, anchor in
            self?.translateFromSelectionBubble(selection, near: anchor)
        }
        selectionBubbleController.onOpenSettings = { [weak self] in
            self?.showTranslationSettings()
        }
        selectionBubbleController.start()
    }

    private func translateFromSelectionBubble(_ selection: SelectedText, near anchor: NSPoint) {
        inputReplacement.cancel()
        cancelScreenshotWork()
        cancelSelectionWork()
        model.cancel()
        crashAnalytics.recordCoreFeatureUsage()
        let logger = self.logger
        Task {
            await logger.record(.info, "selection_read_succeeded", metadata: [
                "characters": String(selection.text.count),
                "has_bounds": String(selection.appKitBounds != nil),
                "route": selection.route.rawValue
            ])
        }
        model.prepareSelectedText(selection.text)
        presentPanel(near: anchor, avoiding: selection.appKitBounds)
        model.translate()
    }

    internal func handleSelectionHotKey() {
        selectionBubbleController.dismissImmediate()
        inputReplacement.cancel()
        let anchor = NSEvent.mouseLocation
        let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        cancelScreenshotWork()
        cancelSelectionWork()
        model.cancel()
        let generation = selectionGate.begin()
        let selectionReader = self.selectionReader
        selectionTask = Task { [weak self, selectionReader] in
            guard let self else { return }
            do {
                let selection = try await selectionReader.readSelection(applicationPID: targetPID)
                guard selectionGate.accepts(generation), !Task.isCancelled else { return }
                await logger.record(.info, "selection_read_succeeded", metadata: [
                    "characters": String(selection.text.count),
                    "has_bounds": String(selection.appKitBounds != nil),
                    "route": selection.route.rawValue
                ])
                model.prepareSelectedText(selection.text)
                presentPanel(near: anchor, avoiding: selection.appKitBounds)
                model.translate()
                selectionGate.finish(generation)
                selectionTask = nil
            } catch is CancellationError {
                return
            } catch let error as SelectionReadError {
                guard selectionGate.accepts(generation), !Task.isCancelled else { return }
                await logger.record(.warning, "selection_read_failed", metadata: ["reason": error.diagnosticReason])
                guard !Task.isCancelled, selectionGate.finish(generation) else { return }
                selectionTask = nil
                Self.routeTranslationCaptureFailure(.selection(error), model: model) {
                    self.presentPanel(near: anchor)
                }
            } catch {
                guard selectionGate.accepts(generation), !Task.isCancelled else { return }
                await logger.record(.warning, "selection_read_failed", metadata: ["reason": "unknown"])
                Self.routeTranslationCaptureFailure(.selection(.noSelection), model: model) {
                    self.presentPanel(near: anchor)
                }
                selectionGate.finish(generation)
                selectionTask = nil
            }
        }
    }

    internal func startScreenshotTranslation() {
        guard canOpenImageEntry else { return }
        selectionBubbleController.dismissImmediate()
        inputReplacement.cancel()
        cancelSelectionWork()
        cancelScreenshotWork()
        model.cancel()
        let generation = screenshotGate.begin()
        let anchor = NSEvent.mouseLocation
        Task { await logger.record(.info, "screenshot_requested", metadata: [
            "shortcut": screenshotHotKeyManager.shortcut.displayName
        ]) }
        frozenScreenshotCapture.start(purpose: .translation) { [weak self] result in
            guard let self, screenshotGate.accepts(generation) else { return }
            switch result {
            case .success(let image):
                self.crashAnalytics.recordCoreFeatureUsage()
                screenshotTask = Task {
                    do {
                        guard let cg = ScreenshotSaving.cgImage(image) else { throw ScreenshotTranslationError.captureFailed }
                        let result = try await self.textRecognizer.recognizeText(in: cg)
                        guard self.screenshotGate.accepts(generation), !Task.isCancelled else { return }
                        await self.logger.record(.info, "screenshot_ocr_succeeded", metadata: [
                            "characters": String(result.text.count),
                            "confidence": String(format: "%.3f", result.averageConfidence)
                        ])
                        let needsReview = OCRQualityPolicy.needsReview(result)
                        self.model.prepareScreenshotText(
                            result.text,
                            needsReview: needsReview
                        )
                        self.presentPanel(near: anchor)
                        if needsReview {
                            await self.logger.record(.warning, "screenshot_ocr_needs_review", metadata: [
                                "confidence": String(format: "%.3f", result.averageConfidence)
                            ])
                        } else {
                            self.model.translate()
                        }
                    } catch let error as ScreenshotTranslationError {
                        guard self.screenshotGate.accepts(generation), !Task.isCancelled else { return }
                        await self.logger.record(.warning, "screenshot_ocr_failed", metadata: ["reason": String(describing: type(of: error))])
                        Self.routeTranslationCaptureFailure(.screenshot(error), model: self.model) {
                            self.presentPanel(near: anchor)
                        }
                    } catch {
                        guard self.screenshotGate.accepts(generation), !Task.isCancelled else { return }
                        await self.logger.record(.warning, "screenshot_ocr_failed", metadata: ["reason": String(describing: type(of: error))])
                        Self.routeTranslationCaptureFailure(.screenshot(.noText), model: self.model) {
                            self.presentPanel(near: anchor)
                        }
                    }
                    guard self.screenshotGate.finish(generation) else { return }
                    self.screenshotTask = nil
                }
            case .failure(.cancelled):
                screenshotGate.finish(generation)
                Task { await self.logger.record(.info, "screenshot_cancelled", metadata: [:]) }
            case .failure(let error):
                screenshotGate.finish(generation)
                Task { await self.logger.record(.warning, "screenshot_capture_failed", metadata: [
                    "reason": String(describing: type(of: error))
                ]) }
                Self.routeTranslationCaptureFailure(.screenshot(error), model: model) {
                    self.presentPanel(near: anchor)
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
        }
    }

    enum TranslationCaptureFailure {
        case selection(SelectionReadError)
        case screenshot(ScreenshotTranslationError)
    }

    static func routeTranslationCaptureFailure(
        _ failure: TranslationCaptureFailure,
        model: TranslationModel,
        authorize: ((PermissionGuide.Permission) -> Void)? = nil,
        presentAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse = { AppAlert.runModal($0) },
        present: () -> Void
    ) {
        switch failure {
        case .selection(.accessibilityPermission):
            AppAlert.confirmPermission(.accessibility, present: presentAlert, authorize: authorize)
            return
        case .screenshot(.permissionDenied):
            AppAlert.confirmPermission(.screenRecording, present: presentAlert, authorize: authorize)
            return
        case .screenshot(.cancelled):
            return
        case .selection(let error):
            model.presentSelectionError(error)
        case .screenshot(let error):
            model.presentScreenshotError(error)
        }
        present()
    }

    internal func cancelScreenshotWork() {
        ocrCoordinator.cancel()
        screenshotGate.invalidate()
        screenshotTask?.cancel()
        screenshotTask = nil
        frozenScreenshotCapture.cancel()
        scrollCapture?.close(); scrollCapture = nil
    }

    internal func cancelRecordingForTermination() {
        screenRecording?.cancelAndClose(); screenRecording = nil
        screenRecordingPreview?.close(); screenRecordingPreview = nil
    }

    internal func cancelSelectionWork() {
        selectionGate.invalidate()
        selectionTask?.cancel()
        selectionTask = nil
    }

}
