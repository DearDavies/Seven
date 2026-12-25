import AppKit
import Combine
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
        let identity: OCRAIService.RequestIdentity?
    }

    private struct EditorState: Equatable {
        let text: String
        let source: LayoutSource?
        let mode: OCRResultLayout
        let aiOrigin: AIResultSource?
    }

    var onOpenImage: (() -> Void)?
    var onOpenOCRServices: (() -> Void)? {
        didSet { updateActions() }
    }
    var onOpenFiles: (([URL]) -> Void)?
    var onTranslate: ((String) -> Void)?
    var onClose: ((ScreenshotOCRWindowController) -> Void)?
    var aiServices: () -> [OCRAIService] = { [] } {
        didSet { refreshServices() }
    }
    private var serviceObserver: AnyCancellable?
    private var defaultsObserver: AnyCancellable?
    private var contentFontObserver: AnyCancellable?
    private var availableServices: [OCRAIService] = []
    private(set) var isPinned = false
    let textView = OCRResultTextView()
    private let progressLabel = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let failureFeedbackDuration: Duration
    private var dismissFailureTask: Task<Void, Never>?
    private var progressKey: String? {
        didSet {
            dismissFailureTask?.cancel()
            dismissFailureTask = nil
            guard progressKey != nil else { return }
            let duration = failureFeedbackDuration
            dismissFailureTask = Task { [weak self] in
                do { try await Task.sleep(for: duration) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                self.progressKey = nil
                self.updateActions()
            }
        }
    }
    private let copyButton = AnimatedSymbolButton(symbol: "doc.on.doc", label: L10n.text("copyText"), size: Design.Icon.action)
    private let translateButton = SymbolButton(symbol: "translate", label: L10n.text("translate"), size: Design.Icon.action)
    private let exportButton = SymbolButton(symbol: "square.and.arrow.down", label: L10n.text("exportText"), size: Design.Icon.action)
    private let pinButton = AnimatedSymbolButton(symbol: "pin", label: L10n.text("pinWindow2"), size: Design.Icon.action)
    private let originalButton = SymbolButton(symbol: "photo", label: L10n.text("originalImage"), size: Design.Icon.action)
    private let openButton = SymbolButton(symbol: "folder", label: L10n.text("openImage"), size: Design.Icon.action)
    private let layoutButton = LanguageMenuButton(accessibilityLabel: L10n.text("layout"))
    private let sourceButton = LanguageMenuButton(accessibilityLabel: L10n.text("ocr.source"))
    private let cancelButton = OCRCancelButton(title: L10n.text("cancel"), target: nil, action: nil)
    private let statusOverlay = OCRStatusOverlay()
    private var statusPlacement: [NSLayoutConstraint] = []
    private let resultActions = NSStackView()
    let imagePreview: OCRImagePreview?
    private let split = OCRResultSplitView()
    private let textPanel = LayerBackedView(frame: .zero)
    private let imagePanel = LayerBackedView(frame: .zero)
    private(set) var showsOriginal: Bool
    private var restoringGeometry = false
    private var hasShown = false
    private var image: NSImage?
    private var compressedImage: OCRCompressedImage?
    private let originalImageSize: NSSize?
    private(set) var compressionTask: Task<Void, Never>?
    private var compressionUnavailable = false
    private let recognizer: @Sendable (String, Bool) -> any TextRecognizing
    private let defaults: UserDefaults?
    private let recognitionLog: OCRRecognitionLog
    private let supportedLanguages: [String]
    private let copy: (String) -> Bool
    private var language: String
    private var layoutSource: LayoutSource?
    private var localResults: [String: LayoutSource] = [:]
    private var aiResults: [UUID: (layout: LayoutSource, origin: AIResultSource)] = [:]
    private var pendingAI: AIResultSource?
    private var pendingSourceName: String?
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
         defaults: UserDefaults? = .standard,
         contentFontSize: ContentFontSize? = nil,
         supportedLanguages: [String]? = nil, copy: ((String) -> Bool)? = nil,
         failureFeedbackDuration: Duration = Design.OCR.failureFeedbackDuration,
         imageAnalyzer: (any OCRImageAnalyzing)? = nil,
         logger: any DiagnosticLogging = NoopDiagnosticLogger()) {
        self.recognitionLog = OCRRecognitionLog(logger: logger, entry: .window)
        self.failureFeedbackDuration = failureFeedbackDuration
        self.image = image; self.originalImageSize = image?.size
        self.layoutSource = result.map { LayoutSource(text: $0.text, lines: $0.lines) }; self.defaults = defaults
        self.imagePreview = image.map { OCRImagePreview(image: $0, analyzer: imageAnalyzer) }
        self.showsOriginal = image != nil && (defaults?.bool(forKey: OCRWindowPreferences.showOriginal) ?? false)
        self.layoutMode = defaults?.string(forKey: OCRResultLayout.preferenceKey).flatMap(OCRResultLayout.init(rawValue:)) ?? .smart
        self.recognizer = { language, recognizesQR in
            recognizerFactory?(language) ?? recognizer ?? ScreenshotImageTextRecognizer(
                language: language, prioritizesQRCode: recognizesQR)
        }
        self.supportedLanguages = supportedLanguages ?? OCRRecognitionLanguages.supported()
        let saved = defaults?.string(forKey: OCRRecognitionLanguages.preferenceKey) ?? LanguageCatalog.automatic
        language = self.supportedLanguages.contains(saved) ? saved : LanguageCatalog.automatic
        self.copy = copy ?? { text in
            NSPasteboard.general.clearForOwnWrite()
            return NSPasteboard.general.setString(text, forType: .string)
        }
        let contentFontSize = contentFontSize ?? ContentFontSize(defaults: defaults)
        let window = ContentFontPanel(contentRect: NSRect(origin: .zero, size: showsOriginal ? Design.OCR.comparisonSize : Design.OCR.windowSize),
                             styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L10n.text("recognizeText"); window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        // NSPanel's default true bypasses click-outside dismissal, causing a pinned window to vanish when switching to another app.
        window.hidesOnDeactivate = false
        window.minSize = Design.OCR.minimumSize
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        window.onFontScroll = contentFontSize.adjust(by:)
        imagePreview?.setPresentationActive(false)
        refreshOriginalTextSelection()
        imagePreview?.onMenuTrackingChange = { [weak self] tracking in self?.menuTracking = tracking }
        imagePreview?.recognitionLanguage = language
        buildContent(window)
        contentFontObserver = contentFontSize.$points.sink { [weak self] in self?.applyContentFontSize($0) }
        ThemeManager.shared.register(self)
        window.delegate = self; restoreGeometry()
        NotificationCenter.default.addObserver(self, selector: #selector(captureOverlayDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification, object: nil)
        if let layoutSource {
            localResults[language] = layoutSource
            textView.string = layoutSource.formatted(as: layoutMode)
        }
        else if image != nil { recognizeLocal() }
        updateActions()
        if let defaults, image != nil {
            defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.refreshOriginalTextSelection()
                    self?.refreshRecognitionLanguage()
                }
        }
    }
    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) {
        window?.backgroundColor = palette.windowBackground
        split.applyTheme(palette)
        textView.textColor = palette.ink
        textView.typingAttributes[.foregroundColor] = palette.ink
        textView.applyThemeSelection(palette)
        progressLabel.textColor = statusTextColor(in: palette)
        textPanel.fillColor = palette.blockFill
        imagePanel.fillColor = palette.blockFill
    }

    private func buildContent(_ window: NSWindow) {
        let scroll = NSScrollView(); scroll.documentView = textView; scroll.hasVerticalScroller = true
        scroll.drawsBackground = false; OverlayScrollerPolicy.configure(scroll)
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
        layoutButton.target = self
        layoutButton.action = #selector(showLayoutMenu)
        layoutButton.menuProvider = { [weak self] in self?.layoutMenu() ?? NSMenu() }
        layoutButton.horizontalContentInset = Design.OCR.languageHorizontalInset
        layoutButton.cell?.lineBreakMode = .byTruncatingTail
        layoutButton.heightAnchor.constraint(equalToConstant: Design.OCR.languageHeight).isActive = true
        updateLayoutButton()
        pinButton.target = self; pinButton.action = #selector(togglePin)
        originalButton.target = self; originalButton.action = #selector(toggleOriginal); originalButton.isEnabled = image != nil
        updateOriginalButton()
        openButton.target = self; openButton.action = #selector(openImage)
        let top = NSStackView(views: [NSView(), openButton, originalButton, pinButton])
        top.spacing = Design.Space.s
        sourceButton.target = self
        sourceButton.action = #selector(showSourceMenu)
        sourceButton.menuProvider = { [weak self] in self?.aiServiceMenu() ?? NSMenu() }
        sourceButton.horizontalContentInset = Design.OCR.languageHorizontalInset
        sourceButton.cell?.lineBreakMode = .byTruncatingTail
        sourceButton.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        sourceButton.heightAnchor.constraint(equalToConstant: Design.OCR.languageHeight).isActive = true
        translateButton.target = self; translateButton.action = #selector(translateText)
        exportButton.target = self; exportButton.action = #selector(exportText)
        copyButton.target = self; copyButton.action = #selector(copyText)
        for button in [openButton, copyButton, pinButton, originalButton, translateButton, exportButton] {
            button.widthAnchor.constraint(equalToConstant: Design.OCR.actionSize).isActive = true
            button.heightAnchor.constraint(equalToConstant: Design.OCR.actionSize).isActive = true
        }
        progress.style = .spinning; progress.controlSize = .regular; progress.isDisplayedWhenStopped = false; progress.isHidden = true
        progressLabel.font = Design.Text.note.nsFont
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cancelButton.bezelStyle = .inline
        cancelButton.controlSize = .small
        cancelButton.target = self
        cancelButton.action = #selector(cancelPendingRecognition)
        statusOverlay.addArrangedSubview(progress)
        statusOverlay.addArrangedSubview(progressLabel)
        statusOverlay.addArrangedSubview(cancelButton)
        statusOverlay.spacing = Design.Space.s
        statusOverlay.translatesAutoresizingMaskIntoConstraints = false
        statusOverlay.action = cancelButton
        statusOverlay.isHidden = true
        NSLayoutConstraint.activate([
            progress.widthAnchor.constraint(equalToConstant: 20),
            progress.heightAnchor.constraint(equalToConstant: 20)
        ])
        let bottom = resultActions
        [layoutButton, sourceButton, NSView(), copyButton, translateButton, exportButton].forEach(bottom.addArrangedSubview)
        bottom.spacing = Design.Space.s
        let textContent = NSStackView(views: [scroll, bottom]); textContent.orientation = .vertical
        textContent.alignment = .centerX; textContent.spacing = Design.OCR.bottomActionsVerticalInset; textContent.translatesAutoresizingMaskIntoConstraints = false
        textPanel.cornerRadius = Design.Radius.block
        textPanel.addSubview(textContent)
        NSLayoutConstraint.activate([
            textContent.leadingAnchor.constraint(equalTo: textPanel.leadingAnchor), textContent.trailingAnchor.constraint(equalTo: textPanel.trailingAnchor),
            textContent.topAnchor.constraint(equalTo: textPanel.topAnchor), textContent.bottomAnchor.constraint(equalTo: textPanel.bottomAnchor, constant: -Design.OCR.bottomActionsVerticalInset),
            scroll.widthAnchor.constraint(equalTo: textContent.widthAnchor),
            bottom.leadingAnchor.constraint(equalTo: textPanel.leadingAnchor, constant: Design.Space.l),
            bottom.trailingAnchor.constraint(equalTo: textPanel.trailingAnchor, constant: -Design.Space.l)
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
                imagePreview.topAnchor.constraint(equalTo: imagePanel.topAnchor, constant: Design.Space.s),
                imagePreview.bottomAnchor.constraint(equalTo: imagePanel.bottomAnchor, constant: -Design.Space.s)
            ])
        }
        if showsOriginal { split.addSubview(imagePanel) }
        split.addSubview(textPanel)
        let root = NSStackView(views: [top, split]); root.orientation = .vertical
        placeStatusRow()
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
        super.showWindow(sender)
        hasShown = true
        updatePreviewAnalysis()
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
    @objc private func captureOverlayDidBecomeKey(_ notification: Notification) {
        guard let overlay = notification.object as? ScreenshotEditorOverlayPanel, overlay.frozenBackdrop != nil else { return }
        // Screenshot overlays become key only after the frozen desktop is available.
        dismissForOutsideClick(overlay)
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
    /// Pinning belongs to the window session when a new image replaces its content.
    func inheritPinState(from previous: ScreenshotOCRWindowController?) {
        if let previous, previous !== self { setPinned(previous.isPinned, animated: false) }
    }

    @objc func togglePin() { setPinned(!isPinned, animated: true) }

    private func setPinned(_ pinned: Bool, animated: Bool) {
        guard isPinned != pinned else { return }
        isPinned = pinned
        window?.level = pinned ? .floating : .normal
        pinButton.setSymbol(pinned ? "pin.fill" : "pin", animated: animated)
        if animated, pinned { pinButton.wiggle() }
        pinButton.setThemeTint(pinned ? .accent : .inkSecondary)
        pinButton.setAccessibilityValue(pinned ? L10n.text("pinned") : L10n.text("unpinned"))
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
        placeStatusRow()
        restoreSplitPosition()
        restoringGeometry = false
        updateOriginalButton(); saveGeometry()
    }
    private func placeStatusRow() {
        NSLayoutConstraint.deactivate(statusPlacement)
        statusOverlay.removeFromSuperview()
        let pane = showsOriginal ? imagePanel : textPanel
        let edge = showsOriginal ? imagePanel.bottomAnchor : resultActions.topAnchor
        pane.addSubview(statusOverlay, positioned: .above, relativeTo: nil)
        statusPlacement = [
            statusOverlay.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: Design.Space.l),
            statusOverlay.trailingAnchor.constraint(lessThanOrEqualTo: pane.trailingAnchor, constant: -Design.Space.l),
            statusOverlay.bottomAnchor.constraint(equalTo: edge, constant: -Design.Space.s)
        ]
        NSLayoutConstraint.activate(statusPlacement)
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
    private func refreshRecognitionLanguage() {
        let value = defaults?.string(forKey: OCRRecognitionLanguages.preferenceKey) ?? LanguageCatalog.automatic
        selectLanguage(supportedLanguages.contains(value) ? value : LanguageCatalog.automatic)
    }

    func selectLanguage(_ value: String) {
        guard originalImageSize != nil,
              value == LanguageCatalog.automatic || supportedLanguages.contains(value), value != language else { return }
        discardPendingRecognition(resumePreview: false)
        language = value
        imagePreview?.setPresentationActive(false)
        imagePreview?.recognitionLanguage = value
        recognizeLocal(display: displayedAI == nil)
    }
    func refreshInterfaceLanguage() {
        window?.title = L10n.text("recognizeText")
        textView.setAccessibilityLabel(L10n.text("recognizedTextEditable"))
        openButton.updateLocalizedLabel(L10n.text("openImage"))
        copyButton.updateLocalizedLabel(L10n.text("copyText"))
        translateButton.updateLocalizedLabel(L10n.text("translate"))
        exportButton.updateLocalizedLabel(L10n.text("exportText"))
        sourceButton.setAccessibilityLabel(L10n.text("ocr.source"))
        cancelButton.title = L10n.text("cancel")
        pinButton.updateLocalizedLabel(L10n.text("pinWindow2"))
        pinButton.setAccessibilityValue(isPinned ? L10n.text("pinned") : L10n.text("unpinned"))
        originalButton.updateLocalizedLabel(L10n.text("originalImage"))
        layoutButton.setAccessibilityLabel(L10n.text("layout"))
        imagePreview?.refreshInterfaceLanguage()
        updateLayoutButton()
        updateOriginalButton()
        updateActions()
    }

    func observeAIServiceChanges(_ publisher: AnyPublisher<Void, Never>) {
        serviceObserver = publisher.sink { [weak self] in
            self?.refreshServices()
        }
    }

    private func refreshServices() {
        availableServices = aiServices()
        aiResults = aiResults.filter { id, cached in
            availableServices.contains { $0.id == id && $0.identity == cached.origin.identity }
        }
        if let pendingAI, !availableServices.contains(where: { $0.id == pendingAI.id && $0.identity == pendingAI.identity }) {
            cancelPendingRecognition()
        }
        updateActions()
    }

    private func recognizeLocal(display: Bool = true) {
        displaysPendingLocal = display
        recognize(ai: nil) { recognizer(language, OCRPreferences.recognizeQR.isEnabled(in: defaults)) }
    }

    private func showCached(_ layout: LayoutSource, origin: AIResultSource?) {
        progressKey = nil
        setEditorState(EditorState(text: layout.formatted(as: layoutMode), source: layout,
                                   mode: layoutMode, aiOrigin: origin), action: L10n.text("ocr.switchResult"))
        updateActions()
    }

    func aiServiceMenu() -> NSMenu {
        refreshServices()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let hasImage = image != nil || compressedImage != nil
        let local = OCRMenuItem(title: L10n.text("ocr.localResult")) { [weak self] in
            guard let self, !self.isRecognizing else { return }
            if let cached = self.localResults[self.language] { self.showCached(cached, origin: nil) }
            else { self.recognizeLocal() }
        }
        local.state = displayedAI == nil ? .on : .off
        local.isEnabled = hasImage && !isRecognizing
        menu.addItem(local)
        for service in availableServices {
            let item = OCRMenuItem(title: service.name) { [weak self] in self?.selectService(service, force: false) }
            item.state = displayedAI?.id == service.id ? .on : .off
            item.isEnabled = hasImage && !isRecognizing
            item.toolTip = service.host
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let retry = OCRMenuItem(title: L10n.text("recognizeAgain")) { [weak self] in self?.rerunCurrentSource() }
        retry.isEnabled = hasImage && !isRecognizing && (displayedAI == nil
            || availableServices.contains { $0.id == displayedAI?.id })
        menu.addItem(retry)
        if availableServices.isEmpty, onOpenOCRServices != nil {
            menu.addItem(OCRMenuItem(title: L10n.text("ocr.addService")) { [weak self] in self?.onOpenOCRServices?() })
        }
        return menu
    }

    @objc private func showSourceMenu() {
        _ = sourceButton.accessibilityPerformPress()
    }

    private func selectService(_ service: OCRAIService, force: Bool) {
        guard !isRecognizing else { return }
        refreshServices()
        guard availableServices.contains(where: { $0.id == service.id && $0.identity == service.identity }) else {
            progressKey = "ocr.serviceChanged"
            updateActions()
            return
        }
        if !force, let cached = aiResults[service.id], cached.origin.identity == service.identity {
            showCached(cached.layout, origin: cached.origin)
            return
        }
        recognize(ai: .init(id: service.id, name: service.name, identity: service.identity), makeWorker: service.makeRecognizer)
    }

    private func rerunCurrentSource() {
        guard !isRecognizing else { return }
        if let displayedAI {
            refreshServices()
            guard let service = availableServices.first(where: { $0.id == displayedAI.id }) else { return }
            selectService(service, force: true)
        } else { recognizeLocal() }
    }

    private func recognize(ai: AIResultSource?, makeWorker: () throws -> any TextRecognizing) {
        guard !isRecognizing else { return }
        let usingAI = ai != nil
        let worker: any TextRecognizing
        do { worker = try makeWorker() }
        catch {
            progressKey = (error as? TranslationError)?.issue == .key("ocr.serviceChanged")
                ? "ocr.serviceChanged" : "ocr.aiFailed"
            updateActions()
            return
        }
        cancelRecognition()
        cancelImageCompression()
        restoreOriginalIfNeeded()
        let failure = usingAI ? "ocr.aiFailed" : "ocr.recognitionFailed"
        guard let image else {
            progressKey = failure; finishRecognition(); return
        }
        let token = generation
        isRecognizingWithAI = usingAI
        pendingAI = ai
        pendingSourceName = ai?.name
        let recognitionLanguage = language, recognitionLog = recognitionLog
        isRecognizing = true
        updatePreviewAnalysis()
        progress.isHidden = false; progress.startAnimation(nil)
        progressKey = nil; updateActions()
        let waitsForFirstText = !showsOriginal && layoutSource == nil
            && worker is ScreenshotImageTextRecognizer
        task = Task { [weak self, weak imagePreview] in
            do {
                await imagePreview?.waitForAnalysisToFinish()
                try Task.checkCancellation()
                let graphicsBaseline = waitsForFirstText ? OCRResultPresentation.graphicsFootprint() : nil
                let result: RecognizedOCRText
                if let bands = image.screenshotBands, let local = worker as? ScreenshotImageTextRecognizer {
                    result = try await recognitionLog.measure { try await local.recognizeText(in: bands) }
                } else {
                    let raster: CGImage?
                    if let bands = image.screenshotBands, usingAI {
                        raster = bands.scaledRaster(by: min(1, 2_048 / CGFloat(max(bands.width, bands.height))))
                    } else { raster = ScreenshotSaving.cgImage(image) }
                    guard let raster else { throw OCRFailure.imageUnavailable }
                    // The AI services report their own requests; this log covers on-device recognition.
                    result = usingAI ? try await worker.recognizeText(in: raster)
                        : try await recognitionLog.measure { try await worker.recognizeText(in: raster) }
                }
                if let graphicsBaseline {
                    try Task.checkCancellation()
                    if self?.window?.isVisible == true {
                        try await OCRResultPresentation.waitForGraphics(from: graphicsBaseline)
                    }
                }
                guard let self, self.generation == token, !Task.isCancelled else { return }
                let source = LayoutSource(text: result.text, lines: result.lines, isAITranscription: usingAI)
                if let ai {
                    guard self.aiServices().contains(where: { $0.id == ai.id && $0.identity == ai.identity }) else {
                        self.cancelPendingRecognition()
                        return
                    }
                    self.aiResults[ai.id] = (source, ai)
                } else { self.localResults[recognitionLanguage] = source }
                if usingAI || self.displaysPendingLocal {
                    // AppKit requires editability for the controlled replacement below.
                    self.textView.isEditable = true
                    let mode = self.layoutMode
                    let formatted = source.formatted(as: mode)
                    self.setEditorState(EditorState(text: formatted, source: source, mode: mode, aiOrigin: ai),
                                        action: L10n.text(usingAI ? "ocr.aiAction" : "recognizeAgain"))
                    if self.textView.string == formatted { self.copyCompletedRecognition() }
                }
                self.progressKey = nil; self.finishRecognition()
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                let issue = (error as? TranslationError)?.issue
                let imageFailures = ["ocr.modelDoesNotSupportImages", "ocr.imageInputUnsupported"]
                self.progressKey = (error as? ScreenshotTranslationError) == .noText ? "noTextWasRecognizedInTheSelected"
                    : imageFailures.first { issue == .key($0) } ?? failure
                self.finishRecognition()
            }
        }
    }
    private func refreshOriginalTextSelection() {
        imagePreview?.setAnalysisEnabled(OCRPreferences.selectOriginalText.isEnabled(in: defaults))
    }

    private func updatePreviewAnalysis() {
        imagePreview?.setPresentationActive(window?.isVisible == true && !isRecognizing)
    }

    func copyCompletedRecognition() {
        guard OCRPreferences.autoCopyResult.isEnabled(in: defaults),
              !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = copy(textView.string)
    }

    private func finishRecognition(resumePreview: Bool = true) {
        task = nil; isRecognizingWithAI = false; isRecognizing = false
        pendingAI = nil; pendingSourceName = nil
        progress.stopAnimation(nil); progress.isHidden = true; updateActions()
        if resumePreview { updatePreviewAnalysis() }
        if hasShown, window?.isVisible == false { scheduleImageCompression() }
    }
    func applyLayout(_ mode: OCRResultLayout) {
        guard canApplyLayout else { return }
        let source = layoutSource ?? LayoutSource(text: textView.string)
        setEditorState(EditorState(text: source.formatted(as: mode), source: source, mode: mode, aiOrigin: displayedAI), action: mode.title)
    }
    private func updateLayoutButton() {
        layoutButton.apply(.init(name: layoutMode.title, note: nil),
                           help: L10n.format("layout2", layoutMode.title))
    }
    func layoutMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self
        menu.autoenablesItems = false
        for mode in OCRResultLayout.allCases {
            let item = OCRMenuItem(title: mode.title) { [weak self] in self?.applyLayout(mode) }
            item.state = mode == layoutMode ? .on : .off
            item.isEnabled = canApplyLayout
            menu.addItem(item)
        }
        return menu
    }
    @objc private func showLayoutMenu() {
        guard canApplyLayout else { return }
        _ = layoutButton.accessibilityPerformPress()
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
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: ThemeManager.shared.palette.ink]
        attributes[.font] = textView.font
        storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: attributes))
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
    private var canApplyLayout: Bool {
        !isRecognizing && textView.string.contains { !$0.isWhitespace }
    }

    private func applyContentFontSize(_ points: Double) {
        let wasReplacingText = replacingText
        replacingText = true
        textView.applyContentFont(.systemFont(ofSize: CGFloat(points)))
        replacingText = wasReplacingText
    }

    private func statusTextColor(in palette: ThemePalette) -> NSColor {
        !isRecognizing && progressKey != nil ? palette.error : palette.inkSecondary
    }

    private func updateActions() {
        copyButton.isEnabled = !textView.string.isEmpty; translateButton.isEnabled = !textView.string.isEmpty
        exportButton.isEnabled = !textView.string.isEmpty; layoutButton.isEnabled = canApplyLayout
        let hasImage = image != nil || compressedImage != nil
        let sourceName = displayedAI.map { origin in
            availableServices.first { $0.id == origin.id }?.name ?? origin.name
        } ?? L10n.text("ocr.localResult")
        let canAddService = availableServices.isEmpty && onOpenOCRServices != nil
        sourceButton.isHidden = !hasImage && !canAddService
        sourceButton.showsChevron = true
        sourceButton.isEnabled = (hasImage || canAddService) && !isRecognizing
        sourceButton.apply(.init(name: sourceName, note: nil), help: L10n.format("ocr.currentSource", sourceName))
        textView.isEditable = !isRecognizing
        progressLabel.textColor = statusTextColor(in: ThemeManager.shared.palette)
        progressLabel.stringValue = isRecognizing
            ? L10n.format("ocr.recognizingWith", pendingSourceName ?? L10n.text("ocr.localResult"))
            : progressKey.map(L10n.text) ?? ""
        cancelButton.isHidden = !isRecognizing
        statusOverlay.isHidden = progressLabel.stringValue.isEmpty
    }
    func hideIfUnpinned() {
        guard !isPinned, window?.isVisible == true else { return }
        hide()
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
        localResults.removeAll(); aiResults.removeAll(); displayedAI = nil
        serviceObserver = nil; defaultsObserver = nil; contentFontObserver = nil
        textView.string = ""
        textView.undoManager?.removeAllActions()
        progressKey = nil
        finishRecognition(resumePreview: false)
    }

    private func cancelRecognition() { generation = UUID(); task?.cancel(); task = nil }
    private func cancelAIRecognition() {
        guard isRecognizingWithAI else { return }
        cancelPendingRecognition()
    }
    @objc func cancelPendingRecognition() { discardPendingRecognition(resumePreview: true) }

    private func discardPendingRecognition(resumePreview: Bool) {
        guard isRecognizing else { return }
        cancelRecognition(); progressKey = nil; finishRecognition(resumePreview: resumePreview)
    }
    private func stopOutsideMonitoring() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
    }

    private func scheduleImageCompression() {
        guard compressionTask == nil, !compressionUnavailable, !isRecognizing,
              let image, image.screenshotBands == nil, image.representations.count == 1, imagePreview?.hasActiveTextSelection != true else { return }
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

private final class OCRStatusOverlay: NSStackView {
    weak var action: NSButton?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let action, let hit = super.hitTest(point),
              hit === action || hit.isDescendant(of: action) else { return nil }
        return hit
    }
}

private final class OCRCancelButton: NSButton {
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += Design.Space.xs
        return size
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
            case "z":
                if isEditable {
                    if modifiers.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
                }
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

/// Persists display preferences; never saves images or recognized text.
enum OCRWindowPreferences {
    static let showOriginal = "ocr.showOriginal.v1"
    static let frame = "ocr.windowFrame.v1"
    // Used only for reading legacy window geometry.
    static let textFrame = "ocr.windowFrame.text.v1"
    static let comparisonFrame = "ocr.windowFrame.comparison.v1"
    static let splitRatio = "ocr.splitRatio.v1"
}
