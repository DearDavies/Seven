import AppKit

extension AppDelegate {
    private static let silentOCRCompletionSound: NSSound? = {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: "OCRCompletion", withExtension: "mp3") else { return nil }
        return NSSound(contentsOf: url, byReference: true)
    }()

    @objc func captureOCR() { startOCR(.standard) }
    func startOCR(_ mode:OCRMode) {
        guard !frozenScreenshotCapture.isCapturing,scrollCapture == nil,
              !screenshotEditors.contains(where:{$0.window?.isVisible==true}) else{return}
        inputReplacement.cancel();cancelSelectionWork();cancelScreenshotWork();model.cancel()
        ocrWindowController?.hide() // Keep the previous result without freezing our own result window into this capture selection.
        let token=screenshotGate.begin()
        frozenScreenshotCapture.start(purpose: .ocr) { [weak self] result in
            guard let self,self.screenshotGate.accepts(token) else{return}
            switch result {
            case .success(let image):
                self.ocrCoordinator.start(image:image,mode:mode,completed:{ [weak self] result in
                    guard let self,self.screenshotGate.finish(token) else{return}
                    if let result {
                        self.showRecognizedOCR(result, image: image)
                    } else if mode.playsCompletionSound(in: .standard) {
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
