import AppKit

extension AppDelegate {
    private static let silentOCRCompletionSound = NSSound(
        contentsOf: URL(filePath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Shutter.aif",
                        directoryHint: .notDirectory),
        byReference: true
    )

    @objc func captureOCR() { startOCR(.standard) }
    func startOCR(_ mode:OCRMode) {
        guard canOpenImageEntry else { return }
        inputReplacement.cancel();cancelSelectionWork();cancelScreenshotWork();model.cancel()
        ocrWindowController?.cancelPendingRecognition()
        ocrWindowController?.hideIfUnpinned()
        let token=screenshotGate.begin()
        frozenScreenshotCapture.start(purpose: .ocr) { [weak self] result in
            guard let self,self.screenshotGate.accepts(token) else{return}
            switch result {
            case .success(let image):
                guard mode == .silent else {
                    // The window opens at once and recognizes the image itself, with its own progress and cancel button.
                    self.screenshotGate.finish(token)
                    self.showScreenshotOCR(image)
                    return
                }
                self.ocrCoordinator.start(image:image,completed:{ [weak self] in
                    guard let self,self.screenshotGate.finish(token) else{return}
                    if mode.playsCompletionSound(in: .standard) {
                        _ = Self.silentOCRCompletionSound?.stop()
                        _ = Self.silentOCRCompletionSound?.play()
                    }
                },failed:{ [weak self] error in
                    guard let self,self.screenshotGate.finish(token) else{return}
                    self.showOCRError(error.localizedDescription)
                })
            case .failure(.cancelled):self.screenshotGate.finish(token)
            case .failure(let error):
                self.screenshotGate.finish(token)
                if error == .permissionDenied {
                    ScreenshotCaptureErrorAlert.show(error)
                } else {
                    self.showOCRError(error.localizedDescription)
                }
            }
        }
    }
    private func showOCRError(_ message:String) {
        let alert = NSAlert()
        alert.messageText = L10n.text("ocrFailed")
        alert.informativeText = message
        AppAlert.runModal(alert)
    }
}
