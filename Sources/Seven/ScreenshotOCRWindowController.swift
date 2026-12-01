import AppKit
import UniformTypeIdentifiers

@MainActor final class ScreenshotOCRWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSMenuDelegate, NSSplitViewDelegate, ThemeApplying {
    private struct LayoutSource: Equatable {
        let text: String
        var lines: [OCRTextLine] = []
        var isAITranscription = false

        func formatted(as mode: OCRResultLayout) -> String {
            if isAITranscription, mode == .smart { return text }
            return mode.apply(to: text, lines: lines)
        }
    }

    private struct AIResultSource: Equatable {
        let revision = UUID()
        let id: UUID
        let name: String
    }

    private struct EditorState: Equatable {
        let text: String
        let source: LayoutSource?
        let mode: OCRResultLayout
        let aiOrigin: AIResultSource?
    }

    var onOpenImage: (() -> Void)?
    var onOpenFiles: (([URL]) -> Void)?
    var onTranslate: ((String) -> Void)?
    var onClose: ((ScreenshotOCRWindowController) -> Void)?
    var onOpenOCRSettings: (() -> Void)?
    var aiServices: () -> [OCRAIService] = { [] }
    private(set) var isPinned = false
    let textView = OCRResultTextView()
    private let progressLabel = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private var progressKey: String? {
        didSet { progressLabel.stringValue = progressKey.map(L10n.text) ?? "" }
    }
    private let languageButton = LanguageMenuButton(accessibilityLabel: L10n.text("ocrLanguage"))
    private let copyButton = AnimatedSymbolButton(symbol: "doc.on.doc", label: L10n.text("copyText"), size: Design.Icon.action)
    private let translateButton = SymbolButton(symbol: "translate", label: L10n.text("translate"), size: Design.Icon.action)
    private let exportButton = SymbolButton(symbol: "square.and.arrow.down", label: L10n.text("exportText"), size: Design.Icon.action)
    private let pinButton = SymbolButton(symbol: "pin", label: L10n.text("pinWindow2"), size: Design.Icon.action)
    private let originalButton = SymbolButton(symbol: "photo", label: L10n.text("originalImage"), size: Design.Icon.action)
    private let openButton = SymbolButton(symbol: "folder", label: L10n.text("openImage"), size: Design.Icon.action)
    private let layoutButton = SymbolButton(symbol: "text.alignleft", label: L10n.text("layout"), size: Design.Icon.action)
    private let aiButton = SymbolButton(symbol: "sparkles", label: L10n.text("ocr.aiAction"), size: Design.Icon.action)
    let imagePreview: OCRImagePreview?
    private let split = OCRResultSplitView()
    private let textPanel = LayerBackedView(frame: .zero)
    private let imagePanel = LayerBackedView(frame: .zero)
    private let statusRow = NSStackView()
    private(set) var showsOriginal: Bool
    private var restoringGeometry = false
    private var hasShown = false
    private var image: NSImage?
    private var compressedImage: OCRCompressedImage?
    private let originalImageSize: NSSize?
    private(set) var compressionTask: Task<Void, Never>?
    private var compressionUnavailable = false
    private let recognizer: @Sendable (String) -> any TextRecognizing
    private let defaults: UserDefaults?
    private let preferredLanguageCodes: [String]
    private let supportedLanguages: [String]
    private let copy: (String) -> Bool
    private var language: String
    private var layoutSource: LayoutSource?
    private var localResult: LayoutSource?
    private var aiResult: (layout: LayoutSource, origin: AIResultSource)?
    private var displayedAI: AIResultSource?
    private var displaysPendingLocal = true
    private var replacingText = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var isRecognizingWithAI = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private(set) var isRecognizing = false
    private(set) var layoutMode: OCRResultLayout
    private var menuTracking = false

    init(image: NSImage? = nil, result: RecognizedOCRText? = nil,
         recognizer: (any TextRecognizing)? = nil,
         recognizerFactory: (@Sendable (String) -> any TextRecognizing)? = nil,
         defaults: UserDefaults? = .standard, commonLanguages: [String] = [],
         supportedLanguages: [String]? = nil, copy: ((String) -> Bool)? = nil) {
        self.image = image; self.originalImageSize = image?.size
        self.layoutSource = result.map { LayoutSource(text: $0.text, lines: $0.lines) }; self.defaults = defaults
        self.localResult = layoutSource
        self.imagePreview = image.map { OCRImagePreview(image: $0) }
        self.showsOriginal = image != nil && (defaults?.bool(forKey: OCRWindowPreferences.showOriginal) ?? false)
        self.layoutMode = defaults?.string(forKey: OCRResultLayout.preferenceKey).flatMap(OCRResultLayout.init(rawValue:)) ?? .smart
        self.recognizer = recognizerFactory ?? { language in recognizer ?? ScreenshotImageTextRecognizer(language: language) }
        self.preferredLanguageCodes = commonLanguages
        self.supportedLanguages = supportedLanguages ?? OCRRecognitionLanguages.supported()
        let saved = defaults?.string(forKey: OCRRecognitionLanguages.preferenceKey) ?? LanguageCatalog.automatic
        language = self.supportedLanguages.contains(saved) ? saved : LanguageCatalog.automatic
        self.copy = copy ?? { text in NSPasteboard.general.clearContents(); return NSPasteboard.general.setString(text, forType: .string) }
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: showsOriginal ? Design.OCR.comparisonSize : Design.OCR.windowSize),
                             styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L10n.text("recognizeText"); window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        // NSPanel's default true bypasses click-outside dismissal, causing a pinned window to vanish when switching to another app.
        window.hidesOnDeactivate = false
        window.minSize = Design.OCR.minimumSize
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        imagePreview?.setPresentationActive(false)
        imagePreview?.onMenuTrackingChange = { [weak self] tracking in self?.menuTracking = tracking }
        imagePreview?.recognitionLanguage = language
        buildContent(window)
        ThemeManager.shared.register(self)
        window.delegate = self; restoreGeometry()
        if let layoutSource { textView.string = layoutSource.formatted(as: layoutMode) }
        else if image != nil { recognize() }
        updateActions()
    }
    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) {
        window?.backgroundColor = palette.windowBackground
        split.applyTheme(palette)
        textView.textColor = palette.ink
        textView.applyThemeSelection(palette)
        progressLabel.textColor = palette.inkSecondary
        textPanel.fillColor = palette.blockFill
        imagePanel.fillColor = palette.blockFill
    }

    private func buildContent(_ window: NSWindow) {
        let scroll = NSScrollView(); scroll.documentView = textView; scroll.hasVerticalScroller = true
        scroll.drawsBackground = false; OverlayScrollerPolicy.configure(scroll)
        textView.font = Design.Text.content.nsFont
        textView.drawsBackground = false; textView.isRichText = false; textView.allowsUndo = true
        // OCR and manual corrections must retain literal punctuation and whitespace.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.textContainerInset = NSSize(width: Design.Space.l, height: Design.Space.l)
        textView.autoresizingMask = [.width]; textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true; textView.delegate = self
        textView.setAccessibilityLabel(L10n.text("recognizedTextEditable"))
        textView.onOpenFiles = { [weak self] urls in self?.onOpenFiles?(urls) }
        languageButton.menuProvider = { [weak self] in self?.languageMenu() ?? NSMenu() }
        languageButton.horizontalContentInset = Design.OCR.languageHorizontalInset
        updateLanguageLabel(); languageButton.isEnabled = image != nil
        layoutButton.target = self; layoutButton.action = #selector(showLayoutMenu)
        updateLayoutButton()
        pinButton.target = self; pinButton.action = #selector(togglePin)
        originalButton.target = self; originalButton.action = #selector(toggleOriginal); originalButton.isEnabled = image != nil
        updateOriginalButton()
        openButton.target = self; openButton.action = #selector(openImage)
        let top = NSStackView(views: [NSView(), openButton, originalButton, pinButton]); top.spacing = Design.Space.s
        translateButton.target = self; translateButton.action = #selector(translateText)
        exportButton.target = self; exportButton.action = #selector(exportText)
        copyButton.target = self; copyButton.action = #selector(copyText)
        aiButton.target = self; aiButton.action = #selector(showAIServiceMenu)
        for button in [openButton, layoutButton, aiButton, copyButton, pinButton, originalButton, translateButton, exportButton] {
            button.widthAnchor.constraint(equalToConstant: Design.OCR.actionSize).isActive = true
            button.heightAnchor.constraint(equalToConstant: Design.OCR.actionSize).isActive = true
        }
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false; progress.isHidden = true
        progressLabel.font = Design.Text.note.nsFont
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusRow.addArrangedSubview(progress); statusRow.addArrangedSubview(progressLabel)
        statusRow.spacing = Design.Space.s; statusRow.isHidden = true
        let bottom = NSStackView(views: [layoutButton, languageButton, NSView(), aiButton, copyButton, translateButton, exportButton])
        bottom.spacing = Design.Space.s
        let textContent = NSStackView(views: [scroll, statusRow, bottom]); textContent.orientation = .vertical
        textContent.alignment = .centerX; textContent.spacing = Design.Space.s; textContent.translatesAutoresizingMaskIntoConstraints = false
        textPanel.cornerRadius = Design.Radius.block
        textPanel.addSubview(textContent)
        NSLayoutConstraint.activate([
            textContent.leadingAnchor.constraint(equalTo: textPanel.leadingAnchor), textContent.trailingAnchor.constraint(equalTo: textPanel.trailingAnchor),
            textContent.topAnchor.constraint(equalTo: textPanel.topAnchor), textContent.bottomAnchor.constraint(equalTo: textPanel.bottomAnchor, constant: -Design.OCR.bottomActionsInset),
            scroll.widthAnchor.constraint(equalTo: textContent.widthAnchor),
            bottom.leadingAnchor.constraint(equalTo: textPanel.leadingAnchor, constant: Design.Space.l),
            bottom.trailingAnchor.constraint(equalTo: textPanel.trailingAnchor, constant: -Design.Space.l),
            statusRow.leadingAnchor.constraint(equalTo: bottom.leadingAnchor), statusRow.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
            languageButton.heightAnchor.constraint(equalToConstant: Design.OCR.languageHeight)
        ])
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        split.isVertical = true; split.dividerStyle = .thin; split.delegate = self
        if let imagePreview {
            imagePanel.cornerRadius = Design.Radius.block
            imagePreview.translatesAutoresizingMaskIntoConstraints = false
            imagePanel.addSubview(imagePreview)
            NSLayoutConstraint.activate([
                imagePreview.leadingAnchor.constraint(equalTo: imagePanel.leadingAnchor, constant: Design.Space.l),
                imagePreview.trailingAnchor.constraint(equalTo: imagePanel.trailingAnchor, constant: -Design.Space.l),
                imagePreview.topAnchor.constraint(equalTo: imagePanel.topAnchor, constant: Design.Space.l),
                imagePreview.bottomAnchor.constraint(equalTo: imagePanel.bottomAnchor, constant: -Design.Space.l)
            ])
        }
        if showsOriginal { split.addSubview(imagePanel) }
        split.addSubview(textPanel)
        let root = NSStackView(views: [top, split]); root.orientation = .vertical
        root.alignment = .leading; root.spacing = Design.OCR.topPanelGap; root.translatesAutoresizingMaskIntoConstraints = false
        let host = OCRImageDropView(); host.onOpenFiles = { [weak self] urls in self?.onOpenFiles?(urls) }
        host.addSubview(root); window.contentView = host
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: Design.Space.l), root.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -Design.Space.l),
            root.topAnchor.constraint(equalTo: host.topAnchor, constant: Design.OCR.topPanelGap), root.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -Design.Space.l),
            top.widthAnchor.constraint(equalTo: root.widthAnchor), top.heightAnchor.constraint(equalToConstant: Design.OCR.topBarHeight), split.widthAnchor.constraint(equalTo: root.widthAnchor),
            split.heightAnchor.constraint(greaterThanOrEqualToConstant: Design.OCR.minimumTextHeight)
        ])
        split.setContentHuggingPriority(.defaultLow, for: .vertical)
    }
    override func showWindow(_ sender: Any?) {
        cancelImageCompression()
        if showsOriginal { restoreOriginalIfNeeded() }
        imagePreview?.setPresentationActive(true)
        super.showWindow(sender)
        hasShown = true
        window?.makeFirstResponder(textView)
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window === self?.window { self?.imagePreview?.clearSelectionIfOutside(event.locationInWindow) }
                self?.dismissForOutsideClick(event.window)
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissForOutsideClick(nil) }
        }
    }
    func dismissForOutsideClick(_ clickedWindow: NSWindow?) {
        guard !isPinned, !menuTracking, window?.isVisible == true, window?.attachedSheet == nil,
              NSApp.modalWindow == nil else { return }
        if let clickedWindow, clickedWindow === window || clickedWindow.parent === window { return }
        // Do not dismiss during native menu tracking or treat events from this window's own buttons as outside clicks.
        hide()
    }
    func menuWillOpen(_ menu: NSMenu) { menuTracking = true }
    func menuDidClose(_ menu: NSMenu) { menuTracking = false }
    /// A new image replaces the result window's content, but pinning is a window-session state and must not be cleared with the content.
    func inheritPinState(from previous: ScreenshotOCRWindowController?) {
        if let previous, previous !== self, previous.isPinned != isPinned { togglePin() }
    }
    @objc func togglePin() {
        isPinned.toggle(); window?.level = isPinned ? .floating : .normal
        pinButton.setSymbol(isPinned ? "pin.fill" : "pin"); pinButton.setThemeTint(isPinned ? .accent : .inkSecondary)
        pinButton.setAccessibilityValue(isPinned ? L10n.text("pinned") : L10n.text("unpinned"))
    }
    @objc func toggleOriginal() {
        guard imagePreview != nil else { return }
        saveGeometry()
        showsOriginal.toggle(); defaults?.set(showsOriginal, forKey: OCRWindowPreferences.showOriginal)
        restoringGeometry = true
        if showsOriginal {
            restoreOriginalIfNeeded()
            split.addSubview(imagePanel, positioned: .below, relativeTo: textPanel)
        }
        else { imagePanel.removeFromSuperview() }
        restoreSplitPosition()
        restoringGeometry = false
        updateOriginalButton(); saveGeometry()
    }
    private func updateOriginalButton() {
        originalButton.setThemeTint(showsOriginal ? .accent : .inkSecondary)
        originalButton.setAccessibilityValue(showsOriginal ? L10n.text("showOriginalImage") : L10n.text("hideOriginalImage"))
    }
    private func restoreGeometry() {
        guard let window else { return }
        restoringGeometry = true
        defer { restoringGeometry = false }
        // Legacy versions stored single/split frames separately; read legacy keys only on initial restore and stop swapping frames on mode toggle.
        let legacyKey = showsOriginal ? OCRWindowPreferences.comparisonFrame : OCRWindowPreferences.textFrame
        if let saved = defaults?.string(forKey: OCRWindowPreferences.frame) ?? defaults?.string(forKey: legacyKey) {
            window.setFrame(NSRectFromString(saved), display: false)
        } else {
            window.setContentSize(showsOriginal ? Design.OCR.comparisonSize : Design.OCR.windowSize)
            window.center()
        }
        if let screen = window.screen ?? NSScreen.main {
            var frame = window.frame
            frame.size.width = min(screen.visibleFrame.width, max(window.minSize.width, frame.width))
            frame.size.height = min(screen.visibleFrame.height, max(window.minSize.height, frame.height))
            frame.origin.x = min(max(frame.minX, screen.visibleFrame.minX), screen.visibleFrame.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, screen.visibleFrame.minY), screen.visibleFrame.maxY - frame.height)
            window.setFrame(frame, display: false)
        }
        restoreSplitPosition()
    }
    private func restoreSplitPosition() {
        window?.contentView?.layoutSubtreeIfNeeded(); split.adjustSubviews()
        if showsOriginal {
            let saved = defaults?.object(forKey: OCRWindowPreferences.splitRatio) as? Double ?? 0.5
            let position = (split.bounds.width - split.dividerThickness) * saved
            split.setPosition(min(max(Design.OCR.minimumPanelWidth, position), split.bounds.width - split.dividerThickness - Design.OCR.minimumPanelWidth), ofDividerAt: 0)
        }
        window?.contentView?.layoutSubtreeIfNeeded()
    }
    private func saveGeometry() {
        guard hasShown, !restoringGeometry, let window else { return }
        defaults?.set(NSStringFromRect(window.frame), forKey: OCRWindowPreferences.frame)
    }
    func windowDidResize(_ notification: Notification) { saveGeometry() }
    func windowDidMove(_ notification: Notification) { saveGeometry() }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { Design.OCR.minimumPanelWidth }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { splitView.bounds.width - splitView.dividerThickness - Design.OCR.minimumPanelWidth }
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard showsOriginal, hasShown, !restoringGeometry, split.bounds.width > split.dividerThickness else { return }
        defaults?.set(imagePanel.frame.width / (split.bounds.width - split.dividerThickness), forKey: OCRWindowPreferences.splitRatio)
    }
    func languageMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self
        func item(_ title: String, code: String) -> NSMenuItem {
            let item = OCRMenuItem(title: title) { [weak self] in self?.selectLanguage(code) }
            item.state = language == code ? .on : .off; return item
        }
        menu.addItem(item(L10n.text("detectAutomatically2"), code: LanguageCatalog.automatic)); menu.addItem(.separator())
        let ordered = OCRRecognitionLanguages.ordered(supportedLanguages, common: preferredLanguageCodes)
        for code in ordered.common { menu.addItem(item(OCRRecognitionLanguages.name(code), code: code)) }
        let more = NSMenuItem(title: L10n.text("moreLanguages"), action: nil, keyEquivalent: ""), submenu = NSMenu()
        for code in ordered.other { submenu.addItem(item(OCRRecognitionLanguages.name(code), code: code)) }
        if !ordered.other.isEmpty {
            more.submenu = submenu; more.state = ordered.other.contains(language) ? .on : .off; menu.addItem(more)
        }
        return menu
    }
    func selectLanguage(_ value: String) {
        guard originalImageSize != nil, value == LanguageCatalog.automatic || supportedLanguages.contains(value) else { return }
        guard value != language || localResult == nil else { return }
        if value != language { localResult = nil }
        language = value; defaults?.set(value, forKey: OCRRecognitionLanguages.preferenceKey)
        imagePreview?.recognitionLanguage = value
        updateLanguageLabel(); recognize()
    }
    func refreshInterfaceLanguage() {
        window?.title = L10n.text("recognizeText")
        textView.setAccessibilityLabel(L10n.text("recognizedTextEditable"))
        languageButton.setAccessibilityLabel(L10n.text("ocrLanguage"))
        openButton.updateLocalizedLabel(L10n.text("openImage"))
        copyButton.updateLocalizedLabel(L10n.text("copyText"))
        translateButton.updateLocalizedLabel(L10n.text("translate"))
        exportButton.updateLocalizedLabel(L10n.text("exportText"))
        aiButton.updateLocalizedLabel(L10n.text("ocr.aiAction"))
        pinButton.updateLocalizedLabel(L10n.text("pinWindow2"))
        pinButton.setAccessibilityValue(isPinned ? L10n.text("pinned") : L10n.text("unpinned"))
        originalButton.updateLocalizedLabel(L10n.text("originalImage"))
        layoutButton.setAccessibilityLabel(L10n.text("layout"))
        imagePreview?.refreshInterfaceLanguage()
        progressLabel.stringValue = progressKey.map(L10n.text) ?? ""
        updateLanguageLabel()
        updateLayoutButton()
        updateOriginalButton()
        updateActions()
    }

    private func updateLanguageLabel() {
        languageButton.apply(.init(name: language == LanguageCatalog.automatic ? L10n.text("detectAutomatically2") : OCRRecognitionLanguages.name(language), note: nil), help: L10n.text("changingTheRecognitionLanguageRunsOCRAgain"))
    }
    private func recognize() {
        displaysPendingLocal = displayedAI == nil
        recognize(ai: nil) { recognizer(language) }
    }

    private func showCached(_ layout: LayoutSource, origin: AIResultSource?) {
        cancelAIRecognition()
        displaysPendingLocal = false
        if !isRecognizing { progressKey = nil }
        setEditorState(EditorState(text: layout.formatted(as: layoutMode), source: layout,
                                   mode: layoutMode, aiOrigin: origin), action: L10n.text("ocr.switchResult"))
    }

    func aiServiceMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self
        menu.autoenablesItems = false
        let local = OCRMenuItem(title: L10n.text("ocr.localResult")) { [weak self] in
            guard let self, let layout = self.localResult else { return }
            guard self.displayedAI != nil || (self.layoutSource != nil && self.layoutSource != layout) else { return }
            self.showCached(layout, origin: nil)
        }
        local.state = displayedAI == nil && !textView.string.isEmpty ? .on : .off
        local.isEnabled = localResult != nil
        menu.addItem(local)
        if let cached = aiResult {
            let item = OCRMenuItem(title: L10n.format("ocr.cachedAIResult", cached.origin.name)) { [weak self] in
                guard let self, let current = self.aiResult, current.origin == cached.origin,
                      self.displayedAI != current.origin else { return }
                self.showCached(current.layout, origin: current.origin)
            }
            item.state = displayedAI == cached.origin ? .on : .off
            menu.addItem(item)
        }
        if localResult == nil && !isRecognizing {
            menu.addItem(OCRMenuItem(title: L10n.text("ocr.retryLocal")) { [weak self] in self?.recognize() })
        }

        menu.addItem(.separator())
        let services = aiServices()
        let header = NSMenuItem(title: L10n.text(services.isEmpty ? "ocr.aiNoServices" : "ocr.aiSendImage"),
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if services.isEmpty, onOpenOCRSettings != nil {
            menu.addItem(OCRMenuItem(title: L10n.text("ocr.openSettings")) { [weak self] in self?.onOpenOCRSettings?() })
        }
        if let last = aiResult?.origin, let service = services.first(where: { $0.id == last.id }) {
            menu.addItem(sendItem(service, title: L10n.format("ocr.retryAI", service.name)))
        }
        let more = NSMenu()
        more.autoenablesItems = false
        for (index, service) in services.enumerated() {
            let item = sendItem(service, title: L10n.format("ocr.sendWithService", service.name))
            (index < 4 ? menu : more).addItem(item)
        }
        if !more.items.isEmpty {
            let item = NSMenuItem(title: L10n.text("ocr.moreServices"), action: nil, keyEquivalent: "")
            item.submenu = more
            menu.addItem(item)
        }
        if isRecognizingWithAI {
            menu.addItem(.separator())
            menu.addItem(OCRMenuItem(title: L10n.text("ocr.cancelAI")) { [weak self] in self?.cancelAIRecognition() })
        }
        return menu
    }

    private func sendItem(_ service: OCRAIService, title: String) -> NSMenuItem {
        let item = OCRMenuItem(title: title) { [weak self] in
            self?.recognize(ai: AIResultSource(id: service.id, name: service.name), makeWorker: service.makeRecognizer)
        }
        item.toolTip = service.host
        if #available(macOS 14.4, *) { item.subtitle = service.host }
        return item
    }

    @objc private func showAIServiceMenu() {
        aiServiceMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -Design.Space.xs), in: aiButton)
    }

    private func recognize(ai: AIResultSource?, makeWorker: () throws -> any TextRecognizing) {
        let usingAI = ai != nil
        let worker: any TextRecognizing
        do { worker = try makeWorker() }
        catch {
            if !isRecognizing {
                progressKey = (error as? TranslationError)?.issue == .key("ocr.serviceChanged")
                    ? "ocr.serviceChanged" : "ocr.aiFailed"
                updateActions()
            }
            return
        }
        cancelRecognition()
        cancelImageCompression()
        restoreOriginalIfNeeded()
        let failure = usingAI ? "ocr.aiFailed" : "ocr.recognitionFailed"
        guard let image, let cg = ScreenshotSaving.cgImage(image) else {
            progressKey = failure; finishRecognition(); return
        }
        let token = generation
        isRecognizingWithAI = usingAI
        isRecognizing = true; progress.isHidden = false; progress.startAnimation(nil)
        progressKey = usingAI ? "ocr.aiRecognizing" : "recognizingText"; updateActions()
        task = Task { [weak self] in
            do {
                let result = try await worker.recognizeText(in: cg)
                guard let self, self.generation == token, !Task.isCancelled else { return }
                let source = LayoutSource(text: result.text, lines: result.lines, isAITranscription: usingAI)
                if let ai { self.aiResult = (source, ai) }
                else { self.localResult = source }
                if usingAI || self.displaysPendingLocal {
                    let mode = self.layoutMode
                    self.setEditorState(EditorState(text: source.formatted(as: mode), source: source,
                                                    mode: mode, aiOrigin: ai),
                                        action: L10n.text(usingAI ? "ocr.aiAction" : "recognizeAgain"))
                }
                self.progressKey = nil; self.finishRecognition()
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.progressKey = failure
                self.finishRecognition()
            }
        }
    }
    private func finishRecognition() {
        task = nil; isRecognizingWithAI = false; isRecognizing = false
        progress.stopAnimation(nil); progress.isHidden = true; updateActions()
        if hasShown, window?.isVisible == false { scheduleImageCompression() }
    }
    func applyLayout(_ mode: OCRResultLayout) {
        let source = layoutSource ?? LayoutSource(text: textView.string)
        setEditorState(EditorState(text: source.formatted(as: mode), source: source, mode: mode, aiOrigin: displayedAI), action: mode.title)
    }
    private func updateLayoutButton() {
        layoutButton.toolTip = L10n.format("layout2", String(describing: layoutMode.title))
        layoutButton.setAccessibilityValue(layoutMode.title)
    }
    func layoutMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self
        for mode in OCRResultLayout.allCases {
            let item = OCRMenuItem(title: mode.title) { [weak self] in self?.applyLayout(mode) }
            item.state = mode == layoutMode ? .on : .off; menu.addItem(item)
        }
        return menu
    }
    @objc private func showLayoutMenu() {
        layoutMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -Design.Space.xs), in: layoutButton)
    }
    func replaceText(_ text: String, action: String) {
        setEditorState(EditorState(text: text, source: nil, mode: layoutMode, aiOrigin: displayedAI), action: action)
    }

    private func setEditorState(_ state: EditorState, action: String) {
        let previous = EditorState(text: textView.string, source: layoutSource, mode: layoutMode, aiOrigin: displayedAI)
        guard previous != state else { return }
        let undo = textView.undoManager
        if state.text != previous.text, !replaceTextInStorage(state.text, undo: undo) { return }
        layoutSource = state.source
        displayedAI = state.aiOrigin
        if layoutMode != state.mode {
            layoutMode = state.mode
            defaults?.set(state.mode.rawValue, forKey: OCRResultLayout.preferenceKey)
            updateLayoutButton()
        }
        // Restore text and its layout provenance as one undoable operation.
        undo?.registerUndo(withTarget: self) { controller in
            controller.cancelPendingRecognition()
            controller.setEditorState(previous, action: action)
        }
        undo?.setActionName(action)
        updateActions()
    }

    private func replaceTextInStorage(_ text: String, undo: UndoManager?) -> Bool {
        guard let storage = textView.textStorage else { return false }
        let range = NSRange(location: 0, length: storage.length)
        replacingText = true
        textView.breakUndoCoalescing()
        undo?.disableUndoRegistration()
        defer {
            undo?.enableUndoRegistration()
            textView.breakUndoCoalescing()
            replacingText = false
        }
        guard textView.shouldChangeText(in: range, replacementString: text) else { return false }
        storage.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        return true
    }
    @objc private func openImage() { onOpenImage?() }
    @objc func copyText() {
        if copy(textView.string) { copyButton.flashConfirmation() }
    }
    @objc private func translateText() {
        guard !textView.string.isEmpty else { return }
        onTranslate?(textView.string)
        if !isPinned { hide() }
    }
    @objc private func exportText() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.plainText]; panel.nameFieldStringValue = "Seven_OCR.txt"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do { try Data(self.textView.string.utf8).write(to: url, options: .atomic) }
            catch { self.progressKey = "exportFailedCheckTheDestination"; self.updateActions() }
        }
    }
    func textDidChange(_ notification: Notification) {
        if !replacingText {
            layoutSource = nil
            cancelPendingRecognition()
        }
        updateActions()
    }
    private func updateActions() {
        copyButton.isEnabled = !textView.string.isEmpty; translateButton.isEnabled = !textView.string.isEmpty
        exportButton.isEnabled = !textView.string.isEmpty; layoutButton.isEnabled = !isRecognizing
        aiButton.isEnabled = image != nil || compressedImage != nil
        aiButton.setThemeTint(displayedAI == nil ? .inkSecondary : .accent)
        let sourceName = displayedAI.map { L10n.format("ocr.aiSource", $0.name) } ?? L10n.text("ocr.localResult")
        aiButton.toolTip = L10n.format("ocr.currentSource", sourceName)
        aiButton.setAccessibilityValue(sourceName)
        progressLabel.stringValue = progressKey.map(L10n.text) ?? ""
        statusRow.isHidden = progressLabel.stringValue.isEmpty
    }
    /// Hiding retains the current OCR session so it can be reopened, and stops any explicit AI request.
    func hide() {
        saveGeometry(); window?.orderOut(nil); stopOutsideMonitoring()
        imagePreview?.setPresentationActive(false)
        if isRecognizingWithAI { cancelAIRecognition(); return }
        scheduleImageCompression()
    }

    func windowWillClose(_ notification: Notification) {
        saveGeometry()
        dispose()
        let onClose = self.onClose
        self.onClose = nil
        onClose?(self)
    }

    private func dispose() {
        cancelRecognition()
        cancelImageCompression()
        stopOutsideMonitoring()
        imagePreview?.setPresentationActive(false)
        imagePreview?.replaceDisplayedImage(nil)
        image = nil
        compressedImage = nil
        layoutSource = nil
        localResult = nil; aiResult = nil; displayedAI = nil
        textView.string = ""
        textView.undoManager?.removeAllActions()
        progressKey = nil
        finishRecognition()
    }

    private func cancelRecognition() { generation = UUID(); task?.cancel(); task = nil }
    private func cancelAIRecognition() {
        guard isRecognizingWithAI else { return }
        cancelPendingRecognition()
    }
    private func cancelPendingRecognition() {
        guard isRecognizing else { return }
        cancelRecognition(); progressKey = nil; finishRecognition()
    }
    private func stopOutsideMonitoring() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
    }

    private func scheduleImageCompression() {
        guard compressionTask == nil, !compressionUnavailable, !isRecognizing,
              let image, image.representations.count == 1, imagePreview?.hasActiveTextSelection != true else { return }
        compressionTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard self?.window?.isVisible == false,
                  let raster = self?.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                self?.compressionTask = nil
                return
            }
            let worker = Task.detached(priority: .utility) { autoreleasepool { OCRCompressedImage(raster) } }
            let compressed = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            // Cancelled compression must not overwrite the image after a later hide or keep the closed controller alive.
            guard !Task.isCancelled, let self else { return }
            self.compressionTask = nil
            guard let compressed else {
                self.compressionUnavailable = true
                return
            }
            self.compressedImage = compressed
            self.imagePreview?.replaceDisplayedImage(nil)
            self.image = nil
        }
    }

    private func cancelImageCompression() {
        compressionTask?.cancel()
        compressionTask = nil
    }

    private func restoreOriginalIfNeeded() {
        guard let compressedImage, let originalImageSize,
              let raster = autoreleasepool(invoking: { compressedImage.makeImage() }) else { return }
        let restored = NSImage(cgImage: raster, size: originalImageSize)
        image = restored
        imagePreview?.replaceDisplayedImage(restored)
        self.compressedImage = nil
    }
}

private final class OCRMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler; super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func choose() { handler() }
}

/// Supports native text-editing shortcuts without a persistent app menu bar while leaving IME composition keys untouched.
final class OCRResultTextView: NSTextView {
    var onOpenFiles: (([URL]) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onOpenFiles != nil, !OCRImageDropView.fileURLs(from: sender.draggingPasteboard).isEmpty { return .copy }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onOpenFiles != nil, !OCRImageDropView.fileURLs(from: sender.draggingPasteboard).isEmpty { return .copy }
        return super.draggingUpdated(sender)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if onOpenFiles != nil, !OCRImageDropView.fileURLs(from: sender.draggingPasteboard).isEmpty { return true }
        return super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = OCRImageDropView.fileURLs(from: sender.draggingPasteboard)
        if let onOpenFiles, !urls.isEmpty { onOpenFiles(urls); return true }
        return super.performDragOperation(sender)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command || modifiers == [.command, .shift] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": if modifiers.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
            case "c": copy(nil)
            case "x": cut(nil)
            case "v": paste(nil)
            case "a": selectAll(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Persists only window geometry, view mode, and split ratio; never saves images or recognized text.
enum OCRWindowPreferences {
    static let showOriginal = "ocr.showOriginal.v1"
    static let frame = "ocr.windowFrame.v1"
    // Used only for reading legacy window geometry.
    static let textFrame = "ocr.windowFrame.text.v1"
    static let comparisonFrame = "ocr.windowFrame.comparison.v1"
    static let splitRatio = "ocr.splitRatio.v1"
}
