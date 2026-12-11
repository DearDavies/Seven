import AppKit

final class TranslationPanel: ContentFontPanel {
    private let model: TranslationModel

    init(model: TranslationModel, contentFontSize: ContentFontSize? = nil) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: TranslationPanelSize.defaultWidth, height: 440),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        if let contentFontSize { onFontScroll = contentFontSize.adjust(by:) }
    }

    func prepareForInputPresentation() {
        guard !isVisible else { return }
        model.clearPanelContentIfEnabled()
        model.resumePendingLanguageRestore()
    }

    func dismiss() {
        guard isVisible else { return }
        orderOut(nil)
        model.clearPanelContentIfEnabled()
        model.restoreSavedLanguagesAfterExternalRequest()
    }

    override func close() {
        super.close()
        model.clearPanelContentIfEnabled()
        model.restoreSavedLanguagesAfterExternalRequest()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Panel height tracks content, so zooming is meaningless; also blocks double-clicking the title bar from zooming.
    override func zoom(_ sender: Any?) {}

    /// Keep only the close button: minimize is unsupported, and zoom makes no sense for a content-sized panel.
    /// The close button is primarily for the pinned state, where clicking outside does not hide the panel.
    func configureWindowButtons() {
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        standardWindowButton(.closeButton)?.isHidden = false
    }
}
