import AppKit

extension AppDelegate {
    func dispatchExternalCommand(_ command: ExternalCommand) {
        switch command {
        case let .translate(text, from, to):
            inputReplacement.cancel()
            cancelSelectionWork()
            cancelScreenshotWork()
            Self.prepareExternalTranslation(text: text, from: from, to: to, model: model, panel: setupTranslationPanel())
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

    /// A URL that carries text or languages first ends a hidden session still running from an earlier URL,
    /// so a plain-open step cannot resume it; a bare URL is a plain open and leaves that session alone.
    static func prepareExternalTranslation(
        text: String?, from: String?, to: String?, model: TranslationModel, panel: TranslationPanel
    ) {
        if text != nil || from != nil || to != nil { model.endHiddenExternalSession() }
        if text == nil { panel.prepareForInputPresentation() }
        model.prepareExternalTranslation(text: text, from: from, to: to)
    }
}
