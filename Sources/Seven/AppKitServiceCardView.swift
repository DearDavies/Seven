import AppKit

struct AppKitServiceCardUpdate {
    let structuralChange: Bool
}

@MainActor
final class AppKitServiceCardView: LayerBackedView, ThemeApplying {
    static let headerHeight: CGFloat = 38

    private let model: TranslationModel
    private let provider: TranslationProviderID
    private let header = ServiceHeaderClickView()
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let speechButton = SpeechToggleButton(label: L10n.text("readTranslationAloud"))
    private let copyButton = AnimatedSymbolButton(symbol: "doc.on.doc", label: L10n.text("copyTranslation"), weight: .medium, scale: .small)
    private let modeButton = AnimatedSymbolButton(symbol: "filemenu.and.selection", label: L10n.text("serviceCardMode"), weight: .medium, scale: .small)
    private let chevronButton = AnimatedSymbolButton(symbol: "chevron.right", label: L10n.text("expandTranslation"), size: 11)
    private let bodyContainer = FlippedView()
    private let bodyView: AppKitServiceBodyView
    private var cardHeightConstraint: NSLayoutConstraint!
    private var bodyHeight: CGFloat = 0
    private var bodyContentHeight: CGFloat = 0
    private var lastResult: TranslationServiceResult?
    private var bodyNeedsLanguageRefresh = false
    private var lastDictionaryPreferences: AppKitServiceBodyView.DictionaryPreferences?
    private var lastShowsBody = false
    private var lastMarkdownEnabled = false
    private var canToggle = false
    private var progressRunning = false
    private var isHeaderHovered = false
    private var isModeMenuOpen = false
    private var lastModeButtonTargetAlpha: CGFloat = 0

    var layoutHeightConstraints: [NSLayoutConstraint] { [cardHeightConstraint] }
    var renderedHeight: CGFloat { cardHeightConstraint.constant }
    private static let bodyHorizontalInsets = Design.Space.blockInset * 2
    private var bodyMeasurementWidth: CGFloat {
        let cardWidth = bounds.width > 1 ? bounds.width : TranslationPanelSize.defaultContentWidth
        return max(180, cardWidth - Self.bodyHorizontalInsets)
    }
    var isRevealing: Bool { bodyView.isRevealing }
    var onVisibleTextChange: (() -> Void)?
    var onMarkdownReflow: (() -> Void)?
    var onPreferredHeightChange: ((CGFloat, Bool) -> Void)?
    private(set) var preferredHeight: CGFloat = headerHeight

    init(model: TranslationModel, provider: TranslationProviderID) {
        self.model = model
        self.provider = provider
        self.bodyView = AppKitServiceBodyView(model: model)
        super.init(frame: .zero)
        ThemeManager.shared.register(self)
        cornerRadius = Design.Radius.block
        translatesAutoresizingMaskIntoConstraints = false

        header.translatesAutoresizingMaskIntoConstraints = false
        header.onClick = { [weak self] in self?.toggle() }
        header.onHoverChange = { [weak self] hovered in
            guard let self else { return }
            self.isHeaderHovered = hovered
            self.updateModeButtonState(animated: true)
        }
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.wantsLayer = true
        bodyContainer.layer?.masksToBounds = true
        bodyView.autoresizingMask = [.width]
        bodyContainer.addSubview(bodyView)
        addSubview(header)
        addSubview(bodyContainer)

        bodyView.onVisibleTextChange = { [weak self] in
            self?.onVisibleTextChange?()
        }
        bodyView.onMarkdownReflow = { [weak self] in self?.onMarkdownReflow?() }
        bodyView.onMarkdownSpeechChange = { [weak self] in self?.updateSpeechButton() }
        configureHeader()
        cardHeightConstraint = heightAnchor.constraint(equalToConstant: Self.headerHeight)
        NSLayoutConstraint.activate([
            cardHeightConstraint,
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            bodyContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyContainer.topAnchor.constraint(equalTo: header.bottomAnchor),
            bodyContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    func applyTheme(_ palette: ThemePalette) {
        fillColor = palette.blockFill
        titleField.textColor = palette.ink
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func apply(
        _ result: TranslationServiceResult,
        hasCurrentResult: Bool,
        suppressBody: Bool,
        animated: Bool
    ) -> AppKitServiceCardUpdate {
        let previousShowsBody = lastShowsBody
        let persistedExpanded = model.isServiceExpanded(result.id)
        let visibleExpanded = ServiceResultPresentationPolicy.visibleExpanded(
            persistedExpanded: persistedExpanded,
            phase: result.phase
        )
        let showsBody = ServiceResultPresentationPolicy.showsBody(
            visibleExpanded: visibleExpanded,
            hasCurrentResult: hasCurrentResult,
            clearTransitionActive: suppressBody,
            phase: result.phase
        )
        canToggle = !model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        header.acceptsClick = canToggle
        chevronButton.isEnabled = canToggle
        titleField.stringValue = result.title
        iconView.image = BrandIconRenderer.image(provider: result.id, serviceName: model.instance(result.id)?.brandName ?? result.title, size: Design.Icon.brand)
        updateProgress()
        let showsActions = showsBody && !result.text.isEmpty
        speechButton.alphaValue = showsActions ? 1 : 0
        copyButton.alphaValue = showsActions ? 1 : 0
        speechButton.isEnabled = showsActions
        copyButton.isEnabled = showsActions
        // Rotate the same ">" 90° around its center to point downward; skip animation on initial display.
        chevronButton.setRotation(degrees: showsBody ? 90 : 0, animated: window != nil)
        chevronButton.updateLocalizedLabel(visibleExpanded ? L10n.text("collapseTranslation") : L10n.text("expandTranslation"))
        header.toolTip = canToggle ? chevronButton.toolTip : L10n.text("enterTextToUseThisService")
        header.setAccessibilityLabel(
            canToggle ? "\(result.title)，\(chevronButton.toolTip!)" : L10n.format("enterTextToUseThisService2", String(describing: result.title))
        )

        bodyView.renderingSuspended = !showsBody
        let dictionaryPreferences = result.id == .youdao && result.dictionaryEntry != nil
            ? AppKitServiceBodyView.DictionaryPreferences(model) : nil
        let markdownEnabled = result.markdownOutput != nil && model.rendersCustomResultsAsMarkdown
        let bodyChanged = lastMarkdownEnabled != markdownEnabled || bodyNeedsLanguageRefresh || lastResult != result
            || showsBody != previousShowsBody || lastDictionaryPreferences != dictionaryPreferences
        if showsBody && bodyChanged {
            bodyNeedsLanguageRefresh = false
            bodyView.apply(result)
        }
        lastDictionaryPreferences = dictionaryPreferences
        lastResult = result
        lastShowsBody = showsBody
        lastMarkdownEnabled = markdownEnabled
        bodyView.setAccessibilityHidden(!showsBody)
        bodyView.setAccessibilityExposed(showsBody)
        updateSpeechButton()
        updateModeButtonAccessibility()
        updateModeButtonState(animated: false)

        updateProgress()
        let nextBodyHeight: CGFloat
        if showsBody {
            bodyContentHeight = ceil(bodyView.measuredHeight(for: bodyMeasurementWidth))
            nextBodyHeight = bodyContentHeight + 16
        } else {
            nextBodyHeight = 0
        }
        _ = setBodyHeight(nextBodyHeight, animated: animated)
        return AppKitServiceCardUpdate(
            structuralChange: previousShowsBody != showsBody
        )
    }

    override func layout() {
        super.layout()
        let width = max(0, bodyContainer.bounds.width - Self.bodyHorizontalInsets)
        bodyView.frame = NSRect(x: Design.Space.blockInset, y: 2, width: width, height: bodyContentHeight)
    }

    func readingAnchor(at y: CGFloat, in document: NSView) -> (() -> CGFloat?) {
        if lastShowsBody, let anchor = bodyView.readingAnchor(at: y, in: document) { return anchor }
        let offset = convert(NSPoint(x: 0, y: y), from: document).y
        return { [weak self, weak document] in
            guard let self, let document, self.superview != nil else { return nil }
            return document.convert(NSPoint(x: 0, y: offset), from: self).y
        }
    }

    func updateVisibleBodyHeight() {
        updateProgress()
        guard lastShowsBody else { return }
        bodyContentHeight = ceil(bodyView.measuredHeight(for: bodyMeasurementWidth))
        _ = setBodyHeight(bodyContentHeight + 16, animated: false)
        needsLayout = true
    }

    func applyContentFontSize(_ size: CGFloat) {
        bodyView.applyContentFontSize(size)
        updateVisibleBodyHeight()
    }

    private func updateProgress() {
        let running = lastResult?.phase.isRunning == true || bodyView.isRevealing
        progress.alphaValue = running ? 1 : 0
        if running != progressRunning {
            progressRunning = running
            running ? progress.startAnimation(nil) : progress.stopAnimation(nil)
        }
    }

    private func configureHeader() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityHidden(true)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = Design.Text.title.nsFont
        titleField.lineBreakMode = .byTruncatingTail
        progress.style = .spinning
        progress.controlSize = .small
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.isDisplayedWhenStopped = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let leftStack = NSStackView(views: [iconView, titleField, progress, spacer])
        leftStack.orientation = .horizontal
        leftStack.spacing = Design.Space.s
        leftStack.alignment = .centerY
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        let rightStack = NSStackView(views: [speechButton, copyButton, chevronButton])
        rightStack.orientation = .horizontal
        rightStack.spacing = Design.Space.xs
        rightStack.alignment = .centerY
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(leftStack)
        header.addSubview(rightStack)
        // Overlay the collapsed-only mode button on the copy button's slot immediately left of the chevron so expanded cards keep zero gap.
        header.addSubview(modeButton)
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Design.Space.blockInset),
            leftStack.topAnchor.constraint(equalTo: header.topAnchor),
            leftStack.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            leftStack.trailingAnchor.constraint(equalTo: rightStack.leadingAnchor, constant: -Design.Space.s),
            rightStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -Design.Space.iconButtonEdge),
            rightStack.topAnchor.constraint(equalTo: header.topAnchor),
            rightStack.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Design.Icon.brand),
            iconView.heightAnchor.constraint(equalToConstant: Design.Icon.brand),
            progress.widthAnchor.constraint(equalToConstant: 14),
            progress.heightAnchor.constraint(equalToConstant: 14),
            speechButton.widthAnchor.constraint(equalToConstant: Design.Icon.cardActionSize),
            speechButton.heightAnchor.constraint(equalToConstant: Design.Icon.cardActionSize),
            copyButton.widthAnchor.constraint(equalToConstant: Design.Icon.cardActionSize),
            copyButton.heightAnchor.constraint(equalToConstant: Design.Icon.cardActionSize),
            modeButton.centerXAnchor.constraint(equalTo: copyButton.centerXAnchor),
            modeButton.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            modeButton.widthAnchor.constraint(equalToConstant: Design.Icon.cardActionSize),
            modeButton.heightAnchor.constraint(equalToConstant: Design.Icon.cardActionSize),
            // The chevron glyph is narrow; shrink button width to 16 so its trailing edge matches the speak/copy icons (~13), symmetric with the 12 pt leading icon.
            chevronButton.widthAnchor.constraint(equalToConstant: 16),
            chevronButton.heightAnchor.constraint(equalToConstant: 26)
        ])
        speechButton.target = self
        speechButton.action = #selector(toggleSpeech)
        copyButton.target = self
        copyButton.action = #selector(copyResult)
        modeButton.target = self
        modeButton.action = #selector(showModeMenu)
        modeButton.sendAction(on: [.leftMouseDown])
        chevronButton.target = self
        chevronButton.action = #selector(toggleFromButton)
        updateModeButtonAccessibility()
        updateModeButtonState(animated: false)
    }

    @discardableResult
    private func setBodyHeight(_ value: CGFloat, animated: Bool) -> Bool {
        let normalized = max(0, value)
        guard abs(bodyHeight - normalized) > 0.5 else { return false }
        bodyHeight = normalized
        preferredHeight = Self.headerHeight + normalized
        cardHeightConstraint.constant = preferredHeight
        onPreferredHeightChange?(preferredHeight, animated)
        return true
    }

    private func toggle() {
        guard canToggle else { return }
        model.setServiceExpanded(provider, expanded: !model.isServiceExpanded(provider))
    }

    @objc private func toggleFromButton() { toggle() }

    @objc private func toggleSpeech() {
        guard let result = lastResult else { return }
        model.speech.toggle(
            content: speechContent,
            text: bodyView.speechText(for: result),
            declaredLanguage: provider == .ecdict ? nil : (model.resolvedTarget ?? model.target)
        )
        updateSpeechButton()
    }

    @objc private func copyResult() {
        if model.copyResult(provider) { copyButton.flashConfirmation() }
    }

    @objc private func showModeMenu() {
        guard !lastShowsBody else { return }
        let menu = makeModeMenu()
        isModeMenuOpen = true
        updateModeButtonState(animated: false)
        let anchorY = modeButton.isFlipped ? modeButton.bounds.maxY + Design.Space.xs : modeButton.bounds.minY - Design.Space.xs
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchorY), in: modeButton)
        isModeMenuOpen = false
        if let window = header.window {
            let point = header.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            isHeaderHovered = header.bounds.contains(point)
        } else {
            isHeaderHovered = false
        }
        header.syncHovered(isHeaderHovered)
        updateModeButtonState(animated: true)
    }

    @objc private func selectCardMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = ServiceCardMode(rawValue: raw) else { return }
        model.setServiceCardMode(provider, mode: mode)
        updateModeButtonAccessibility()
    }

    internal func makeModeMenu() -> NSMenu {
        let menu = NSMenu()
        let currentMode = model.serviceCardMode(provider)
        for mode in ServiceCardMode.allCases {
            let item = NSMenuItem(title: mode.menuTitle, action: #selector(selectCardMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == currentMode ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func updateModeButtonAccessibility() {
        let modeTitle = model.serviceCardMode(provider).title
        let tip = L10n.format("serviceCardModeTooltip", modeTitle)
        modeButton.updateLocalizedLabel(L10n.text("serviceCardMode"), toolTip: tip)
        modeButton.setAccessibilityValue(modeTitle)
    }

    private func updateModeButtonState(animated: Bool) {
        let collapsed = !lastShowsBody
        if !collapsed { isModeMenuOpen = false }
        modeButton.isHidden = !collapsed
        modeButton.isEnabled = collapsed
        let targetAlpha: CGFloat = collapsed && (isHeaderHovered || isModeMenuOpen) ? 1 : 0
        guard targetAlpha != lastModeButtonTargetAlpha || abs(modeButton.alphaValue - targetAlpha) > 0.01 else {
            return
        }
        lastModeButtonTargetAlpha = targetAlpha
        if animated, collapsed, !Design.Motion.reduced, window != nil {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.Motion.fast
                modeButton.animator().alphaValue = targetAlpha
            }
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                modeButton.animator().alphaValue = targetAlpha
            }
            modeButton.alphaValue = targetAlpha
        }
    }

    private var speechContent: SpeechContent { .result(of: provider) }

    func refreshInterfaceLanguage() {
        copyButton.updateLocalizedLabel(L10n.text("copyTranslation"))
        updateModeButtonAccessibility()
        bodyNeedsLanguageRefresh = true
        bodyView.invalidateLocalizedActions()
    }

    private func updateSpeechButton() {
        let text = lastResult.map { bodyView.speechText(for: $0) } ?? ""
        let language = provider == .ecdict ? nil : (model.resolvedTarget ?? model.target)
        speechButton.isEnabled = lastShowsBody && model.speech.canSpeak(text: text, declaredLanguage: language)
        speechButton.apply(
            model.speech.appearance(for: speechContent),
            symbol: model.speech.icon(for: speechContent),
            label: model.speech.availabilityLabel(content: speechContent, text: text, declaredLanguage: language)
        )
    }

#if DEBUG
    func setHeaderHoveredForTesting(_ hovered: Bool) {
        header.syncHovered(hovered)
        isHeaderHovered = hovered
        updateModeButtonState(animated: false)
    }
#endif
}

private final class ServiceHeaderClickView: FlippedView {
    var onClick: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var acceptsClick = true
    private var hoverArea: NSTrackingArea?
    private var isHovered = false

    func syncHovered(_ hovered: Bool) {
        isHovered = hovered
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        var inside = false
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            inside = bounds.contains(point)
            if inside {
                options.insert(.assumeInside)
            }
        }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        if window != nil, inside != isHovered {
            isHovered = inside
            onHoverChange?(inside)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, isHovered {
            isHovered = false
            onHoverChange?(false)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        // Child SymbolButtons forward their own tracking events up the responder chain; ignore them so moving across buttons does not flicker the header hover state.
        guard let hoverArea, event.trackingArea === hoverArea else { return }
        guard !isHovered else { return }
        isHovered = true
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard let hoverArea, event.trackingArea === hoverArea else { return }
        guard isHovered else { return }
        isHovered = false
        onHoverChange?(false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // Only invisible buttons (such as collapsed speech/copy buttons or unhovered mode button) pass clicks through to toggle the card;
        // visible disabled buttons (such as unavailable speech on an expanded card) still absorb clicks.
        if let button = hit as? NSButton, !button.isHidden, button.alphaValue > 0.01 { return button }
        return acceptsClick && bounds.contains(point) ? self : nil
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard acceptsClick else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        if let button = hitTest(point) as? NSButton, !button.isHidden, button.alphaValue > 0.01 { return }
        onClick?()
    }
}
