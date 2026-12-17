import AppKit
import QuartzCore

/// Theme-aware pill switch that keeps its active accent color inside non-activating floating panels
/// (native NSSwitch turns inactive gray whenever its hosting panel is not key).
@MainActor
final class ScreenRecordingOptionSwitch: NSControl, ThemeApplying {
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            updateAppearance(animated: window != nil && !Design.Motion.reduced)
            setAccessibilityValue(isOn ? 1 : 0)
        }
    }

    var onToggle: ((Bool) -> Void)?

    private var palette = ThemePalette.system
    private let trackLayer = CALayer()
    private let knobLayer = CALayer()

    override var isEnabled: Bool {
        didSet { updateAppearance(animated: false) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityValue(0)

        let width = Design.ScreenRecording.optionsSwitchWidth
        let height = Design.ScreenRecording.optionsSwitchHeight
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: height)
        ])

        trackLayer.cornerRadius = height / 2
        knobLayer.backgroundColor = Design.ScreenRecording.optionsSwitchKnobFill.cgColor
        knobLayer.shadowColor = Design.ScreenRecording.countdownShadowColor.cgColor
        knobLayer.shadowOpacity = 0.22
        knobLayer.shadowRadius = 1.5
        knobLayer.shadowOffset = CGSize(width: 0, height: -0.5)

        layer?.addSublayer(trackLayer)
        layer?.addSublayer(knobLayer)
        ThemeManager.shared.register(self)
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        updateAppearance(animated: false)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        updateAppearance(animated: false)
    }

    func setOn(_ value: Bool, animated: Bool) {
        if isOn == value {
            updateAppearance(animated: false)
            return
        }
        isOn = value
        if !animated {
            updateAppearance(animated: false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        toggle()
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.keyCode == 49 {
            toggle()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        toggle()
        return true
    }

    private func toggle() {
        isOn.toggle()
        onToggle?(isOn)
    }

    private func updateAppearance(animated: Bool) {
        let w = bounds.width > 0 ? bounds.width : Design.ScreenRecording.optionsSwitchWidth
        let h = bounds.height > 0 ? bounds.height : Design.ScreenRecording.optionsSwitchHeight
        let inset = Design.ScreenRecording.optionsSwitchKnobInset
        let knobSize = max(4, h - inset * 2)
        let knobX = isOn ? (w - inset - knobSize) : inset

        let offTrackColor = palette.variant == .dark
            ? Design.ScreenRecording.optionsSwitchOffTrackDark
            : Design.ScreenRecording.optionsSwitchOffTrack
        let fillColor: CGColor = isOn
            ? palette.accent.cgColor
            : offTrackColor.cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(Design.Motion.fast)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        }
        trackLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        trackLayer.cornerRadius = h / 2
        trackLayer.backgroundColor = fillColor
        knobLayer.frame = CGRect(x: knobX, y: inset, width: knobSize, height: knobSize)
        knobLayer.cornerRadius = knobSize / 2
        layer?.opacity = isEnabled ? 1.0 : 0.45
        CATransaction.commit()
    }
}

/// Unified popover surface matching ScreenshotToolbarSurface fill & hairline border with a seamless pointer arrow.
@MainActor
final class ScreenRecordingPopoverSurface: ThemedDrawingView {
    enum ArrowEdge {
        case bottom
        case top
    }

    let cornerRadius: CGFloat
    let usesGroupedCanvas: Bool
    var arrowEdge: ArrowEdge = .bottom { didSet { if arrowEdge != oldValue { needsDisplay = true } } }
    var arrowCenterX: CGFloat = 0 { didSet { if abs(arrowCenterX - oldValue) > 0.25 { needsDisplay = true } } }

    var bodyRect: CGRect {
        let h = Design.ScreenRecording.popoverArrowHeight
        switch arrowEdge {
        case .bottom:
            return CGRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        case .top:
            return CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - h))
        }
    }

    init(cornerRadius: CGFloat, usesGroupedCanvas: Bool = false) {
        self.cornerRadius = cornerRadius
        self.usesGroupedCanvas = usesGroupedCanvas
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let fillPath = makePopoverPath(inset: 0)
        (usesGroupedCanvas ? theme.surface : theme.surfaceRaised).setFill()
        fillPath.fill()

        let strokeWidth = 1 / (window?.backingScaleFactor ?? 1)
        let strokePath = makePopoverPath(inset: strokeWidth / 2)
        theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).setStroke()
        strokePath.lineWidth = strokeWidth
        strokePath.lineJoinStyle = .round
        strokePath.stroke()
    }

    private func makePopoverPath(inset: CGFloat) -> NSBezierPath {
        let halfArrowW = Design.ScreenRecording.popoverArrowWidth / 2
        let body = bodyRect.insetBy(dx: inset, dy: inset)
        let r = min(max(0, cornerRadius - inset), min(body.width, body.height) / 2)
        let minTipX = body.minX + r + halfArrowW + 2
        let maxTipX = body.maxX - r - halfArrowW - 2
        let fallbackX = body.midX
        let tipX = maxTipX >= minTipX ? min(max(arrowCenterX, minTipX), maxTipX) : fallbackX
        let leftBaseX = tipX - halfArrowW
        let rightBaseX = tipX + halfArrowW

        let path = NSBezierPath()
        // Start at top-left after corner radius, trace clockwise in unflipped AppKit coords (y up).
        path.move(to: CGPoint(x: body.minX + r, y: body.maxY))

        if arrowEdge == .top {
            let tipY = bounds.maxY - inset
            path.line(to: CGPoint(x: leftBaseX, y: body.maxY))
            path.curve(
                to: CGPoint(x: tipX, y: tipY),
                controlPoint1: CGPoint(x: leftBaseX + halfArrowW * 0.42, y: body.maxY),
                controlPoint2: CGPoint(x: tipX - 2, y: tipY)
            )
            path.curve(
                to: CGPoint(x: rightBaseX, y: body.maxY),
                controlPoint1: CGPoint(x: tipX + 2, y: tipY),
                controlPoint2: CGPoint(x: rightBaseX - halfArrowW * 0.42, y: body.maxY)
            )
        }

        // Top edge to top-right corner.
        path.line(to: CGPoint(x: body.maxX - r, y: body.maxY))
        path.appendArc(
            withCenter: CGPoint(x: body.maxX - r, y: body.maxY - r),
            radius: r,
            startAngle: 90,
            endAngle: 0,
            clockwise: true
        )

        // Right edge to bottom-right corner.
        path.line(to: CGPoint(x: body.maxX, y: body.minY + r))
        path.appendArc(
            withCenter: CGPoint(x: body.maxX - r, y: body.minY + r),
            radius: r,
            startAngle: 0,
            endAngle: 270,
            clockwise: true
        )

        if arrowEdge == .bottom {
            let tipY = bounds.minY + inset
            path.line(to: CGPoint(x: rightBaseX, y: body.minY))
            path.curve(
                to: CGPoint(x: tipX, y: tipY),
                controlPoint1: CGPoint(x: rightBaseX - halfArrowW * 0.42, y: body.minY),
                controlPoint2: CGPoint(x: tipX + 2, y: tipY)
            )
            path.curve(
                to: CGPoint(x: leftBaseX, y: body.minY),
                controlPoint1: CGPoint(x: tipX - 2, y: tipY),
                controlPoint2: CGPoint(x: leftBaseX + halfArrowW * 0.42, y: body.minY)
            )
        }

        // Bottom edge to bottom-left corner.
        path.line(to: CGPoint(x: body.minX + r, y: body.minY))
        path.appendArc(
            withCenter: CGPoint(x: body.minX + r, y: body.minY + r),
            radius: r,
            startAngle: 270,
            endAngle: 180,
            clockwise: true
        )

        // Left edge back to top-left corner.
        path.line(to: CGPoint(x: body.minX, y: body.maxY - r))
        path.appendArc(
            withCenter: CGPoint(x: body.minX + r, y: body.maxY - r),
            radius: r,
            startAngle: 180,
            endAngle: 90,
            clockwise: true
        )
        path.close()
        return path
    }
}

/// Rounded inner group card sitting concentrically inside the arrowed floating options panel.
@MainActor
private final class ScreenRecordingPopoverGroupCard: ThemedDrawingView {
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat = Design.ScreenRecording.optionsGroupCardRadius) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        theme.surfaceRaised.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()

        let strokeWidth = 1 / (window?.backingScaleFactor ?? 1)
        let outlineBounds = bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
        let outlineRadius = max(0, cornerRadius - strokeWidth / 2)
        let outline = NSBezierPath(roundedRect: outlineBounds, xRadius: outlineRadius, yRadius: outlineRadius)
        theme.swatch.border.withAlphaComponent(Design.ScreenRecording.optionsGroupCardBorderOpacity).setStroke()
        outline.lineWidth = strokeWidth
        outline.stroke()
    }
}

/// Hairline horizontal divider aligned with the text column inside a concentric group card.
@MainActor
private final class ScreenRecordingPopoverRowDivider: ThemedDrawingView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let thickness = 1 / (window?.backingScaleFactor ?? 1)
        theme.separator.setFill()
        NSRect(x: 0, y: (bounds.height - thickness) / 2, width: bounds.width, height: thickness).fill()
    }
}

/// Floating pre-record options panel with a seamless pointer arrow and concentric grouped cards.
@MainActor
final class ScreenRecordingOptionsCardView: NSView, ThemeApplying {
    struct State: Equatable {
        var format: ScreenRecordingExportFormat
        var systemAudioEnabled: Bool
        var microphoneEnabled: Bool
        var showsClickRipple: Bool
        var showsKeystrokes: Bool
        var countdownDuration: ScreenRecordingCountdownDuration
    }

    var onToggleSystemAudio: ((Bool) -> Void)?
    var onToggleMicrophone: ((Bool) -> Void)?
    var onToggleClickRipple: ((Bool) -> Void)?
    var onToggleKeystrokes: ((Bool) -> Void)?
    var onSelectCountdown: ((ScreenRecordingCountdownDuration) -> Void)?

    private var state: State
    private var palette = ThemePalette.system

    private let surface = ScreenRecordingPopoverSurface(
        cornerRadius: Design.ScreenRecording.optionsSurfaceRadius,
        usesGroupedCanvas: true
    )
    private let stack = NSStackView()
    private var topStackConstraint: NSLayoutConstraint?
    private var bottomStackConstraint: NSLayoutConstraint?

    var shadowBodyFrame: CGRect { surface.bodyRect }
    var shadowCornerRadius: CGFloat { surface.cornerRadius }

    private let audioCard = ScreenRecordingPopoverGroupCard()
    private let audioCardStack = NSStackView()
    private var systemAudioRow: NSStackView?
    private var audioRowDivider: NSView?
    private var microphoneRow: NSStackView?
    private var gifAudioRow: NSStackView?
    private var audioCardShowsMP4Rows: Bool?

    private let systemAudioIcon = NSImageView()
    private let systemAudioLabel = NSTextField(labelWithString: "")
    private let systemAudioSwitch = ScreenRecordingOptionSwitch(frame: .zero)

    private let microphoneIcon = NSImageView()
    private let microphoneLabel = NSTextField(labelWithString: "")
    private let microphoneSwitch = ScreenRecordingOptionSwitch(frame: .zero)

    private let gifAudioIcon = NSImageView()
    private let gifAudioNote = NSTextField(labelWithString: "")

    private let visualsCard = ScreenRecordingPopoverGroupCard()
    private let clickRippleIcon = NSImageView()
    private let clickRippleLabel = NSTextField(labelWithString: "")
    private let clickRippleSwitch = ScreenRecordingOptionSwitch(frame: .zero)

    private let keystrokesIcon = NSImageView()
    private let keystrokesLabel = NSTextField(labelWithString: "")
    private let keystrokesSwitch = ScreenRecordingOptionSwitch(frame: .zero)

    private let countdownCard = ScreenRecordingPopoverGroupCard()
    private let countdownIcon = NSImageView()
    private let countdownHeader = NSTextField(labelWithString: "")
    private let countdownControl = SlidingSegmentedControl(size: .compact)

    private let cardWidth: CGFloat
    private let innerRowWidth: CGFloat

    init(state: State) {
        self.state = state
        let inset = Design.ScreenRecording.optionsCardInset
        self.cardWidth = Design.ScreenRecording.optionsCardWidth - inset * 2
        self.innerRowWidth = self.cardWidth - Design.ScreenRecording.optionsGroupCardPaddingH * 2
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupLayout()
        ThemeManager.shared.register(self)
        refreshInterfaceLanguage()
        syncControls()
    }

    required init?(coder: NSCoder) { nil }

    private func setupLayout() {
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.ScreenRecording.optionsGroupCardSpacing
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)

        for label in [systemAudioLabel, microphoneLabel, clickRippleLabel, keystrokesLabel] {
            label.font = Design.ScreenRecording.optionsRowFont
            label.lineBreakMode = .byTruncatingTail
        }
        gifAudioNote.font = Design.ScreenRecording.optionsCaptionFont
        gifAudioNote.lineBreakMode = .byTruncatingTail
        countdownHeader.font = Design.ScreenRecording.optionsSectionFont

        systemAudioSwitch.onToggle = { [weak self] enabled in
            self?.state.systemAudioEnabled = enabled
            self?.onToggleSystemAudio?(enabled)
        }
        microphoneSwitch.onToggle = { [weak self] enabled in
            self?.state.microphoneEnabled = enabled
            self?.onToggleMicrophone?(enabled)
        }
        clickRippleSwitch.onToggle = { [weak self] enabled in
            self?.state.showsClickRipple = enabled
            self?.onToggleClickRipple?(enabled)
        }
        keystrokesSwitch.onToggle = { [weak self] enabled in
            self?.state.showsKeystrokes = enabled
            self?.onToggleKeystrokes?(enabled)
        }

        // Card 1: Audio (rows are swapped per format so hidden rows never add dead space).
        let sysRow = makeToggleRow(icon: systemAudioIcon, label: systemAudioLabel, toggle: systemAudioSwitch)
        let micRow = makeToggleRow(icon: microphoneIcon, label: microphoneLabel, toggle: microphoneSwitch)
        let audioDivider = makeInsetDivider()
        let gifRow = makeCaptionRow(icon: gifAudioIcon, label: gifAudioNote)
        systemAudioRow = sysRow
        audioRowDivider = audioDivider
        microphoneRow = micRow
        gifAudioRow = gifRow
        populateCard(audioCard, stack: audioCardStack, views: [])

        // Card 2: Visual Aids.
        let rippleRow = makeToggleRow(icon: clickRippleIcon, label: clickRippleLabel, toggle: clickRippleSwitch)
        let keystrokeRow = makeToggleRow(icon: keystrokesIcon, label: keystrokesLabel, toggle: keystrokesSwitch)
        populateCard(visualsCard, stack: NSStackView(), views: [rippleRow, makeInsetDivider(), keystrokeRow])

        // Card 3: Countdown.
        let countdownTitleRow = makeHeaderRow(icon: countdownIcon, label: countdownHeader)
        countdownControl.segmentCount = ScreenRecordingCountdownDuration.allCases.count
        countdownControl.trackingMode = .selectOne
        countdownControl.widthMode = .equal
        let segmentWidth = floor(innerRowWidth / CGFloat(ScreenRecordingCountdownDuration.allCases.count))
        for index in 0..<ScreenRecordingCountdownDuration.allCases.count {
            countdownControl.setWidth(segmentWidth, forSegment: index)
        }
        countdownControl.onSelectionChange = { [weak self] index in
            let cases = ScreenRecordingCountdownDuration.allCases
            guard let self, cases.indices.contains(index) else { return }
            let picked = cases[index]
            self.state.countdownDuration = picked
            self.onSelectCountdown?(picked)
        }
        populateCard(countdownCard, stack: NSStackView(), views: [countdownTitleRow, countdownControl], spacing: Design.Space.s)

        stack.addArrangedSubview(audioCard)
        stack.addArrangedSubview(visualsCard)
        stack.addArrangedSubview(countdownCard)

        let inset = Design.ScreenRecording.optionsCardInset
        let arrowH = Design.ScreenRecording.popoverArrowHeight
        let top = stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: inset)
        let bottom = stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -(inset + arrowH))
        topStackConstraint = top
        bottomStackConstraint = bottom
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsCardWidth),
            top,
            bottom,
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset)
        ])
    }

    func updateArrow(edge: ScreenRecordingPopoverSurface.ArrowEdge, centerX: CGFloat) {
        let inset = Design.ScreenRecording.optionsCardInset
        let arrowH = Design.ScreenRecording.popoverArrowHeight
        surface.arrowEdge = edge
        surface.arrowCenterX = centerX
        topStackConstraint?.constant = edge == .top ? inset + arrowH : inset
        bottomStackConstraint?.constant = edge == .bottom ? -(inset + arrowH) : -inset
    }

    func update(state: State) {
        self.state = state
        syncControls()
    }

    func preferredSize() -> NSSize {
        layoutSubtreeIfNeeded()
        let size = fittingSize
        return NSSize(width: Design.ScreenRecording.optionsCardWidth, height: max(120, ceil(size.height)))
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        for label in [systemAudioLabel, microphoneLabel, clickRippleLabel, keystrokesLabel] {
            label.textColor = palette.ink
        }
        gifAudioNote.textColor = palette.inkSecondary
        countdownHeader.textColor = palette.inkSecondary
        updateIcons()
    }

    func refreshInterfaceLanguage() {
        audioCard.setAccessibilityLabel(L10n.text("screenRecording.options.audio"))
        visualsCard.setAccessibilityLabel(L10n.text("screenRecording.options.visuals"))
        countdownCard.setAccessibilityLabel(L10n.text("screenRecording.countdown"))

        systemAudioLabel.stringValue = L10n.text("screenRecording.systemAudio")
        microphoneLabel.stringValue = L10n.text("screenRecording.microphone")
        gifAudioNote.stringValue = L10n.text("screenRecording.options.gifAudioNote")

        clickRippleLabel.stringValue = L10n.text("screenRecording.showsClickRipple")
        keystrokesLabel.stringValue = L10n.text("screenRecording.showsKeystrokes")
        let keystrokeHint = L10n.text("screenRecording.showsKeystrokes.detail")
        keystrokesLabel.toolTip = keystrokeHint
        keystrokesSwitch.toolTip = keystrokeHint

        countdownHeader.stringValue = L10n.text("screenRecording.countdown")
        let segmentWidth = floor(innerRowWidth / CGFloat(ScreenRecordingCountdownDuration.allCases.count))
        for (index, option) in ScreenRecordingCountdownDuration.allCases.enumerated() {
            countdownControl.setLabel(option.title, forSegment: index)
            countdownControl.setWidth(segmentWidth, forSegment: index)
        }
        countdownControl.setAccessibilityLabel(L10n.text("screenRecording.countdown"))
        systemAudioSwitch.setAccessibilityLabel(L10n.text("screenRecording.systemAudio"))
        microphoneSwitch.setAccessibilityLabel(L10n.text("screenRecording.microphone"))
        clickRippleSwitch.setAccessibilityLabel(L10n.text("screenRecording.showsClickRipple"))
        keystrokesSwitch.setAccessibilityLabel(L10n.text("screenRecording.showsKeystrokes"))
        updateIcons()
    }

    private func syncAudioCardRows(allowsAudio: Bool) {
        guard audioCardShowsMP4Rows != allowsAudio else { return }
        audioCardShowsMP4Rows = allowsAudio
        for subview in audioCardStack.arrangedSubviews {
            audioCardStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        if allowsAudio {
            if let systemAudioRow { audioCardStack.addArrangedSubview(systemAudioRow) }
            if let audioRowDivider { audioCardStack.addArrangedSubview(audioRowDivider) }
            if let microphoneRow { audioCardStack.addArrangedSubview(microphoneRow) }
        } else if let gifAudioRow {
            audioCardStack.addArrangedSubview(gifAudioRow)
        }
    }

    private func syncControls() {
        let allowsAudio = state.format == .mp4
        syncAudioCardRows(allowsAudio: allowsAudio)

        systemAudioSwitch.isEnabled = allowsAudio
        microphoneSwitch.isEnabled = allowsAudio
        systemAudioSwitch.setOn(allowsAudio && state.systemAudioEnabled, animated: false)
        microphoneSwitch.setOn(allowsAudio && state.microphoneEnabled, animated: false)

        clickRippleSwitch.setOn(state.showsClickRipple, animated: false)
        keystrokesSwitch.setOn(state.showsKeystrokes, animated: false)

        if let index = ScreenRecordingCountdownDuration.allCases.firstIndex(of: state.countdownDuration) {
            countdownControl.setSelectedSegment(index, animated: false)
        }
        updateIcons()
    }

    private func updateIcons() {
        let config = NSImage.SymbolConfiguration(pointSize: Design.ScreenRecording.optionsRowIconSize, weight: .regular)
        func applySymbol(_ imageView: NSImageView, name: String, active: Bool) {
            imageView.image = Design.Icon.symbol(name, description: "")?.withSymbolConfiguration(config)
            imageView.contentTintColor = active ? palette.accent : palette.inkSecondary
        }
        let allowsAudio = state.format == .mp4
        applySymbol(systemAudioIcon, name: "speaker.wave.2", active: allowsAudio && state.systemAudioEnabled)
        applySymbol(microphoneIcon, name: "mic", active: allowsAudio && state.microphoneEnabled)
        applySymbol(gifAudioIcon, name: "speaker.slash", active: false)
        applySymbol(clickRippleIcon, name: "cursorarrow.click.2", active: state.showsClickRipple)
        applySymbol(keystrokesIcon, name: "command", active: state.showsKeystrokes)
        applySymbol(countdownIcon, name: "timer", active: state.countdownDuration != .off)
    }

    private func populateCard(
        _ card: ScreenRecordingPopoverGroupCard,
        stack: NSStackView,
        views: [NSView],
        spacing: CGFloat = Design.Space.xs
    ) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        for item in views {
            stack.addArrangedSubview(item)
        }
        card.addSubview(stack)
        let padH = Design.ScreenRecording.optionsGroupCardPaddingH
        let padV = Design.ScreenRecording.optionsGroupCardPaddingV
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: cardWidth),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: padV),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padV),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: padH),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -padH)
        ])
    }

    private func makeIconView(_ imageView: NSImageView) -> NSImageView {
        imageView.imageAlignment = .alignCenter
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsRowIconWidth),
            imageView.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsRowIconWidth)
        ])
        return imageView
    }

    private func makeToggleRow(icon: NSImageView, label: NSTextField, toggle: ScreenRecordingOptionSwitch) -> NSStackView {
        let row = NSStackView(views: [makeIconView(icon), label, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Design.ScreenRecording.optionsRowSpacing
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalToConstant: innerRowWidth),
            row.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsRowHeight)
        ])
        return row
    }

    private func makeCaptionRow(icon: NSImageView, label: NSTextField) -> NSStackView {
        let row = NSStackView(views: [makeIconView(icon), label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.ScreenRecording.optionsRowSpacing
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalToConstant: innerRowWidth),
            row.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsRowHeight)
        ])
        return row
    }

    private func makeHeaderRow(icon: NSImageView, label: NSTextField) -> NSStackView {
        let row = NSStackView(views: [makeIconView(icon), label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.Space.xs
        row.widthAnchor.constraint(equalToConstant: innerRowWidth).isActive = true
        return row
    }

    private func makeInsetDivider() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let line = ScreenRecordingPopoverRowDivider(frame: .zero)
        container.addSubview(line)
        let leading = Design.ScreenRecording.optionsRowIconWidth + Design.ScreenRecording.optionsRowSpacing
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: innerRowWidth),
            container.heightAnchor.constraint(equalToConstant: 1),
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leading),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            line.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }
}

/// Compact floating confirmation card anchored above the recording toolbar's Restart or Cancel button.
@MainActor
final class ScreenRecordingConfirmCardView: NSView, ThemeApplying {
    var onContinue: (() -> Void)?
    var onConfirm: (() -> Void)?

    private var palette = ThemePalette.system
    private let surface = ScreenRecordingPopoverSurface(cornerRadius: Design.ScreenshotEditor.toolbarRadius)
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let continueButton = ScreenRecordingConfirmActionButton(destructive: false)
    private let confirmButton = ScreenRecordingConfirmActionButton(destructive: true)
    private var topStackConstraint: NSLayoutConstraint?
    private var bottomStackConstraint: NSLayoutConstraint?

    var shadowBodyFrame: CGRect { surface.bodyRect }

    private let contentWidth: CGFloat

    init(title: String, message: String, continueTitle: String, confirmTitle: String) {
        self.contentWidth = Design.ScreenRecording.confirmCardWidth - Design.ScreenRecording.optionsCardInset * 2
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupLayout()
        configure(title: title, message: message, continueTitle: continueTitle, confirmTitle: confirmTitle)
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, message: String, continueTitle: String, confirmTitle: String) {
        titleLabel.stringValue = title
        messageLabel.stringValue = message
        continueButton.labelText = continueTitle
        confirmButton.labelText = confirmTitle
    }

    func preferredSize() -> NSSize {
        layoutSubtreeIfNeeded()
        let size = fittingSize
        return NSSize(width: Design.ScreenRecording.confirmCardWidth, height: max(88, ceil(size.height)))
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        titleLabel.textColor = palette.ink
        messageLabel.textColor = palette.inkSecondary
        continueButton.applyTheme(palette)
        confirmButton.applyTheme(palette)
    }

    private func setupLayout() {
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)

        titleLabel.font = Design.ScreenRecording.confirmTitleFont
        titleLabel.preferredMaxLayoutWidth = contentWidth
        messageLabel.font = Design.ScreenRecording.optionsCaptionFont
        messageLabel.preferredMaxLayoutWidth = contentWidth

        continueButton.onPress = { [weak self] in self?.onContinue?() }
        confirmButton.onPress = { [weak self] in self?.onConfirm?() }

        let buttons = NSStackView(views: [continueButton, confirmButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.distribution = .fillEqually
        buttons.spacing = Design.Space.s
        buttons.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        let stack = NSStackView(views: [titleLabel, messageLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Space.s
        stack.setCustomSpacing(Design.Space.xs, after: titleLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)

        let inset = Design.ScreenRecording.optionsCardInset
        let arrowH = Design.ScreenRecording.popoverArrowHeight
        let top = stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: inset)
        let bottom = stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -(inset + arrowH))
        topStackConstraint = top
        bottomStackConstraint = bottom
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.confirmCardWidth),
            top,
            bottom,
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
            titleLabel.widthAnchor.constraint(equalToConstant: contentWidth),
            messageLabel.widthAnchor.constraint(equalToConstant: contentWidth)
        ])
    }

    func updateArrow(edge: ScreenRecordingPopoverSurface.ArrowEdge, centerX: CGFloat) {
        let inset = Design.ScreenRecording.optionsCardInset
        let arrowH = Design.ScreenRecording.popoverArrowHeight
        surface.arrowEdge = edge
        surface.arrowCenterX = centerX
        topStackConstraint?.constant = edge == .top ? inset + arrowH : inset
        bottomStackConstraint?.constant = edge == .bottom ? -(inset + arrowH) : -inset
    }
}

@MainActor
private final class ScreenRecordingConfirmActionButton: NSControl, ThemeApplying {
    var onPress: (() -> Void)?
    var labelText = "" {
        didSet {
            setAccessibilityLabel(labelText)
            needsDisplay = true
        }
    }

    private let destructive: Bool
    private var palette = ThemePalette.system
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var hoverTrackingArea: NSTrackingArea?

    init(destructive: Bool) {
        self.destructive = destructive
        super.init(frame: .zero)
        setAccessibilityRole(.button)
        heightAnchor.constraint(equalToConstant: Design.ScreenRecording.confirmButtonHeight).isActive = true
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onPress?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenRecording.confirmButtonRadius
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill: NSColor
        if destructive {
            fill = pressed
                ? Design.ScreenRecording.accent.withAlphaComponent(0.82)
                : hovering ? Design.ScreenRecording.accent.withAlphaComponent(0.92) : Design.ScreenRecording.accent
        } else {
            fill = pressed
                ? Design.ScreenRecording.confirmSecondaryButtonFill.withAlphaComponent(0.28)
                : hovering ? Design.ScreenRecording.confirmSecondaryButtonFill.withAlphaComponent(0.22) : Design.ScreenRecording.confirmSecondaryButtonFill
        }
        fill.setFill()
        path.fill()

        let textColor = destructive ? Design.ScreenRecording.countdownText : palette.ink
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Design.ScreenRecording.confirmButtonFont,
            .foregroundColor: textColor
        ]
        let text = labelText as NSString
        let size = text.size(withAttributes: attrs)
        text.draw(
            at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
            withAttributes: attrs
        )
    }
}

/// Live audio-reactive status-bar indicator for system audio (variable SF Symbol waves) and microphone (bottom-up fill).
@MainActor
final class ScreenRecordingAudioBadgeView: NSView, ThemeApplying {
    enum Kind {
        case system
        case microphone
    }

    private let kind: Kind
    private var palette = ThemePalette.system
    private var targetLevel: Float = 0
    private var displayLevel: Float = 0
    private var isLiveRecording = false
    private var decayTimer: Timer?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: CGRect(origin: .zero, size: Design.ScreenRecording.audioBadgeSize))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Design.ScreenRecording.audioBadgeSize.width),
            heightAnchor.constraint(equalToConstant: Design.ScreenRecording.audioBadgeSize.height)
        ])
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    func setRecording(_ active: Bool) {
        isLiveRecording = active
        if !active {
            targetLevel = 0
            displayLevel = 0
            stopDecayTimer()
        }
        needsDisplay = true
    }

    func updateLevel(_ level: Float) {
        guard isLiveRecording else { return }
        let clamped = min(1, max(0, level))
        targetLevel = clamped
        if clamped > displayLevel {
            displayLevel = clamped
        } else {
            displayLevel = displayLevel * 0.65 + clamped * 0.35
        }
        needsDisplay = true
        if displayLevel > 0.01 {
            ensureDecayTimer()
        }
    }

    func stopAnimation() {
        targetLevel = 0
        displayLevel = 0
        stopDecayTimer()
        needsDisplay = true
    }

    private func ensureDecayTimer() {
        guard decayTimer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.targetLevel *= 0.6
                self.displayLevel = self.displayLevel * 0.72 + self.targetLevel * 0.28
                if self.displayLevel < 0.015 {
                    self.displayLevel = 0
                    self.targetLevel = 0
                    self.stopDecayTimer()
                }
                self.needsDisplay = true
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        decayTimer = timer
    }

    private func stopDecayTimer() {
        decayTimer?.invalidate()
        decayTimer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let symbolConfig = NSImage.SymbolConfiguration(
            pointSize: Design.ScreenshotEditor.sizeSymbolSize,
            weight: .regular
        )
        let active = isLiveRecording && displayLevel > 0.04

        switch kind {
        case .system:
            let variable: Double
            if !isLiveRecording {
                variable = 1.0
            } else if Design.Motion.reduced {
                variable = active ? 1.0 : 0.25
            } else {
                variable = Double(max(0.08, displayLevel))
            }
            let image = NSImage(
                systemSymbolName: "speaker.wave.3.fill",
                variableValue: variable,
                accessibilityDescription: L10n.text("screenRecording.systemAudio")
            )?.withSymbolConfiguration(symbolConfig)
            let tint = active ? palette.accent : palette.inkSecondary
            drawTintedSymbol(image, tint: tint, in: bounds)

        case .microphone:
            let base = Design.Icon.symbol("mic.fill", description: L10n.text("screenRecording.microphone"))?
                .withSymbolConfiguration(symbolConfig)
            drawTintedSymbol(base, tint: palette.inkSecondary, in: bounds)
            guard active, let base, let context = NSGraphicsContext.current?.cgContext else { return }
            let fillRatio: CGFloat = Design.Motion.reduced ? 1.0 : CGFloat(max(0.2, displayLevel))
            let fillHeight = bounds.height * fillRatio
            context.saveGState()
            context.clip(to: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: fillHeight))
            drawTintedSymbol(base, tint: palette.accent, in: bounds)
            context.restoreGState()
        }
    }

    private func drawTintedSymbol(_ image: NSImage?, tint: NSColor, in rect: CGRect) {
        guard let image else { return }
        let drawSize = image.size
        let target = CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        let tinted = NSImage(size: drawSize, flipped: false) { imgRect in
            image.draw(in: imgRect)
            tint.setFill()
            imgRect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: target)
    }
}

/// Clean circular countdown badge with a recording-red 1-second sweep ring and crisp digit entry (no outer ripple).
@MainActor
final class ScreenRecordingCountdownOverlayView: NSView {
    private let badgeLayer = CAShapeLayer()
    private let trackRingLayer = CAShapeLayer()
    private let progressRingLayer = CAShapeLayer()
    private let digitContainer = NSView()
    private let digitLabel = NSTextField(labelWithString: "")

    private var currentDiameter: CGFloat = Design.ScreenRecording.countdownBadgeSize
    private var lastAnimatedStep: Int?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        isHidden = true

        badgeLayer.fillColor = Design.ScreenRecording.countdownBadgeFill.cgColor
        badgeLayer.strokeColor = Design.ScreenRecording.keystrokeBorder.cgColor
        badgeLayer.lineWidth = Design.ScreenshotCapture.borderWidth
        badgeLayer.shadowColor = Design.ScreenRecording.countdownShadowColor.cgColor
        badgeLayer.shadowOpacity = 0.35
        badgeLayer.shadowRadius = 12
        badgeLayer.shadowOffset = CGSize(width: 0, height: -4)

        trackRingLayer.fillColor = nil
        trackRingLayer.strokeColor = Design.ScreenRecording.countdownRingTrack.cgColor
        trackRingLayer.lineWidth = Design.ScreenRecording.countdownRingWidth

        progressRingLayer.fillColor = nil
        progressRingLayer.strokeColor = Design.ScreenRecording.accent.cgColor
        progressRingLayer.lineWidth = Design.ScreenRecording.countdownRingWidth
        progressRingLayer.lineCap = .round
        progressRingLayer.strokeStart = 0
        progressRingLayer.strokeEnd = 1

        layer?.addSublayer(badgeLayer)
        layer?.addSublayer(trackRingLayer)
        layer?.addSublayer(progressRingLayer)

        digitContainer.wantsLayer = true
        digitLabel.alignment = .center
        digitLabel.textColor = Design.ScreenRecording.countdownText
        digitLabel.backgroundColor = ThemePalette.clear
        digitLabel.isBordered = false
        digitLabel.isEditable = false
        digitLabel.isSelectable = false
        digitContainer.addSubview(digitLabel)
        addSubview(digitContainer)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func updateGeometry(for selectionRect: CGRect) {
        let maxFit = min(selectionRect.width, selectionRect.height) * 0.68
        let diameter = min(
            Design.ScreenRecording.countdownBadgeSize,
            max(Design.ScreenRecording.countdownBadgeMinimumSize, maxFit.rounded())
        )
        currentDiameter = diameter
        frame = CGRect(
            x: (selectionRect.midX - diameter / 2).rounded(),
            y: (selectionRect.midY - diameter / 2).rounded(),
            width: diameter,
            height: diameter
        )
        layoutRingLayers()
    }

    func showStep(_ remaining: Int) {
        isHidden = false
        guard lastAnimatedStep != remaining else { return }
        lastAnimatedStep = remaining

        digitLabel.stringValue = "\(remaining)"
        layoutDigit()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressRingLayer.removeAnimation(forKey: "countdownSweep")
        progressRingLayer.strokeEnd = 1
        CATransaction.commit()

        let sweep = CABasicAnimation(keyPath: "strokeEnd")
        sweep.fromValue = 1.0
        sweep.toValue = 0.0
        sweep.duration = Design.ScreenRecording.countdownStepDuration
        sweep.timingFunction = CAMediaTimingFunction(name: .linear)
        sweep.fillMode = .forwards
        sweep.isRemovedOnCompletion = false
        progressRingLayer.add(sweep, forKey: "countdownSweep")

        if Design.Motion.reduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.25
            fade.toValue = 1.0
            fade.duration = Design.ScreenRecording.countdownReducedFadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            digitContainer.layer?.removeAllAnimations()
            digitContainer.layer?.add(fade, forKey: "reducedDigitFade")
            return
        }

        // Crisp pop-in for the new digit centered in the badge using a center-pivoted 3D transform.
        if let digitLayer = digitContainer.layer {
            digitLayer.removeAllAnimations()
            let half = currentDiameter / 2
            var startTransform = CATransform3DIdentity
            startTransform = CATransform3DTranslate(startTransform, half, half, 0)
            startTransform = CATransform3DScale(startTransform, 1.32, 1.32, 1)
            startTransform = CATransform3DTranslate(startTransform, -half, -half, 0)

            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = NSValue(caTransform3D: startTransform)
            scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0

            let pop = CAAnimationGroup()
            pop.animations = [scale, fade]
            pop.duration = Design.ScreenRecording.countdownDigitPopDuration
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            digitLayer.add(pop, forKey: "countdownDigitPop")
        }
    }

    func hide() {
        guard !isHidden || lastAnimatedStep != nil else { return }
        lastAnimatedStep = nil
        progressRingLayer.removeAllAnimations()
        digitContainer.layer?.removeAllAnimations()
        isHidden = true
    }

    private func layoutRingLayers() {
        let size = currentDiameter
        let localBounds = CGRect(x: 0, y: 0, width: size, height: size)
        let center = CGPoint(x: size / 2, y: size / 2)
        let ringInset = Design.ScreenRecording.countdownRingWidth / 2 + 4
        let ringRadius = max(8, size / 2 - ringInset)

        let circlePath = CGPath(ellipseIn: localBounds, transform: nil)
        let ringPath = CGMutablePath()
        // AppKit layer coordinates are unflipped (y up), so start at pi/2 (12 o'clock) clockwise.
        ringPath.addArc(
            center: center,
            radius: ringRadius,
            startAngle: .pi / 2,
            endAngle: -.pi * 1.5,
            clockwise: true
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [badgeLayer, trackRingLayer, progressRingLayer] {
            shape.bounds = localBounds
            shape.position = center
        }
        badgeLayer.path = circlePath
        trackRingLayer.path = ringPath
        progressRingLayer.path = ringPath
        CATransaction.commit()

        layoutDigit()
    }

    private func layoutDigit() {
        let size = currentDiameter
        digitLabel.font = Design.ScreenRecording.countdownDigitFont(forBadgeSize: size)
        digitLabel.sizeToFit()
        let labelSize = digitLabel.frame.size
        digitContainer.frame = CGRect(x: 0, y: 0, width: size, height: size)
        digitLabel.frame = CGRect(
            x: ((size - labelSize.width) / 2).rounded(),
            y: ((size - labelSize.height) / 2).rounded(),
            width: labelSize.width,
            height: labelSize.height
        )
    }
}
