import AppKit

extension AppDelegate {
    func dispatchExternalCommand(_ command: ExternalCommand) {
        switch command {
        case let .translate(text, from, to):
            inputReplacement.cancel()
            cancelSelectionWork()
            cancelScreenshotWork()
            if text == nil { setupTranslationPanel().prepareForInputPresentation() }
            model.prepareExternalTranslation(text: text, from: from, to: to)
            presentPanel(near: NSEvent.mouseLocation)
            if text != nil { model.translate() }
        case .translateSelection: selectionTranslate()
        case .translateScreenshot: screenshotTranslate()
        case .ocr: captureOCR()
        case .screenshot: captureScreenshot()
        case .longScreenshot: captureLongScreenshot()
        case .pinClipboard: pinFromClipboard()
        case .settings: showSettings()
        }
    }
}
