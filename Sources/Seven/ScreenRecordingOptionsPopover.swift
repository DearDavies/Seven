import AppKit
import QuartzCore

/// Compact native popover anchored to the pre-record toolbar settings button.
/// Consolidates per-session audio switches, visual aids, and countdown duration without cluttering the toolbar.
@MainActor
final class ScreenRecordingOptionsPopoverController: NSViewController, ThemeApplying {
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

    private let audioHeader = NSTextField(labelWithString: "")
    private let systemAudioLabel = NSTextField(labelWithString: "")
    private let systemAudioSwitch = NSSwitch()
    private let microphoneLabel = NSTextField(labelWithString: "")
    private let microphoneSwitch = NSSwitch()
    private let gifAudioNote = NSTextField(wrappingLabelWithString: "")

    private let visualsHeader = NSTextField(labelWithString: "")
    private let clickRippleLabel = NSTextField(labelWithString: "")
    private let clickRippleSwitch = NSSwitch()
    private let keystrokesLabel = NSTextField(labelWithString: "")
    private let keystrokesSwitch = NSSwitch()

    private let countdownHeader = NSTextField(labelWithString: "")
    private let countdownControl = SlidingSegmentedControl(size: .compact)

    init(state: State) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.ScreenRecording.optionsSectionSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        for header in [audioHeader, visualsHeader, countdownHeader] {
            header.font = Design.ScreenRecording.optionsSectionFont
        }
        for label in [systemAudioLabel, microphoneLabel, clickRippleLabel, keystrokesLabel] {
            label.font = Design.ScreenRecording.optionsRowFont
            label.lineBreakMode = .byTruncatingTail
        }
        gifAudioNote.font = Design.ScreenRecording.optionsCaptionFont
        gifAudioNote.maximumNumberOfLines = 2

        for toggle in [systemAudioSwitch, microphoneSwitch, clickRippleSwitch, keystrokesSwitch] {
            toggle.controlSize = .mini
            toggle.target = self
        }
        systemAudioSwitch.action = #selector(systemAudioChanged)
        microphoneSwitch.action = #selector(microphoneChanged)
        clickRippleSwitch.action = #selector(clickRippleChanged)
        keystrokesSwitch.action = #selector(keystrokesChanged)

        countdownControl.segmentCount = ScreenRecordingCountdownDuration.allCases.count
        countdownControl.trackingMode = .selectOne
        countdownControl.widthMode = .equal
        countdownControl.onSelectionChange = { [weak self] index in
            let cases = ScreenRecordingCountdownDuration.allCases
            guard let self, cases.indices.contains(index) else { return }
            let picked = cases[index]
            self.state.countdownDuration = picked
            self.onSelectCountdown?(picked)
        }

        let audioSection = makeSection(header: audioHeader, rows: [
            makeToggleRow(label: systemAudioLabel, toggle: systemAudioSwitch),
            makeToggleRow(label: microphoneLabel, toggle: microphoneSwitch),
            gifAudioNote
        ])
        let visualsSection = makeSection(header: visualsHeader, rows: [
            makeToggleRow(label: clickRippleLabel, toggle: clickRippleSwitch),
            makeToggleRow(label: keystrokesLabel, toggle: keystrokesSwitch)
        ])
        let countdownSection = makeSection(header: countdownHeader, rows: [countdownControl])

        stack.addArrangedSubview(audioSection)
        stack.addArrangedSubview(makeDivider())
        stack.addArrangedSubview(visualsSection)
        stack.addArrangedSubview(makeDivider())
        stack.addArrangedSubview(countdownSection)

        let inset = Design.ScreenRecording.optionsPopoverInset
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsPopoverWidth),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            audioSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            visualsSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            countdownSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            countdownControl.widthAnchor.constraint(equalTo: countdownSection.widthAnchor)
        ])

        view = root
        ThemeManager.shared.register(self)
        refreshInterfaceLanguage()
        syncControls()
        updatePreferredSize()
    }

    func update(state: State) {
        self.state = state
        guard isViewLoaded else { return }
        syncControls()
        updatePreferredSize()
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        for header in [audioHeader, visualsHeader, countdownHeader] {
            header.textColor = palette.inkSecondary
        }
        for label in [systemAudioLabel, microphoneLabel, clickRippleLabel, keystrokesLabel] {
            label.textColor = palette.ink
        }
        gifAudioNote.textColor = palette.inkSecondary
    }

    func refreshInterfaceLanguage() {
        audioHeader.stringValue = L10n.text("screenRecording.options.audio")
        systemAudioLabel.stringValue = L10n.text("screenRecording.systemAudio")
        microphoneLabel.stringValue = L10n.text("screenRecording.microphone")
        gifAudioNote.stringValue = L10n.text("screenRecording.options.gifAudioNote")

        visualsHeader.stringValue = L10n.text("screenRecording.options.visuals")
        clickRippleLabel.stringValue = L10n.text("screenRecording.showsClickRipple")
        keystrokesLabel.stringValue = L10n.text("screenRecording.showsKeystrokes")

        countdownHeader.stringValue = L10n.text("screenRecording.countdown")
        for (index, option) in ScreenRecordingCountdownDuration.allCases.enumerated() {
            countdownControl.setLabel(option.title, forSegment: index)
        }
        countdownControl.setAccessibilityLabel(L10n.text("screenRecording.countdown"))
        systemAudioSwitch.setAccessibilityLabel(L10n.text("screenRecording.systemAudio"))
        microphoneSwitch.setAccessibilityLabel(L10n.text("screenRecording.microphone"))
        clickRippleSwitch.setAccessibilityLabel(L10n.text("screenRecording.showsClickRipple"))
        keystrokesSwitch.setAccessibilityLabel(L10n.text("screenRecording.showsKeystrokes"))
        updatePreferredSize()
    }

    private func syncControls() {
        let allowsAudio = state.format == .mp4
        systemAudioSwitch.isEnabled = allowsAudio
        microphoneSwitch.isEnabled = allowsAudio
        systemAudioLabel.alphaValue = allowsAudio ? 1 : 0.45
        microphoneLabel.alphaValue = allowsAudio ? 1 : 0.45
        systemAudioSwitch.state = allowsAudio && state.systemAudioEnabled ? .on : .off
        microphoneSwitch.state = allowsAudio && state.microphoneEnabled ? .on : .off
        gifAudioNote.isHidden = allowsAudio

        clickRippleSwitch.state = state.showsClickRipple ? .on : .off
        keystrokesSwitch.state = state.showsKeystrokes ? .on : .off

        if let index = ScreenRecordingCountdownDuration.allCases.firstIndex(of: state.countdownDuration) {
            countdownControl.setSelectedSegment(index, animated: false)
        }
    }

    private func updatePreferredSize() {
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        preferredContentSize = NSSize(
            width: Design.ScreenRecording.optionsPopoverWidth,
            height: max(120, fitting.height)
        )
    }

    private func makeSection(header: NSTextField, rows: [NSView]) -> NSStackView {
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = Design.Space.s
        section.addArrangedSubview(header)
        for row in rows {
            section.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        }
        return section
    }

    private func makeToggleRow(label: NSTextField, toggle: NSSwitch) -> NSStackView {
        let row = NSStackView(views: [label, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Design.ScreenRecording.optionsRowSpacing
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        return row
    }

    private func makeDivider() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.optionsPopoverWidth - Design.ScreenRecording.optionsPopoverInset * 2).isActive = true
        return box
    }

    @objc private func systemAudioChanged() {
        let enabled = systemAudioSwitch.state == .on
        state.systemAudioEnabled = enabled
        onToggleSystemAudio?(enabled)
    }

    @objc private func microphoneChanged() {
        let enabled = microphoneSwitch.state == .on
        state.microphoneEnabled = enabled
        onToggleMicrophone?(enabled)
    }

    @objc private func clickRippleChanged() {
        let enabled = clickRippleSwitch.state == .on
        state.showsClickRipple = enabled
        onToggleClickRipple?(enabled)
    }

    @objc private func keystrokesChanged() {
        let enabled = keystrokesSwitch.state == .on
        state.showsKeystrokes = enabled
        onToggleKeystrokes?(enabled)
    }
}

/// Animated circular countdown badge with a recording-red 1-second sweep ring, pulse halo, and spring digit entry.
@MainActor
final class ScreenRecordingCountdownOverlayView: NSView {
    private let pulseRingLayer = CAShapeLayer()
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

        pulseRingLayer.fillColor = nil
        pulseRingLayer.strokeColor = Design.ScreenRecording.accent.cgColor
        pulseRingLayer.lineWidth = Design.ScreenRecording.recordingBorderWidth
        pulseRingLayer.opacity = 0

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

        layer?.addSublayer(pulseRingLayer)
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
            pulseRingLayer.removeAllAnimations()
            pulseRingLayer.opacity = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.25
            fade.toValue = 1.0
            fade.duration = Design.ScreenRecording.countdownReducedFadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            digitContainer.layer?.removeAllAnimations()
            digitContainer.layer?.add(fade, forKey: "reducedDigitFade")
            return
        }

        // Expanding outer recording-red halo pulse on each beat.
        pulseRingLayer.removeAllAnimations()
        let pulseScale = CABasicAnimation(keyPath: "transform.scale")
        pulseScale.fromValue = 1.0
        pulseScale.toValue = Design.ScreenRecording.countdownPulseScale

        let pulseFade = CABasicAnimation(keyPath: "opacity")
        pulseFade.fromValue = 0.62
        pulseFade.toValue = 0.0

        let pulseGroup = CAAnimationGroup()
        pulseGroup.animations = [pulseScale, pulseFade]
        pulseGroup.duration = Design.ScreenRecording.countdownPulseDuration
        pulseGroup.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulseGroup.isRemovedOnCompletion = true
        pulseRingLayer.add(pulseGroup, forKey: "countdownPulse")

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
        pulseRingLayer.removeAllAnimations()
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
        for shape in [pulseRingLayer, badgeLayer, trackRingLayer, progressRingLayer] {
            shape.bounds = localBounds
            shape.position = center
        }
        pulseRingLayer.path = circlePath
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
