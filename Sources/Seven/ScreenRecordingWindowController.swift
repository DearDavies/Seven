import AppKit
import CoreGraphics

/// System boundaries for direct output. A nil save destination means the user dismissed the panel.
/// A copy returns the clipboard lease and the staged file it points to.
struct ScreenRecordingDirectOutput {
    var copy: @MainActor (ScreenRecordingExportArtifact) throws -> (lease: Int, file: URL) = {
        let copied = try ScreenRecordingDelivery.copyToPasteboard(artifact: $0)
        return (copied.lease, copied.staged.fileURL)
    }
    var save: @MainActor (ScreenRecordingExportArtifact, NSWindow?) async throws -> URL? = { artifact, window in
        try await withCheckedThrowingContinuation { continuation in
            ScreenRecordingDelivery.save(artifact: artifact, presentingWindow: window) {
                continuation.resume(with: $0)
            }
        }
    }
    var playSound: @MainActor () -> Void = { ScreenRecordingDelivery.playCompletionSoundIfEnabled() }
}

/// Point-based limits apply only after a selection enters the recording workflow.
enum ScreenRecordingSelection {
    static let minimumSide: CGFloat = 100

    static func expanded(_ rect: CGRect, within display: CGRect) -> CGRect {
        guard rect.width < minimumSide || rect.height < minimumSide else { return rect }
        let width = min(display.width, max(minimumSide, rect.width))
        let height = min(display.height, max(minimumSide, rect.height))
        let x = rect.width < minimumSide ? (rect.midX - width / 2).rounded() : rect.minX
        let y = rect.height < minimumSide ? (rect.midY - height / 2).rounded() : rect.minY
        return CGRect(
            x: min(max(x, display.minX), display.maxX - width),
            y: min(max(y, display.minY), display.maxY - height),
            width: width, height: height
        )
    }
}

/// Manages pre-recording region adjustment, optional countdown, and active recording with pause and auto-fading live annotations.
/// The overlay stays click-through during recording unless live annotation drawing mode is explicitly enabled.
@MainActor
final class ScreenRecordingWindowController: NSWindowController, NSWindowDelegate, ThemeApplying {
    let sessionID: UUID
    private(set) var captureRect: CGRect
    let screenFrame: CGRect
    private let visibleScreenFrame: CGRect
    private let displayID: CGDirectDisplayID?
    private let preferences: ScreenRecordingPreferences
    private let makeEngine: () -> any ScreenRecordingEngineProtocol
    private let events: any ScreenshotScrollEventMonitoring
    private let presentAlert: (NSAlert) -> NSApplication.ModalResponse
    private let output: ScreenRecordingDirectOutput
    /// Returns whether the preview opened; it does not when Seven quits first.
    private let onFinished: (ScreenRecordingClip) async -> Bool
    private let onDeliveredDirectly: (ScreenRecordingDelivered) -> Void
    private let onCancel: () -> Void

    private let overlayCompositor = ScreenRecordingOverlayCompositor()
    private var cursorSampler: ScreenRecordingCursorSampler?
    private var engine: (any ScreenRecordingEngineProtocol)?
    private(set) var phase: ScreenRecordingPhase = .ready
    private var selectedFormat: ScreenRecordingExportFormat
    private var microphoneEnabled = false
    private var systemAudioEnabled = false
    private var isPaused = false
    private var activeAnnotationTool: ScreenRecordingAnnotationTool?
    private var isAnnotating: Bool { activeAnnotationTool != nil }
    private var annotationColor: ScreenRecordingStrokeColor = .defaultColor

    private var activeElapsedSeconds: TimeInterval = 0
    private var segmentStartedUptime: TimeInterval = 0
    private let recordingUptime: () -> TimeInterval
    private var limitTimer: Timer?
    private var elapsedTimer: Timer?
    private var overlayDisplayTimer: Timer?
    private var countdownTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var isEngineStarting = false
    private var overlaysSuspended = false
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var cleanedUp = false
    private var pulseBright = true

    private var deliveryTargets: [ScreenshotDeliveryTarget] = []
    private weak var deliveryCoordinator: ScreenshotDeliveryCoordinator?
    private var pendingDeliveryRequest: ScreenshotDeliveryRequest?

    private let borderView: ScreenRecordingBorderView
    private let toolbarPanel = ScreenshotEditorToolsPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    private let statusPanel = ScreenshotEditorToolsPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    private enum PendingConfirmAction: Equatable {
        case discard
        case restart
    }

    private let optionsPanel = ScreenshotEditorToolsPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    private let confirmPanel = ScreenshotEditorToolsPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    private let toolbar = ScreenshotEditorToolbar(compactStatus: false)
    private let statusStack = NSStackView()
    private let statusDot = ScreenRecordingIndicatorDot()
    private let statusLabel = NSTextField(labelWithString: "")
    private let statusSystemAudioBadge = ScreenRecordingAudioBadgeView(kind: .system)
    private let statusMicBadge = ScreenRecordingAudioBadgeView(kind: .microphone)
    private let statusSpinner = NSProgressIndicator()

    private let formatControl = SlidingSegmentedControl(size: .regular)
    private let formatDivider = ScreenshotToolbarDivider()
    private let optionsButton: ScreenshotToolbarButton
    private let startButton: ScreenshotToolbarButton
    private let annotationDivider = ScreenshotToolbarDivider()
    private let pauseButton: ScreenshotToolbarButton
    private let restartButton: ScreenshotToolbarButton
    private let outputDivider = ScreenshotToolbarDivider()
    private let editButton: ScreenshotToolbarButton
    private let saveButton: ScreenshotToolbarButton
    private let copyButton: ScreenshotToolbarButton
    private let cancelButton: ScreenshotToolbarButton
    private let dragButton = ScreenshotToolbarDragButton()

    private var optionsCardView: ScreenRecordingOptionsCardView?
    private var isOptionsCardVisible = false
    private var confirmCardView: ScreenRecordingConfirmCardView?
    private var pendingConfirmAction: PendingConfirmAction?
    private var confirmPausedRecording = false
    var isConfirmCardVisible: Bool { pendingConfirmAction != nil }

    private var annotationToolButtons: [ScreenRecordingAnnotationTool: ScreenshotToolbarButton] = [:]
    private let annotationColorWell = ColorSelectionWell(frame: .zero)

    private var toolbarDragStart: CGPoint?
    private var manualToolbarTopLeft: CGPoint?
    private var palette = ThemePalette.system

    private var captureRegion: ScreenshotScrollCaptureRegion? {
        displayID.map { ScreenshotScrollCaptureRegion(displayID: $0, viewport: captureRect, displayFrame: screenFrame) }
    }

    private var currentElapsedSeconds: TimeInterval {
        if isEngineStarting || isPaused || confirmPausedRecording { return activeElapsedSeconds }
        return activeElapsedSeconds + max(0, recordingUptime() - segmentStartedUptime)
    }

    init(
        rect: CGRect,
        sessionID: UUID = UUID(),
        preferences: ScreenRecordingPreferences = ScreenRecordingPreferences(),
        events: (any ScreenshotScrollEventMonitoring)? = nil,
        makeEngine: (@MainActor () -> any ScreenRecordingEngineProtocol)? = nil,
        presentAlert: (@MainActor (NSAlert) -> NSApplication.ModalResponse)? = nil,
        output: ScreenRecordingDirectOutput = ScreenRecordingDirectOutput(),
        recordingUptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onFinished: @escaping (ScreenRecordingClip) async -> Bool,
        onDeliveredDirectly: @escaping (ScreenRecordingDelivered) -> Void = { _ in },
        onCancel: @escaping () -> Void = {}
    ) {
        self.sessionID = sessionID
        self.preferences = preferences
        self.selectedFormat = preferences.selectedFormat
        self.events = events ?? ScreenshotScrollSystemEvents()
        self.makeEngine = makeEngine ?? { ScreenRecordingEngine() }
        self.presentAlert = presentAlert ?? { AppAlert.runModal($0) }
        self.recordingUptime = recordingUptime
        self.output = output
        self.onFinished = onFinished
        self.onDeliveredDirectly = onDeliveredDirectly
        self.onCancel = onCancel

        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(rect) })
            ?? NSScreen.main
        let displayFrame = screen?.frame ?? rect
        self.captureRect = ScreenRecordingSelection.expanded(rect, within: displayFrame)
        self.screenFrame = displayFrame
        self.visibleScreenFrame = screen?.visibleFrame ?? displayFrame
        let screenNumber = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        self.displayID = screenNumber?.uint32Value

        let localRect = captureRect.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
        self.borderView = ScreenRecordingBorderView(
            frame: CGRect(origin: .zero, size: displayFrame.size),
            rect: localRect,
            overlayCompositor: overlayCompositor
        )

        self.optionsButton = ScreenshotToolbarButton(
            symbol: "slider.horizontal.3",
            title: L10n.text("screenRecording.options"),
            target: nil,
            action: nil
        )
        self.startButton = ScreenshotToolbarButton(
            symbol: "record.circle.fill",
            title: L10n.text("screenRecording.start"),
            target: nil,
            action: nil
        )
        self.pauseButton = ScreenshotToolbarButton(
            symbol: "pause.fill",
            title: L10n.text("screenRecording.pause"),
            target: nil,
            action: nil
        )
        self.restartButton = ScreenshotToolbarButton(
            symbol: "arrow.counterclockwise",
            title: L10n.text("screenRecording.restart"),
            target: nil,
            action: nil
        )
        self.editButton = ScreenshotToolbarButton(
            symbol: "scissors", title: L10n.text("screenRecording.edit"), target: nil, action: nil
        )
        self.saveButton = ScreenshotToolbarButton(
            symbol: "square.and.arrow.down", title: L10n.text("save"), target: nil, action: nil
        )
        self.copyButton = ScreenshotToolbarButton(
            symbol: "checkmark",
            title: L10n.text("capture.finishAndCopy"),
            target: nil,
            action: nil
        )
        self.cancelButton = ScreenshotToolbarButton(
            symbol: "xmark",
            title: L10n.text("cancel"),
            target: nil,
            action: nil
        )

        let borderWindow = NSPanel(
            contentRect: displayFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        borderWindow.title = L10n.text("screenRecording.selectionTitle")
        borderWindow.isReleasedWhenClosed = false
        borderWindow.level = ScreenshotPresentation.overlayLevel
        borderWindow.isOpaque = false
        borderWindow.backgroundColor = ThemePalette.clear
        borderWindow.hasShadow = false
        borderWindow.hidesOnDeactivate = false
        borderWindow.ignoresMouseEvents = false
        borderWindow.animationBehavior = .none
        borderWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        borderWindow.contentView = borderView

        super.init(window: borderWindow)
        borderWindow.delegate = self

        borderView.onRectChanged = { [weak self] updatedLocalRect in
            self?.handleSelectionRectChanged(updatedLocalRect)
        }
        borderView.onOverlayMutated = { [weak self] in
            self?.annotationColorWell.dismissSelection()
            self?.ensureOverlayDisplayTimer()
        }

        setupPanels(attachedTo: borderWindow)
        setupToolbar()
        setupStatusBar()
        ThemeManager.shared.register(self)
        applyPhaseUI()
    }

    required init?(coder: NSCoder) { nil }

    func configureDelivery(_ targets: [ScreenshotDeliveryTarget], coordinator: ScreenshotDeliveryCoordinator) {
        deliveryTargets = targets
        deliveryCoordinator = coordinator
        toolbar.deliveryButtons.setTargets(targets) { [weak self] target, button in
            self?.deliverDirectly(to: target, from: button)
        }
        applyPhaseUI()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        toolbarPanel.orderFrontRegardless()
        statusPanel.orderFrontRegardless()
        installEventMonitors()
        positionOverlays()
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        borderView.applyTheme(palette)
        statusLabel.textColor = palette.ink
        updateButtonStyling()
        toolbar.updateShadow()
        updateStatusPanelShadow()
        updateOptionsPanelShadow()
        updateConfirmPanelShadow()
    }

    func refreshInterfaceLanguage() {
        window?.title = L10n.text("screenRecording.selectionTitle")
        toolbarPanel.title = L10n.text("screenRecording.toolbar")
        statusPanel.title = L10n.text("screenRecording.status")
        optionsPanel.title = L10n.text("screenRecording.options")
        dragButton.updateLocalizedLabel(L10n.text("dragToolbar"))
        toolbar.deliveryButtons.refresh()
        optionsCardView?.refreshInterfaceLanguage()
        updateButtonLabels()
        updateStatusText()
        positionOverlays()
    }

    /// Triggered when the user presses the global screen-recording shortcut while a recording session is active.
    func handleGlobalShortcut() {
        switch phase {
        case .ready:
            startRequested()
        case .countdown:
            skipCountdownAndRecord()
        case .recording:
            guard !isConfirmCardVisible else { return }
            finishAndCopy()
        case .finishing:
            break
        }
    }

    func cancelAndClose() {
        cleanupAndCancelEngine()
        close()
    }

    func windowWillClose(_ notification: Notification) {
        let shouldNotifyCancel = !cleanedUp && phase != .finishing
        cleanupMonitorsAndTimers()
        if !cleanedUp {
            cleanedUp = true
            let activeEngine = engine
            engine = nil
            pendingDeliveryRequest?.cancel()
            pendingDeliveryRequest = nil
            if let activeEngine {
                Task { await activeEngine.cancel() }
            }
        }
        toolbarPanel.orderOut(nil)
        statusPanel.orderOut(nil)
        optionsPanel.orderOut(nil)
        confirmPanel.orderOut(nil)
        if shouldNotifyCancel {
            onCancel()
        }
    }

    // MARK: - Setup

    private func setupPanels(attachedTo borderWindow: NSPanel) {
        toolbarPanel.title = L10n.text("screenRecording.toolbar")
        statusPanel.title = L10n.text("screenRecording.status")
        optionsPanel.title = L10n.text("screenRecording.options")
        confirmPanel.title = L10n.text("screenRecording.title")
        for panel in [toolbarPanel, statusPanel, optionsPanel, confirmPanel] {
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.becomesKeyOnlyIfNeeded = true
            panel.isOpaque = false
            panel.backgroundColor = ThemePalette.clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.level = NSWindow.Level(rawValue: borderWindow.level.rawValue + 1)
            panel.collectionBehavior = borderWindow.collectionBehavior
            borderWindow.addChildWindow(panel, ordered: .above)
            panel.installToolbarShadow()
        }
        optionsPanel.level = NSWindow.Level(rawValue: borderWindow.level.rawValue + 2)
        optionsPanel.orderOut(nil)
        confirmPanel.level = NSWindow.Level(rawValue: borderWindow.level.rawValue + 2)
        confirmPanel.orderOut(nil)
        statusPanel.ignoresMouseEvents = true
    }

    private func setupToolbar() {
        formatControl.segmentCount = 2
        formatControl.trackingMode = .selectOne
        formatControl.widthMode = .equal
        formatControl.setLabel("MP4", forSegment: 0)
        formatControl.setLabel("GIF", forSegment: 1)
        formatControl.setSelectedSegment(selectedFormat == .mp4 ? 0 : 1, animated: false)
        formatControl.setAccessibilityLabel(L10n.text("screenRecording.exportFormat"))
        formatControl.onSelectionChange = { [weak self] index in
            self?.selectFormat(index: index)
        }

        formatDivider.boxType = .separator
        formatDivider.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerWidth).isActive = true
        formatDivider.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerHeight).isActive = true

        optionsButton.setButtonType(.pushOnPushOff)
        optionsButton.target = self
        optionsButton.action = #selector(toggleOptionsCard)

        startButton.target = self
        startButton.action = #selector(startRequested)

        pauseButton.target = self
        pauseButton.action = #selector(togglePause)

        restartButton.target = self
        restartButton.action = #selector(restartRecording)

        editButton.target = self
        editButton.action = #selector(finishToPreview)
        saveButton.target = self
        saveButton.action = #selector(finishAndSave)
        copyButton.target = self
        copyButton.action = #selector(finishAndCopy)

        cancelButton.target = self
        cancelButton.action = #selector(cancelSession)

        toolbar.primary.addArrangedSubview(formatControl)
        toolbar.primary.addArrangedSubview(formatDivider)
        toolbar.primary.addArrangedSubview(optionsButton)
        toolbar.primary.addArrangedSubview(startButton)

        for (index, tool) in ScreenRecordingAnnotationTool.allCases.enumerated() {
            let button = ScreenshotToolbarButton(
                symbol: tool.symbol,
                title: tool.title,
                target: self,
                action: #selector(annotationToolClicked(_:))
            )
            button.setButtonType(.pushOnPushOff)
            button.tag = index
            annotationToolButtons[tool] = button
            toolbar.primary.addArrangedSubview(button)
        }

        annotationColorWell.colorWellStyle = .minimal
        annotationColorWell.color = Design.ScreenshotEditor.defaultStrokeColor
        annotationColorWell.onColorChange = { [weak self] picked in
            self?.selectAnnotationColor(picked)
        }
        annotationColorWell.setAccessibilityLabel(L10n.text("annotationColor"))
        annotationColorWell.toolTip = L10n.text("annotationColor")
        annotationColorWell.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarControlHeight).isActive = true
        annotationColorWell.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarControlHeight).isActive = true
        toolbar.primary.addArrangedSubview(annotationColorWell)

        for divider in [annotationDivider, outputDivider] {
            divider.boxType = .separator
            divider.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerWidth).isActive = true
            divider.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerHeight).isActive = true
        }
        for view in [annotationDivider, pauseButton, restartButton, outputDivider, editButton, saveButton, cancelButton, copyButton] {
            toolbar.primary.addArrangedSubview(view)
        }
        toolbar.addDeliverySlot()

        dragButton.onDragBegan = { [weak self] in
            guard let self else { return }
            self.closeOptionsCard()
            self.dismissConfirmCard(resumeIfNeeded: true)
            let frame = self.toolbarPanel.frame
            self.toolbarDragStart = CGPoint(x: frame.minX, y: frame.maxY)
        }
        dragButton.onDrag = { [weak self] delta in
            guard let self, let start = self.toolbarDragStart else { return }
            self.manualToolbarTopLeft = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
            self.positionOverlays()
        }
        dragButton.onDragEnded = { [weak self] in self?.toolbarDragStart = nil }
        toolbar.primary.addArrangedSubview(dragButton)

        toolbar.hasOptions = false
        syncAnnotationControls()

        toolbarPanel.contentView = toolbar
        updateButtonLabels()
    }

    private func setupStatusBar() {
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = Design.ScreenRecording.statusSpacing

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.indicatorDotSize),
            statusDot.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.indicatorDotSize)
        ])

        statusLabel.font = Design.ScreenRecording.timerFont
        statusLabel.lineBreakMode = .byTruncatingTail

        statusSystemAudioBadge.isHidden = true
        statusMicBadge.isHidden = true

        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.isDisplayedWhenStopped = false
        statusSpinner.widthAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true
        statusSpinner.heightAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true

        for view in [statusDot, statusSpinner, statusLabel, statusSystemAudioBadge, statusMicBadge] {
            statusStack.addArrangedSubview(view)
        }

        let surface = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotEditor.sizeToolbarRadius)
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(statusStack)
        NSLayoutConstraint.activate([
            statusStack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: Design.Space.s),
            statusStack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -Design.Space.s),
            statusStack.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            surface.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.sizeToolbarHeight)
        ])
        statusPanel.contentView = surface
    }

    private func installEventMonitors() {
        if globalKeyMonitor == nil && localKeyMonitor == nil {
            globalKeyMonitor = events.addGlobal(matching: .keyDown) { [weak self] event in
                _ = self?.handleKeyEvent(event, local: false)
            }
            localKeyMonitor = events.addLocal(matching: .keyDown) { [weak self] event in
                if self?.handleKeyEvent(event, local: true) == true { return nil }
                return event
            }
        }
        if globalClickMonitor == nil && localClickMonitor == nil {
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
            globalClickMonitor = events.addGlobal(matching: mask) { [weak self] event in
                self?.handleClickEvent(event)
            }
            localClickMonitor = events.addLocal(matching: mask) { [weak self] event in
                self?.handleClickEvent(event)
                return event
            }
        }
    }

    private func handleClickEvent(_ event: NSEvent) {
        guard !cleanedUp else { return }
        let screenPoint = NSEvent.mouseLocation
        if isOptionsCardVisible {
            let buttonRect = toolbarPanel.convertToScreen(optionsButton.convert(optionsButton.bounds, to: nil))
            if !optionsPanel.frame.contains(screenPoint) && !buttonRect.contains(screenPoint) {
                closeOptionsCard()
            }
            return
        }
        if let action = pendingConfirmAction {
            let anchor = confirmAnchorButton(for: action)
            let buttonRect = toolbarPanel.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            if !confirmPanel.frame.contains(screenPoint) && !buttonRect.contains(screenPoint) {
                dismissConfirmCard(resumeIfNeeded: true)
            }
            return
        }
        guard !isEngineStarting, !confirmPausedRecording, preferences.showsClickRipple,
              case .recording(_, _, paused: false) = phase,
              !isAnnotating else { return }
        // Ignore clicks on the recording toolbar itself when it overlaps the region.
        if toolbarPanel.frame.contains(screenPoint) { return }
        guard captureRect.contains(screenPoint), captureRect.width > 0, captureRect.height > 0 else { return }
        let normalized = CGPoint(
            x: min(max(0, (screenPoint.x - captureRect.minX) / captureRect.width), 1),
            y: min(max(0, (screenPoint.y - captureRect.minY) / captureRect.height), 1)
        )
        let right = event.type == .rightMouseDown
        cursorSampler?.mouseDown(right: right)
        overlayCompositor.addClickRipple(at: normalized, isRightClick: right)
        borderView.refreshLiveOverlay()
        ensureOverlayDisplayTimer()
    }

    private func handleKeyEvent(_ event: NSEvent, local: Bool) -> Bool {
        guard !cleanedUp, phase != .finishing, event.type == .keyDown,
              NSApp.modalWindow == nil, window?.attachedSheet == nil, toolbarPanel.attachedSheet == nil else { return false }

        if !isEngineStarting, !confirmPausedRecording, case .recording(_, _, paused: false) = phase,
           preferences.showsKeystrokes, event.keyCode != 53 {
            if let label = ScreenRecordingKeystrokeFormatter.format(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            ) {
                overlayCompositor.showKeystroke(label)
                borderView.refreshLiveOverlay()
                ensureOverlayDisplayTimer()
            }
        }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty else { return false }

        if event.keyCode == 53 {
            if isConfirmCardVisible {
                dismissConfirmCard(resumeIfNeeded: true)
                return true
            }
            if isOptionsCardVisible {
                closeOptionsCard()
                return true
            }
            if isAnnotating {
                setActiveAnnotationTool(nil)
                return true
            }
            if phase.isRecordingActive {
                // Esc is ignored during active recording so it passes through to the recorded app.
                return false
            }
            cancelSession()
            return true
        }
        guard local, !isOptionsCardVisible, !isConfirmCardVisible else { return false }
        if event.keyCode == 36 || event.keyCode == 49 {
            switch phase {
            case .ready:
                startRequested()
                return true
            case .countdown:
                skipCountdownAndRecord()
                return true
            case .recording, .finishing:
                return false
            }
        }
        return false
    }

    // MARK: - Selection Adjustment

    private func handleSelectionRectChanged(_ updatedLocalRect: CGRect) {
        guard phase == .ready else { return }
        closeOptionsCard()
        captureRect = updatedLocalRect.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        updateStatusText()
        positionOverlays()
    }

    // MARK: - Actions

    private func selectFormat(index: Int) {
        guard phase == .ready else { return }
        let next: ScreenRecordingExportFormat = index == 1 ? .gif : .mp4
        guard next != selectedFormat else { return }
        selectedFormat = next
        preferences.selectedFormat = next
        if next == .gif {
            microphoneEnabled = false
            systemAudioEnabled = false
        }
        applyPhaseUI()
    }

    @objc private func toggleOptionsCard() {
        guard phase == .ready else {
            closeOptionsCard()
            return
        }
        if isOptionsCardVisible {
            closeOptionsCard()
            return
        }
        let card: ScreenRecordingOptionsCardView
        if let existing = optionsCardView {
            existing.update(state: currentOptionsState())
            card = existing
        } else {
            let created = ScreenRecordingOptionsCardView(state: currentOptionsState())
            created.onToggleSystemAudio = { [weak self] enabled in
                self?.setSystemAudioEnabled(enabled)
            }
            created.onToggleMicrophone = { [weak self] enabled in
                self?.setMicrophoneEnabled(enabled)
            }
            created.onToggleClickRipple = { [weak self] enabled in
                guard let self else { return }
                self.preferences.showsClickRipple = enabled
                self.syncOptionsCard()
            }
            created.onToggleKeystrokes = { [weak self] enabled in
                guard let self else { return }
                self.preferences.showsKeystrokes = enabled
                self.syncOptionsCard()
            }
            created.onSelectCountdown = { [weak self] duration in
                guard let self else { return }
                self.preferences.countdownDuration = duration
                self.syncOptionsCard()
            }
            optionsCardView = created
            optionsPanel.contentView = created
            card = created
        }
        isOptionsCardVisible = true
        optionsButton.state = .on
        positionOptionsPanel(card: card)
        optionsPanel.orderFrontRegardless()
        updateOptionsPanelShadow()
    }

    private func closeOptionsCard() {
        guard isOptionsCardVisible || optionsPanel.isVisible else {
            optionsButton.state = .off
            return
        }
        isOptionsCardVisible = false
        optionsPanel.orderOut(nil)
        optionsButton.state = .off
    }

    private func currentOptionsState() -> ScreenRecordingOptionsCardView.State {
        ScreenRecordingOptionsCardView.State(
            format: selectedFormat,
            systemAudioEnabled: systemAudioEnabled,
            microphoneEnabled: microphoneEnabled,
            showsClickRipple: preferences.showsClickRipple,
            showsKeystrokes: preferences.showsKeystrokes,
            countdownDuration: preferences.countdownDuration
        )
    }

    private func syncOptionsCard() {
        guard let card = optionsCardView else { return }
        card.update(state: currentOptionsState())
        if isOptionsCardVisible {
            positionOptionsPanel(card: card)
            updateOptionsPanelShadow()
        }
    }

    private func positionOptionsPanel(card: ScreenRecordingOptionsCardView) {
        let size = card.preferredSize()
        let gap = Design.ScreenRecording.popoverAnchorGap
        let edgeInset = Design.Space.s
        let area = visibleScreenFrame.insetBy(dx: edgeInset, dy: edgeInset)
        let buttonScreenRect = toolbarPanel.convertToScreen(optionsButton.convert(optionsButton.bounds, to: nil))
        let preferredX = buttonScreenRect.midX - size.width / 2
        let x = min(max(preferredX, area.minX), max(area.minX, area.maxX - size.width)).rounded()
        let aboveY = toolbarPanel.frame.maxY + gap
        let belowY = toolbarPanel.frame.minY - gap - size.height
        let y: CGFloat
        let arrowEdge: ScreenRecordingPopoverSurface.ArrowEdge
        if aboveY + size.height <= area.maxY {
            y = aboveY
            arrowEdge = .bottom
        } else if belowY >= area.minY {
            y = belowY
            arrowEdge = .top
        } else {
            y = min(max(aboveY, area.minY), max(area.minY, area.maxY - size.height))
            arrowEdge = .bottom
        }
        card.updateArrow(edge: arrowEdge, centerX: buttonScreenRect.midX - x)
        optionsPanel.setFrame(CGRect(origin: CGPoint(x: x, y: y.rounded()), size: size), display: true)
    }

    private func updateOptionsPanelShadow() {
        guard isOptionsCardVisible, let card = optionsCardView else { return }
        let bar = ScreenshotToolbarShadowBar(
            frame: card.convert(card.shadowBodyFrame, to: nil),
            cornerRadius: card.shadowCornerRadius
        )
        optionsPanel.updateToolbarShadow(bars: [bar])
    }

    private func setSystemAudioEnabled(_ enabled: Bool) {
        guard phase == .ready, selectedFormat == .mp4 else {
            syncOptionsCard()
            return
        }
        systemAudioEnabled = enabled
        applyPhaseUI()
    }

    private func setMicrophoneEnabled(_ enabled: Bool) {
        guard phase == .ready, selectedFormat == .mp4 else {
            syncOptionsCard()
            return
        }
        if !enabled {
            microphoneEnabled = false
            applyPhaseUI()
            return
        }
        let status = ScreenRecordingMicrophonePermission.status
        switch status {
        case .authorized:
            microphoneEnabled = true
            applyPhaseUI()
        case .notDetermined:
            closeOptionsCard()
            Task { @MainActor [weak self] in
                guard let self, !self.cleanedUp, self.phase == .ready else { return }
                let granted = await self.withOverlaysSuspendedForAsyncPrompt {
                    NSApp.activate(ignoringOtherApps: true)
                    return await ScreenRecordingMicrophonePermission.requestAccess()
                }
                guard !self.cleanedUp, self.phase == .ready else { return }
                self.microphoneEnabled = granted
                self.applyPhaseUI()
            }
        case .denied, .restricted:
            microphoneEnabled = false
            closeOptionsCard()
            applyPhaseUI()
            promptOpenMicrophoneSettings()
        @unknown default:
            microphoneEnabled = false
            applyPhaseUI()
        }
    }

    private func promptOpenMicrophoneSettings() {
        let alert = NSAlert()
        alert.messageText = L10n.text("screenRecording.microphonePermissionRequired")
        alert.addButton(withTitle: L10n.text("screenRecording.openMicrophoneSettings"))
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        let response = presentModalAlertSafely(alert)
        guard response == .alertFirstButtonReturn,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        Task { @MainActor in
            _ = await PermissionSettingsNavigator(workspace: SystemPermissionSettings()).open(url)
        }
    }

    @objc private func startRequested() {
        switch phase {
        case .ready:
            closeOptionsCard()
            let countdownSeconds = preferences.countdownDuration.seconds
            if countdownSeconds > 0 {
                beginCountdown(seconds: countdownSeconds)
            } else {
                beginRecording()
            }
        case .countdown:
            skipCountdownAndRecord()
        case .recording, .finishing:
            break
        }
    }

    private func beginCountdown(seconds: Int) {
        countdownTask?.cancel()
        phase = .countdown(remaining: seconds)
        applyPhaseUI()
        countdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: seconds, through: 1, by: -1) {
                guard let self, !Task.isCancelled, !self.cleanedUp else { return }
                self.phase = .countdown(remaining: remaining)
                self.applyPhaseUI()
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled, !self.cleanedUp else { return }
            self.countdownTask = nil
            self.beginRecording()
        }
    }

    private func skipCountdownAndRecord() {
        countdownTask?.cancel()
        countdownTask = nil
        beginRecording()
    }

    private func beginRecording() {
        guard let captureRegion, let window else {
            showRecordingError(ScreenRecordingError.displayUnavailable)
            return
        }
        let excludedWindows = collectExcludedWindows(primary: window)
        let micActive = selectedFormat == .mp4 && microphoneEnabled
        let sysAudioActive = selectedFormat == .mp4 && systemAudioEnabled
        let fps = preferences.captureFramesPerSecond(for: selectedFormat)
        let showsCursor = preferences.showsCursor
        let sampler = showsCursor && preferences.showsClickRipple && !Design.Motion.reduced
            ? ScreenRecordingCursorSampler(region: captureRegion.viewport, fps: fps, compositor: overlayCompositor)
            : nil
        let config = ScreenRecordingConfiguration(
            region: captureRegion,
            excludedWindows: excludedWindows,
            microphoneEnabled: micActive,
            microphoneDeviceID: preferences.microphoneDeviceID,
            systemAudioEnabled: sysAudioActive,
            showsCursor: showsCursor && sampler == nil,
            targetFormat: selectedFormat,
            framesPerSecond: fps,
            quality: preferences.recordingQuality
        )
        overlayCompositor.clearAll()
        activeAnnotationTool = nil
        isPaused = false
        activeElapsedSeconds = 0

        let newEngine = makeEngine()
        newEngine.overlayCompositor = overlayCompositor
        newEngine.onUnexpectedFailure = { [weak self] error in
            self?.handleUnexpectedStreamFailure(error)
        }
        newEngine.onLowDiskSpace = { [weak self] in
            self?.handleLowDiskSpace()
        }
        newEngine.onAudioLevels = { [weak self] levels in
            guard let self, case .recording(_, _, paused: false) = self.phase else { return }
            self.statusSystemAudioBadge.updateLevel(levels.system)
            self.statusMicBadge.updateLevel(levels.microphone)
        }
        engine = newEngine
        isEngineStarting = true
        phase = .recording(microphoneEnabled: micActive, systemAudioEnabled: sysAudioActive, paused: false)
        applyPhaseUI()
        startElapsedTimer()
        cursorSampler = sampler
        sampler?.start()

        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self, !self.cleanedUp else { return }
            // Stopped before the engine ran, so there is nothing to record.
            guard self.phase != .finishing else {
                self.isEngineStarting = false
                self.startTask = nil
                return
            }
            do {
                try await newEngine.start(configuration: config)
                guard !self.cleanedUp, self.engine === newEngine, !Task.isCancelled else {
                    await newEngine.cancel()
                    return
                }
                if self.confirmPausedRecording || self.isPaused { newEngine.pause() }
                self.isEngineStarting = false
                self.startTask = nil
                self.segmentStartedUptime = self.recordingUptime()
                self.applyPhaseUI()
                self.updateRecordingLimit()
            } catch {
                guard !self.cleanedUp, self.engine === newEngine else { return }
                self.isEngineStarting = false
                self.startTask = nil
                self.dismissConfirmCard(resumeIfNeeded: false)
                self.stopElapsedTimer()
                self.stopOverlayDisplayTimer()
                self.engine = nil
                self.isPaused = false
                self.activeAnnotationTool = nil
                self.phase = .ready
                self.applyPhaseUI()
                self.showRecordingError(error)
            }
        }
    }

    @objc func togglePause() {
        guard case .recording(let mic, let sys, let currentlyPaused) = phase else { return }
        dismissConfirmCard(resumeIfNeeded: false)
        if currentlyPaused {
            segmentStartedUptime = recordingUptime()
            isPaused = false
            cursorSampler?.start()
            engine?.resume()
            phase = .recording(microphoneEnabled: mic, systemAudioEnabled: sys, paused: false)
        } else {
            activeElapsedSeconds = currentElapsedSeconds
            isPaused = true
            activeAnnotationTool = nil
            annotationColorWell.dismissSelection()
            statusSystemAudioBadge.stopAnimation()
            statusMicBadge.stopAnimation()
            engine?.pause()
            cursorSampler?.stop()
            phase = .recording(microphoneEnabled: mic, systemAudioEnabled: sys, paused: true)
        }
        applyPhaseUI()
        updateRecordingLimit()
    }

    private func setActiveAnnotationTool(_ tool: ScreenRecordingAnnotationTool?) {
        activeAnnotationTool = tool
        if tool == nil {
            annotationColorWell.dismissSelection()
        }
        borderView.updateAnnotation(
            active: phase.isRecordingActive && !isPaused && tool != nil,
            tool: tool ?? .pen,
            color: annotationColor
        )
        syncAnnotationControls()
        applyPhaseUI()
    }

    @objc private func annotationToolClicked(_ sender: NSButton) {
        guard case .recording(_, _, paused: false) = phase else { return }
        let tools = ScreenRecordingAnnotationTool.allCases
        guard tools.indices.contains(sender.tag) else { return }
        let clicked = tools[sender.tag]
        setActiveAnnotationTool(activeAnnotationTool == clicked ? nil : clicked)
    }

    private func selectAnnotationColor(_ color: NSColor) {
        annotationColor = ScreenRecordingStrokeColor(nsColor: color)
        borderView.updateAnnotation(
            active: phase.isRecordingActive && !isPaused && isAnnotating,
            tool: activeAnnotationTool ?? .pen,
            color: annotationColor
        )
    }

    private func syncAnnotationControls() {
        for (tool, button) in annotationToolButtons {
            button.state = tool == activeAnnotationTool ? .on : .off
        }
    }

    private func confirmAnchorButton(for action: PendingConfirmAction) -> NSView {
        switch action {
        case .discard: cancelButton
        case .restart: restartButton
        }
    }

    /// Presents a compact floating confirmation card above the clicked toolbar button and pauses recording while open.
    private func presentConfirmCard(for action: PendingConfirmAction) {
        if pendingConfirmAction == action {
            dismissConfirmCard(resumeIfNeeded: true)
            return
        }
        if pendingConfirmAction == nil, !isPaused {
            activeElapsedSeconds = currentElapsedSeconds
            confirmPausedRecording = true
            updateRecordingLimit()
            engine?.pause()
            cursorSampler?.stop()
            statusSystemAudioBadge.stopAnimation()
            statusMicBadge.stopAnimation()
        }
        activeAnnotationTool = nil
        annotationColorWell.dismissSelection()
        syncAnnotationControls()

        let message: String
        let confirmTitle: String
        switch action {
        case .discard:
            message = L10n.text("screenRecording.confirmDiscard.message")
            confirmTitle = L10n.text("screenRecording.confirmDiscard.confirm")
        case .restart:
            message = L10n.text("screenRecording.confirmRestart.message")
            confirmTitle = L10n.text("screenRecording.confirmRestart.confirm")
        }

        let card: ScreenRecordingConfirmCardView
        if let existing = confirmCardView {
            existing.configure(message: message, confirmTitle: confirmTitle)
            card = existing
        } else {
            let created = ScreenRecordingConfirmCardView(message: message, confirmTitle: confirmTitle)
            created.onConfirm = { [weak self] in
                self?.executePendingConfirmAction()
            }
            confirmCardView = created
            confirmPanel.contentView = created
            card = created
        }
        pendingConfirmAction = action
        positionConfirmPanel(card: card, anchor: confirmAnchorButton(for: action))
        confirmPanel.orderFrontRegardless()
        updateConfirmPanelShadow()
    }

    private func dismissConfirmCard(resumeIfNeeded: Bool) {
        guard pendingConfirmAction != nil || confirmPanel.isVisible else { return }
        let shouldResume = resumeIfNeeded && confirmPausedRecording && !isPaused && !cleanedUp && phase.isRecordingActive
        pendingConfirmAction = nil
        confirmPausedRecording = false
        confirmPanel.orderOut(nil)
        if shouldResume {
            segmentStartedUptime = recordingUptime()
            cursorSampler?.start()
            engine?.resume()
            updateRecordingLimit()
        }
    }

    private func executePendingConfirmAction() {
        guard let action = pendingConfirmAction else { return }
        dismissConfirmCard(resumeIfNeeded: false)
        switch action {
        case .discard:
            cancelAndClose()
        case .restart:
            performRestartRecording()
        }
    }

    private func positionConfirmPanel(card: ScreenRecordingConfirmCardView, anchor: NSView) {
        let size = card.preferredSize()
        let gap = Design.ScreenRecording.popoverAnchorGap
        let edgeInset = Design.Space.s
        let area = visibleScreenFrame.insetBy(dx: edgeInset, dy: edgeInset)
        let anchorScreenRect = toolbarPanel.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let preferredX = anchorScreenRect.midX - size.width / 2
        let x = min(max(preferredX, area.minX), max(area.minX, area.maxX - size.width)).rounded()
        let aboveY = toolbarPanel.frame.maxY + gap
        let belowY = toolbarPanel.frame.minY - gap - size.height
        let y: CGFloat
        let arrowEdge: ScreenRecordingPopoverSurface.ArrowEdge
        if aboveY + size.height <= area.maxY {
            y = aboveY
            arrowEdge = .bottom
        } else if belowY >= area.minY {
            y = belowY
            arrowEdge = .top
        } else {
            y = min(max(aboveY, area.minY), max(area.minY, area.maxY - size.height))
            arrowEdge = .bottom
        }
        card.updateArrow(edge: arrowEdge, centerX: anchorScreenRect.midX - x)
        confirmPanel.setFrame(CGRect(origin: CGPoint(x: x, y: y.rounded()), size: size), display: true)
    }

    private func updateConfirmPanelShadow() {
        guard isConfirmCardVisible, let card = confirmCardView else { return }
        let bar = ScreenshotToolbarShadowBar(
            frame: card.convert(card.shadowBodyFrame, to: nil),
            cornerRadius: Design.ScreenshotEditor.toolbarRadius
        )
        confirmPanel.updateToolbarShadow(bars: [bar])
    }

    @objc private func restartRecording() {
        guard case .recording = phase else { return }
        presentConfirmCard(for: .restart)
    }

    private func performRestartRecording() {
        guard case .recording = phase else { return }
        stopElapsedTimer()
        stopOverlayDisplayTimer()
        activeAnnotationTool = nil
        annotationColorWell.dismissSelection()
        isPaused = false
        overlayCompositor.clearAll()
        let previous = engine
        engine = nil
        Task { @MainActor [weak self] in
            if let previous {
                await previous.cancel()
            }
            guard let self, !self.cleanedUp else { return }
            self.beginRecording()
        }
    }

    private enum FinishAction { case edit, save, copy, lowDisk }

    @objc func finishToPreview() { stopRecording(.edit) }
    @objc func finishAndSave() { stopRecording(.save) }
    @objc private func finishAndCopy() { stopRecording(.copy) }

    private func handleLowDiskSpace() { stopRecording(.lowDisk) }

    private func deliverDirectly(to target: ScreenshotDeliveryTarget, from button: NSView) {
        guard phase.isRecordingActive, !cleanedUp, let coordinator = deliveryCoordinator else { return }
        pendingDeliveryRequest = coordinator.begin(target, from: button)
        stopRecording(.copy)
    }

    private func stopRecording(_ action: FinishAction) {
        guard phase.isRecordingActive, !cleanedUp, let activeEngine = engine else { return }
        dismissConfirmCard(resumeIfNeeded: false)
        let pendingStart = startTask
        // The task below may have to wait until an open alert closes; nothing after this moment belongs in the recording.
        // An engine still starting may already be writing frames.
        if NSApp.modalWindow != nil { activeEngine.pause() }
        activeAnnotationTool = nil
        phase = .finishing
        stopElapsedTimer()
        stopOverlayDisplayTimer()
        applyPhaseUI()

        finishTask = Task { @MainActor [weak self] in
            if let pendingStart {
                await pendingStart.value
            }
            guard let self, !self.cleanedUp, self.engine === activeEngine else { return }
            do {
                let clip = try await activeEngine.stop()
                guard !self.cleanedUp else {
                    try? FileManager.default.removeItem(at: clip.workspaceDirectory)
                    return
                }
                self.engine = nil

                await self.completeRecording(clip, action: action)
            } catch {
                guard !self.cleanedUp else { return }
                self.pendingDeliveryRequest?.cancel()
                self.pendingDeliveryRequest = nil
                self.engine = nil
                self.isPaused = false
                self.phase = .ready
                self.applyPhaseUI()
                self.showRecordingError(error)
            }
        }
    }

    private func completeRecording(_ clip: ScreenRecordingClip, action: FinishAction) async {
        var transferredToPreview = false
        defer {
            if !transferredToPreview {
                try? FileManager.default.removeItem(at: clip.workspaceDirectory)
            }
        }

        if action == .copy || action == .save {
            let request = ScreenRecordingExportRequest(
                format: clip.targetFormat, trim: .full(seconds: clip.seconds),
                gifQuality: clip.quality.gif
            )
            do {
                let artifact = try await ScreenRecordingExporter.export(clip: clip, request: request)
                guard !cleanedUp, !Task.isCancelled else { return }
                let lease: Int?
                let delivered: ScreenRecordingDelivered
                if action == .save {
                    guard let saved = try await output.save(artifact, window) else { throw CancellationError() }
                    lease = nil
                    delivered = ScreenRecordingDelivered(artifact, file: saved, savedFile: saved)
                } else {
                    let copied = try output.copy(artifact)
                    lease = copied.lease
                    delivered = ScreenRecordingDelivered(artifact, file: copied.file, savedFile: nil)
                }
                guard !cleanedUp, !Task.isCancelled else { return }
                output.playSound()
                let delivery = pendingDeliveryRequest
                pendingDeliveryRequest = nil
                cleanedUp = true
                let closingWindow = window
                close()
                if let lease { delivery?.copied(clipboardLease: lease, editorWindow: closingWindow) }
                onDeliveredDirectly(delivered)
                return
            } catch {
                // Keep the original clip editable after an export error or a dismissed save panel.
                pendingDeliveryRequest?.cancel()
                pendingDeliveryRequest = nil
            }
        }

        guard !cleanedUp, !Task.isCancelled else { return }
        transferredToPreview = true
        cleanedUp = true
        close()
        // The preview is on screen when this returns, so the alert below opens over it.
        let previewOpened = await onFinished(clip)
        if previewOpened, action == .lowDisk { showRecordingError(ScreenRecordingError.lowDiskSpace) }
    }

    @objc func cancelSession() {
        if phase.isRecordingActive {
            presentConfirmCard(for: .discard)
            return
        }
        cancelAndClose()
    }

    private func handleUnexpectedStreamFailure(_ error: Error) {
        guard case .recording = phase, !cleanedUp else { return }
        stopElapsedTimer()
        stopOverlayDisplayTimer()
        activeAnnotationTool = nil
        isPaused = false
        let activeEngine = engine
        engine = nil
        Task { await activeEngine?.cancel() }
        phase = .ready
        applyPhaseUI()
        showRecordingError(error)
    }

    private func showRecordingError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.text("screenRecording.title")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.text("ok"))
        _ = presentModalAlertSafely(alert)
    }

    /// Suspends all full-screen status-bar-level overlays before running a modal alert so a full-screen
    /// non-click-through overlay can never sit above the modal panel and lock the desktop.
    @discardableResult
    private func presentModalAlertSafely(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.window.level = NSWindow.Level(rawValue: ScreenshotPresentation.overlayLevel.rawValue + 5)
        alert.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return withOverlaysSuspendedForModal {
            presentAlert(alert)
        }
    }

    private func withOverlaysSuspendedForModal<T>(_ work: () -> T) -> T {
        let shouldRestore = !overlaysSuspended && (window?.isVisible ?? false)
        overlaysSuspended = true
        closeOptionsCard()
        dismissConfirmCard(resumeIfNeeded: false)
        annotationColorWell.dismissSelection()
        window?.ignoresMouseEvents = true
        toolbarPanel.ignoresMouseEvents = true
        if shouldRestore {
            toolbarPanel.orderOut(nil)
            statusPanel.orderOut(nil)
            window?.orderOut(nil)
        }
        defer {
            overlaysSuspended = false
            toolbarPanel.ignoresMouseEvents = false
            if shouldRestore && !cleanedUp {
                window?.orderFrontRegardless()
                toolbarPanel.orderFrontRegardless()
                statusPanel.orderFrontRegardless()
                applyPhaseUI()
            }
        }
        return work()
    }

    private func withOverlaysSuspendedForAsyncPrompt<T>(_ work: () async -> T) async -> T {
        let shouldRestore = !overlaysSuspended && (window?.isVisible ?? false)
        overlaysSuspended = true
        closeOptionsCard()
        dismissConfirmCard(resumeIfNeeded: false)
        annotationColorWell.dismissSelection()
        window?.ignoresMouseEvents = true
        toolbarPanel.ignoresMouseEvents = true
        if shouldRestore {
            toolbarPanel.orderOut(nil)
            statusPanel.orderOut(nil)
            window?.orderOut(nil)
        }
        let result = await work()
        overlaysSuspended = false
        toolbarPanel.ignoresMouseEvents = false
        if shouldRestore && !cleanedUp {
            window?.orderFrontRegardless()
            toolbarPanel.orderFrontRegardless()
            statusPanel.orderFrontRegardless()
            applyPhaseUI()
        }
        return result
    }

    // MARK: - UI State & Layout

    private func applyPhaseUI() {
        let isReady = phase == .ready
        let isFinishing = phase == .finishing
        let isRecording = phase.isRecordingActive
        let paused = phase.isPaused
        let countdownValue: Int?
        if case .countdown(let remaining) = phase { countdownValue = remaining } else { countdownValue = nil }

        // Border window receives pointer events only for pre-record region adjustment or active live drawing.
        let interactiveBorder = !overlaysSuspended && (isReady || (isRecording && !paused && isAnnotating))
        window?.ignoresMouseEvents = !interactiveBorder
        borderView.update(phase: phase)
        borderView.updateAnnotation(
            active: isRecording && !paused && isAnnotating,
            tool: activeAnnotationTool ?? .pen,
            color: annotationColor
        )

        if !isReady {
            closeOptionsCard()
        }
        formatControl.isHidden = !isReady
        formatDivider.isHidden = !isReady
        optionsButton.isHidden = !isReady
        optionsButton.state = isOptionsCardVisible ? .on : .off
        startButton.isHidden = !(isReady || countdownValue != nil)

        for (tool, button) in annotationToolButtons {
            button.isHidden = !isRecording
            button.isEnabled = isRecording && !paused && !isEngineStarting
            button.state = tool == activeAnnotationTool ? .on : .off
        }
        annotationColorWell.isHidden = !isRecording
        annotationColorWell.isEnabled = isRecording && !paused && !isEngineStarting
        annotationDivider.isHidden = !isRecording

        pauseButton.isHidden = !isRecording
        pauseButton.isEnabled = isRecording && !isEngineStarting
        restartButton.isHidden = !isRecording
        restartButton.isEnabled = isRecording && !isEngineStarting
        outputDivider.isHidden = !isRecording
        for button in [editButton, saveButton, copyButton] {
            button.isHidden = !isRecording
            button.isEnabled = isRecording && !isEngineStarting
        }
        cancelButton.isHidden = isFinishing

        toolbar.hasOptions = false

        let showDelivery = isRecording && !deliveryTargets.isEmpty
        toolbar.deliveryButtons.isHidden = !showDelivery
        if showDelivery {
            toolbar.deliveryButtons.setTargets(deliveryTargets) { [weak self] target, button in
                self?.deliverDirectly(to: target, from: button)
            }
        } else {
            toolbar.deliveryButtons.setTargets([]) { _, _ in }
        }

        statusDot.isHidden = isFinishing
        statusDot.isPaused = paused
        statusDot.alphaValue = 1
        if isFinishing {
            statusSpinner.isHidden = false
            statusSpinner.startAnimation(nil)
        } else {
            statusSpinner.stopAnimation(nil)
            statusSpinner.isHidden = true
        }
        let showAudioBadges = (isReady || isRecording) && selectedFormat == .mp4
        statusSystemAudioBadge.isHidden = !(showAudioBadges && systemAudioEnabled)
        statusMicBadge.isHidden = !(showAudioBadges && microphoneEnabled)
        statusSystemAudioBadge.setRecording(isRecording && !paused && systemAudioEnabled)
        statusMicBadge.setRecording(isRecording && !paused && microphoneEnabled)

        syncOptionsCard()
        updateButtonLabels()
        updateButtonStyling()
        updateStatusText()
        positionOverlays()
    }

    private func updateButtonLabels() {
        formatControl.setAccessibilityLabel(L10n.text("screenRecording.exportFormat"))
        optionsButton.updateLocalizedLabel(L10n.text("screenRecording.options"))

        let startTitle: String
        if case .countdown = phase {
            startTitle = L10n.text("screenRecording.startNow")
        } else {
            startTitle = L10n.text("screenRecording.start")
        }
        startButton.updateLocalizedLabel(startTitle)

        let pauseTitle = isPaused ? L10n.text("screenRecording.resume") : L10n.text("screenRecording.pause")
        pauseButton.image = Design.Icon.symbol(isPaused ? "play.fill" : "pause.fill", description: pauseTitle)?
            .withSymbolConfiguration(.init(pointSize: Design.ScreenshotEditor.toolbarSymbolSize, weight: .regular))
        pauseButton.updateLocalizedLabel(pauseTitle)

        restartButton.updateLocalizedLabel(L10n.text("screenRecording.restart"))
        editButton.updateLocalizedLabel(L10n.text("screenRecording.edit"))
        saveButton.updateLocalizedLabel(L10n.text("save"))
        copyButton.updateLocalizedLabel(L10n.text("capture.finishAndCopy"))
        cancelButton.updateLocalizedLabel(L10n.text("cancel"))
        annotationColorWell.setAccessibilityLabel(L10n.text("annotationColor"))
        annotationColorWell.toolTip = L10n.text("annotationColor")
        for (tool, button) in annotationToolButtons {
            button.updateLocalizedLabel(tool.title)
        }
    }

    private func updateButtonStyling() {
        let startTitle: String
        if case .countdown = phase {
            startTitle = L10n.text("screenRecording.startNow")
        } else {
            startTitle = L10n.text("screenRecording.start")
        }
        startButton.image = Design.Icon.symbol("record.circle.fill", description: startTitle, tint: Design.ScreenRecording.accent)?
            .withSymbolConfiguration(.init(pointSize: Design.ScreenshotEditor.toolbarSymbolSize, weight: .regular))
        optionsButton.state = isOptionsCardVisible ? .on : .off
        syncAnnotationControls()
    }

    private func updateStatusText() {
        switch phase {
        case .ready:
            let w = Int(captureRect.width.rounded())
            let h = Int(captureRect.height.rounded())
            statusLabel.stringValue = L10n.format("screenRecording.readySize", Int64(w), Int64(h))
        case .countdown(let remaining):
            statusLabel.stringValue = L10n.format("screenRecording.startingIn", Int64(remaining))
        case .recording(_, _, let paused):
            let elapsed = currentElapsedSeconds
            let clock = ScreenRecordingFormatting.clockText(seconds: elapsed)
            if paused {
                statusLabel.stringValue = "\(clock) · \(L10n.text("screenRecording.paused"))"
            } else if let left = selectedFormat.remainingWarningSeconds(at: elapsed) {
                let countdown = ScreenRecordingFormatting.clockText(seconds: Double(left))
                statusLabel.stringValue = "\(clock) · \(L10n.format("screenRecording.timeRemaining", countdown))"
            } else {
                statusLabel.stringValue = clock
            }
        case .finishing:
            statusLabel.stringValue = L10n.text("screenRecording.finishing")
        }
        resizeStatusPanel()
    }

    private func positionOverlays() {
        let gap = Design.Space.s
        let maxPrimaryWidth = visibleScreenFrame.width - gap * 2
        toolbar.fitVisibleContent(maximumOptionsWidth: maxPrimaryWidth, maximumPrimaryWidth: maxPrimaryWidth)
        let toolbarSize = toolbar.fittingSize
        toolbarPanel.setContentSize(toolbarSize)

        let area = visibleScreenFrame.insetBy(dx: gap, dy: gap)
        let placement: CGRect
        if let manual = manualToolbarTopLeft {
            let x = min(max(manual.x, area.minX), max(area.minX, area.maxX - toolbarSize.width))
            let y = min(max(manual.y - toolbarSize.height, area.minY), max(area.minY, area.maxY - toolbarSize.height))
            placement = CGRect(origin: CGPoint(x: x, y: y), size: toolbarSize)
        } else {
            let preferredX = min(max(captureRect.maxX - toolbarSize.width, area.minX), max(area.minX, area.maxX - toolbarSize.width))
            let belowY = captureRect.minY - gap - toolbarSize.height
            let aboveY = captureRect.maxY + gap
            let y: CGFloat
            if belowY >= area.minY {
                y = belowY
            } else if aboveY + toolbarSize.height <= area.maxY {
                y = aboveY
            } else {
                y = min(max(captureRect.minY + gap, area.minY), max(area.minY, area.maxY - toolbarSize.height))
            }
            placement = CGRect(origin: CGPoint(x: preferredX, y: y), size: toolbarSize)
        }

        resizeStatusPanel()
        let finalToolbar = ScreenshotToolbarPlacement.avoidingDimensions(
            placement, dimensions: statusPanel.frame, screen: visibleScreenFrame, gap: gap
        )
        toolbarPanel.setFrame(finalToolbar, display: true)
        toolbar.updateShadow()
        if isOptionsCardVisible, let card = optionsCardView {
            positionOptionsPanel(card: card)
            updateOptionsPanelShadow()
        }
        if let action = pendingConfirmAction, let card = confirmCardView {
            positionConfirmPanel(card: card, anchor: confirmAnchorButton(for: action))
            updateConfirmPanelShadow()
        }
    }

    private func resizeStatusPanel() {
        guard let contentView = statusPanel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize
        let gap = Design.Space.s
        let x = min(max(captureRect.minX, visibleScreenFrame.minX + gap), visibleScreenFrame.maxX - size.width - gap)
        let aboveY = captureRect.maxY + gap
        let y: CGFloat
        if aboveY + size.height <= visibleScreenFrame.maxY - gap {
            y = aboveY
        } else {
            y = max(visibleScreenFrame.minY + gap, captureRect.maxY - size.height - gap)
        }
        let target = CGRect(origin: CGPoint(x: x, y: y), size: size)
        statusPanel.setFrame(target, display: true)
        updateStatusPanelShadow()
    }

    private func updateStatusPanelShadow() {
        guard let content = statusPanel.contentView else { return }
        let bar = ScreenshotToolbarShadowBar(
            frame: content.convert(content.bounds, to: nil),
            cornerRadius: Design.ScreenshotEditor.sizeToolbarRadius
        )
        statusPanel.updateToolbarShadow(bars: [bar])
    }

    /// Schedule against active recording time, independent of the status dot animation.
    func updateRecordingLimit() {
        limitTimer?.invalidate()
        limitTimer = nil
        guard let limit = selectedFormat.recordingLimit, phase.isRecordingActive,
              !isEngineStarting, !isPaused, !confirmPausedRecording, !cleanedUp else { return }
        let elapsed = currentElapsedSeconds
        guard elapsed < limit else {
            finishToPreview()
            return
        }

        let next: TimeInterval
        if let remaining = selectedFormat.remainingWarningSeconds(at: elapsed) {
            next = limit - Double(remaining - 1)
            updateStatusText()
        } else {
            next = limit - ScreenRecordingExportFormat.warningInterval
        }
        let timer = Timer(timeInterval: next - elapsed, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRecordingLimit() }
        }
        RunLoop.main.add(timer, forMode: .common)
        limitTimer = timer
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        pulseBright = true
        let timer = Timer(timeInterval: Design.ScreenRecording.statusDotPulseInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, case .recording(_, _, let paused) = self.phase else { return }
                self.updateStatusText()
                if paused {
                    self.statusDot.alphaValue = 1.0
                } else if !Design.Motion.reduced {
                    self.pulseBright.toggle()
                    self.statusDot.alphaValue = self.pulseBright ? 1.0 : 0.35
                } else {
                    self.statusDot.alphaValue = 1.0
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    private func stopElapsedTimer() {
        cursorSampler?.stop()
        cursorSampler = nil
        limitTimer?.invalidate()
        limitTimer = nil
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        statusDot.alphaValue = 1.0
    }

    private func ensureOverlayDisplayTimer() {
        guard overlayDisplayTimer == nil, phase.isRecordingActive else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.phase.isRecordingActive else {
                    self.stopOverlayDisplayTimer()
                    return
                }
                self.borderView.refreshLiveOverlay()
                if !self.overlayCompositor.hasAnimatedContent() && !self.isAnnotating {
                    self.stopOverlayDisplayTimer()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        overlayDisplayTimer = timer
    }

    private func stopOverlayDisplayTimer() {
        overlayDisplayTimer?.invalidate()
        overlayDisplayTimer = nil
    }

    private func cleanupMonitorsAndTimers() {
        closeOptionsCard()
        dismissConfirmCard(resumeIfNeeded: false)
        annotationColorWell.dismissSelection()
        statusSystemAudioBadge.stopAnimation()
        statusMicBadge.stopAnimation()
        stopElapsedTimer()
        stopOverlayDisplayTimer()
        countdownTask?.cancel()
        countdownTask = nil
        startTask?.cancel()
        startTask = nil
        isEngineStarting = false
        finishTask?.cancel()
        finishTask = nil
        if let globalKeyMonitor { events.remove(globalKeyMonitor) }
        if let localKeyMonitor { events.remove(localKeyMonitor) }
        if let globalClickMonitor { events.remove(globalClickMonitor) }
        if let localClickMonitor { events.remove(localClickMonitor) }
        globalKeyMonitor = nil
        localKeyMonitor = nil
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    private func cleanupAndCancelEngine() {
        cleanupMonitorsAndTimers()
        pendingDeliveryRequest?.cancel()
        pendingDeliveryRequest = nil
        let activeEngine = engine
        engine = nil
        if let activeEngine {
            Task { await activeEngine.cancel() }
        }
    }

    private func collectExcludedWindows(primary: NSWindow) -> Set<CGWindowID> {
        var panels = [primary, toolbarPanel, statusPanel, optionsPanel, confirmPanel]
        if NSColorPanel.sharedColorPanelExists { panels.append(NSColorPanel.shared) }
        let windows = panels + panels.flatMap { $0.childWindows ?? [] }
        return Set(windows.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
    }
}

/// Draws the recording selection overlay, handles pre-record 8-handle resize & drag-move,
/// and renders live annotations/ripples/keystrokes during active recording.
@MainActor
private final class ScreenRecordingBorderView: NSView {
    private enum SelectionDragMode {
        case move
        case resize(left: Bool, right: Bool, bottom: Bool, top: Bool)
    }

    private static let handleHitRadius: CGFloat = 10

    var onRectChanged: ((CGRect) -> Void)?
    var onOverlayMutated: (() -> Void)?

    private var rect: CGRect
    private let overlayCompositor: ScreenRecordingOverlayCompositor
    private let shade = CAShapeLayer()
    private let border = CAShapeLayer()
    private let handles = CAShapeLayer()
    private lazy var liveOverlay = ScreenshotEditorLayersOverlay { [weak self] in
        guard let self, let context = NSGraphicsContext.current?.cgContext else { return }
        overlayCompositor.draw(in: context, canvasRect: CGRect(origin: .zero, size: rect.size), scale: 1)
    }
    private let countdownOverlay = ScreenRecordingCountdownOverlayView(frame: .zero)
    private var palette = ThemePalette.system
    private var phase: ScreenRecordingPhase = .ready
    private var annotating = false
    private var annotationTool: ScreenRecordingAnnotationTool = .pen
    private var annotationColor: ScreenRecordingStrokeColor = .defaultColor

    private var dragMode: SelectionDragMode?
    private var dragStartPoint: CGPoint = .zero
    private var dragStartRect: CGRect = .zero
    private var isDrawingStroke = false
    private var hoverTrackingArea: NSTrackingArea?

    init(frame: CGRect, rect: CGRect, overlayCompositor: ScreenRecordingOverlayCompositor) {
        self.rect = rect
        self.overlayCompositor = overlayCompositor
        super.init(frame: frame)
        wantsLayer = true
        shade.fillRule = .evenOdd
        border.fillColor = nil
        border.lineDashPattern = Design.ScreenRecording.selectionDashPattern
        handles.lineWidth = Design.ScreenshotCapture.borderWidth
        for shape in [shade, border, handles] { layer?.addSublayer(shape) }
        addSubview(countdownOverlay)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    func update(phase: ScreenRecordingPhase) {
        self.phase = phase
        if phase != .ready {
            dragMode = nil
        }
        if case .countdown(let remaining) = phase {
            countdownOverlay.updateGeometry(for: rect)
            countdownOverlay.showStep(remaining)
        } else {
            countdownOverlay.hide()
        }
        needsDisplay = true
    }

    func updateAnnotation(active: Bool, tool: ScreenRecordingAnnotationTool, color: ScreenRecordingStrokeColor) {
        annotating = active
        annotationTool = tool
        annotationColor = color
        if !active && isDrawingStroke {
            overlayCompositor.endStroke()
            isDrawingStroke = false
        }
        refreshLiveOverlay()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if phase == .ready {
            updateCursorForReadyState(at: point)
        } else if annotating && phase.isRecordingActive {
            (rect.contains(point) ? NSCursor.crosshair : NSCursor.arrow).set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if phase == .ready {
            if let mode = hitTestReadySelection(at: point) {
                dragMode = mode
                dragStartPoint = point
                dragStartRect = rect
                if case .move = mode {
                    NSCursor.closedHand.set()
                }
            }
            return
        }
        if annotating && phase.isRecordingActive && rect.contains(point) {
            isDrawingStroke = true
            overlayCompositor.beginStroke(tool: annotationTool, color: annotationColor, at: normalizedPoint(point))
            refreshLiveOverlay()
            onOverlayMutated?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if phase == .ready, let mode = dragMode {
            let dx = point.x - dragStartPoint.x
            let dy = point.y - dragStartPoint.y
            let updated = applySelectionDrag(mode: mode, dx: dx, dy: dy)
            if updated != rect {
                rect = updated
                needsDisplay = true
                onRectChanged?(updated)
            }
            return
        }
        if isDrawingStroke {
            overlayCompositor.appendPoint(normalizedPoint(point))
            refreshLiveOverlay()
            onOverlayMutated?()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if dragMode != nil {
            dragMode = nil
            let point = convert(event.locationInWindow, from: nil)
            updateCursorForReadyState(at: point)
            return
        }
        if isDrawingStroke {
            overlayCompositor.endStroke()
            isDrawingStroke = false
            refreshLiveOverlay()
            onOverlayMutated?()
        }
    }

    private func normalizedPoint(_ viewPoint: CGPoint) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        return CGPoint(
            x: min(max(0, (viewPoint.x - rect.minX) / rect.width), 1),
            y: min(max(0, (viewPoint.y - rect.minY) / rect.height), 1)
        )
    }

    private func handlePoints(for r: CGRect) -> [(CGPoint, SelectionDragMode)] {
        [
            (CGPoint(x: r.minX, y: r.maxY), .resize(left: true, right: false, bottom: false, top: true)),
            (CGPoint(x: r.midX, y: r.maxY), .resize(left: false, right: false, bottom: false, top: true)),
            (CGPoint(x: r.maxX, y: r.maxY), .resize(left: false, right: true, bottom: false, top: true)),
            (CGPoint(x: r.minX, y: r.midY), .resize(left: true, right: false, bottom: false, top: false)),
            (CGPoint(x: r.maxX, y: r.midY), .resize(left: false, right: true, bottom: false, top: false)),
            (CGPoint(x: r.minX, y: r.minY), .resize(left: true, right: false, bottom: true, top: false)),
            (CGPoint(x: r.midX, y: r.minY), .resize(left: false, right: false, bottom: true, top: false)),
            (CGPoint(x: r.maxX, y: r.minY), .resize(left: false, right: true, bottom: true, top: false))
        ]
    }

    private func hitTestReadySelection(at point: CGPoint) -> SelectionDragMode? {
        for (center, mode) in handlePoints(for: rect) {
            if hypot(point.x - center.x, point.y - center.y) <= Self.handleHitRadius {
                return mode
            }
        }
        if rect.contains(point) {
            return .move
        }
        return nil
    }

    private func updateCursorForReadyState(at point: CGPoint) {
        guard let mode = hitTestReadySelection(at: point) else {
            NSCursor.arrow.set()
            return
        }
        switch mode {
        case .move:
            NSCursor.openHand.set()
        case .resize(let left, let right, let bottom, let top):
            let horiz = left || right
            let vert = bottom || top
            if horiz && !vert {
                NSCursor.resizeLeftRight.set()
            } else if vert && !horiz {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.crosshair.set()
            }
        }
    }

    private func applySelectionDrag(mode: SelectionDragMode, dx: CGFloat, dy: CGFloat) -> CGRect {
        let minSide = ScreenRecordingSelection.minimumSide
        switch mode {
        case .move:
            let x = min(max(bounds.minX, dragStartRect.minX + dx), max(bounds.minX, bounds.maxX - dragStartRect.width))
            let y = min(max(bounds.minY, dragStartRect.minY + dy), max(bounds.minY, bounds.maxY - dragStartRect.height))
            return CGRect(x: x.rounded(), y: y.rounded(), width: dragStartRect.width.rounded(), height: dragStartRect.height.rounded())
        case .resize(let left, let right, let bottom, let top):
            var minX = dragStartRect.minX
            var maxX = dragStartRect.maxX
            var minY = dragStartRect.minY
            var maxY = dragStartRect.maxY
            if left {
                minX = min(max(bounds.minX, dragStartRect.minX + dx), maxX - minSide)
            }
            if right {
                maxX = max(min(bounds.maxX, dragStartRect.maxX + dx), minX + minSide)
            }
            if bottom {
                minY = min(max(bounds.minY, dragStartRect.minY + dy), maxY - minSide)
            }
            if top {
                maxY = max(min(bounds.maxY, dragStartRect.maxY + dy), minY + minSide)
            }
            return CGRect(
                x: minX.rounded(),
                y: minY.rounded(),
                width: max(minSide, (maxX - minX).rounded()),
                height: max(minSide, (maxY - minY).rounded())
            )
        }
    }

    // Keep the screen-size view vector-only. Allocate pixels just for the selected
    // area while annotations, click ripples, or the shortcut HUD are visible.
    func refreshLiveOverlay() {
        guard (phase.isRecordingActive || phase == .finishing), overlayCompositor.hasVisibleContent() else {
            if liveOverlay.superview != nil {
                liveOverlay.layer?.contents = nil
                liveOverlay.removeFromSuperview()
            }
            return
        }
        liveOverlay.frame = rect
        if liveOverlay.superview == nil { addSubview(liveOverlay) }
        liveOverlay.needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for shape in [shade, border, handles] {
            shape.frame = bounds
            shape.contentsScale = window?.backingScaleFactor ?? 1
        }
        let accent = palette.captureAccent.cgColor
        handles.path = nil
        switch phase {
        case .ready, .countdown:
            shade.fillColor = Design.ScreenshotCapture.maskFill.cgColor
            shade.path = FrozenCaptureMask.shadePath(in: bounds, revealing: [rect], cornerRadii: .zero)
            border.strokeColor = accent
            border.lineWidth = Design.ScreenshotCapture.borderWidth
            border.path = CGPath(rect: rect, transform: nil)
            if phase == .ready {
                let size = Design.ScreenRecording.selectionHandleSize
                let marks = CGMutablePath()
                for (center, _) in handlePoints(for: rect) {
                    marks.addEllipse(in: CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size))
                }
                handles.fillColor = Design.ScreenRecording.selectionHandleFill.cgColor
                handles.strokeColor = accent
                handles.path = marks
            }
        case .recording, .finishing:
            shade.path = nil
            border.strokeColor = phase.isPaused ? Design.ScreenRecording.pausedIndicator.cgColor : accent
            border.lineWidth = Design.ScreenRecording.recordingBorderWidth
            let half = border.lineWidth / 2
            border.path = CGPath(rect: rect.insetBy(dx: -half, dy: -half), transform: nil)
        }
    }
}

private final class ScreenRecordingIndicatorDot: NSView {
    var isPaused = false {
        didSet { if isPaused != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = isPaused ? Design.ScreenRecording.pausedIndicator : Design.ScreenRecording.accent
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
