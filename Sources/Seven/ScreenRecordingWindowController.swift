import AppKit
import CoreGraphics

enum ScreenRecordingCompletionOutcome: Equatable {
    case preview(ScreenRecordingClip)
    case deliveredDirectly
}

/// Manages pre-recording setup, optional 3-second countdown, and active region recording overlay.
/// The selection border stays click-through and excluded from ScreenCaptureKit output.
@MainActor
final class ScreenRecordingWindowController: NSWindowController, NSWindowDelegate, ThemeApplying {
    let sessionID: UUID
    let captureRect: CGRect
    let screenFrame: CGRect
    private let visibleScreenFrame: CGRect
    private let captureRegion: ScreenshotScrollCaptureRegion?
    private let preferences: ScreenRecordingPreferences
    private let makeEngine: () -> any ScreenRecordingEngineProtocol
    private let events: any ScreenshotScrollEventMonitoring
    private let onFinished: (ScreenRecordingClip) -> Void
    private let onDeliveredDirectly: () -> Void
    private let onCancel: () -> Void

    private var engine: (any ScreenRecordingEngineProtocol)?
    private(set) var phase: ScreenRecordingPhase = .ready
    private var selectedFormat: ScreenRecordingExportFormat
    private var microphoneEnabled = false
    private var startedUptime: TimeInterval = 0
    private var elapsedTimer: Timer?
    private var countdownTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var globalEscapeMonitor: Any?
    private var localKeyMonitor: Any?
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
    private let toolbar = ScreenshotEditorToolbar(compactStatus: true)
    private let statusStack = NSStackView()
    private let statusDot = ScreenRecordingIndicatorDot()
    private let statusLabel = NSTextField(labelWithString: "")
    private let statusMicBadge = NSImageView()
    private let statusSpinner = NSProgressIndicator()

    private let formatControl = SlidingSegmentedControl(size: .regular)
    private let formatDivider = ScreenshotToolbarDivider()
    private let micButton: ScreenshotToolbarButton
    private let startButton: ScreenshotToolbarButton
    private let restartButton: ScreenshotToolbarButton
    private let finishButton: ScreenshotToolbarButton
    private let cancelButton: ScreenshotToolbarButton
    private let dragButton = ScreenshotToolbarDragButton()

    private var toolbarDragStart: CGPoint?
    private var manualToolbarTopLeft: CGPoint?
    private var palette = ThemePalette.system

    init(
        rect: CGRect,
        sessionID: UUID = UUID(),
        preferences: ScreenRecordingPreferences = ScreenRecordingPreferences(),
        events: (any ScreenshotScrollEventMonitoring)? = nil,
        makeEngine: (@MainActor () -> any ScreenRecordingEngineProtocol)? = nil,
        onFinished: @escaping (ScreenRecordingClip) -> Void,
        onDeliveredDirectly: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {}
    ) {
        self.sessionID = sessionID
        self.captureRect = rect
        self.preferences = preferences
        self.selectedFormat = preferences.selectedFormat
        self.events = events ?? ScreenshotScrollSystemEvents()
        self.makeEngine = makeEngine ?? { ScreenRecordingEngine() }
        self.onFinished = onFinished
        self.onDeliveredDirectly = onDeliveredDirectly
        self.onCancel = onCancel

        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(rect) })
            ?? NSScreen.main
        let displayFrame = screen?.frame ?? rect
        self.screenFrame = displayFrame
        self.visibleScreenFrame = screen?.visibleFrame ?? displayFrame
        let screenNumber = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        self.captureRegion = screenNumber.map {
            ScreenshotScrollCaptureRegion(displayID: $0.uint32Value, viewport: rect, displayFrame: displayFrame)
        }

        let localRect = rect.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
        self.borderView = ScreenRecordingBorderView(frame: CGRect(origin: .zero, size: displayFrame.size), rect: localRect)

        self.micButton = ScreenshotToolbarButton(
            symbol: "mic.slash",
            title: L10n.text("screenRecording.microphone"),
            target: nil,
            action: nil
        )
        self.startButton = ScreenshotToolbarButton(
            symbol: "record.circle.fill",
            title: L10n.text("screenRecording.start"),
            target: nil,
            action: nil
        )
        self.restartButton = ScreenshotToolbarButton(
            symbol: "arrow.counterclockwise",
            title: L10n.text("screenRecording.restart"),
            target: nil,
            action: nil
        )
        self.finishButton = ScreenshotToolbarButton(
            symbol: "checkmark",
            title: L10n.text("screenRecording.finish"),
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
        borderWindow.ignoresMouseEvents = true
        borderWindow.animationBehavior = .none
        borderWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        borderWindow.contentView = borderView

        super.init(window: borderWindow)
        borderWindow.delegate = self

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
        statusLabel.textColor = palette.ink
        statusMicBadge.contentTintColor = palette.inkSecondary
        updateButtonStyling()
        toolbar.updateShadow()
        updateStatusPanelShadow()
    }

    func refreshInterfaceLanguage() {
        window?.title = L10n.text("screenRecording.selectionTitle")
        toolbarPanel.title = L10n.text("screenRecording.toolbar")
        statusPanel.title = L10n.text("screenRecording.status")
        dragButton.updateLocalizedLabel(L10n.text("dragToolbar"))
        toolbar.deliveryButtons.refresh()
        updateButtonLabels()
        updateStatusText()
        positionOverlays()
    }

    /// Triggered when the user presses the global screen-recording shortcut while recording is active.
    func handleGlobalShortcut() {
        switch phase {
        case .ready:
            startRequested()
        case .countdown:
            skipCountdownAndRecord()
        case .recording:
            finishToPreview()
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
        if shouldNotifyCancel {
            onCancel()
        }
    }

    // MARK: - Setup

    private func setupPanels(attachedTo borderWindow: NSPanel) {
        toolbarPanel.title = L10n.text("screenRecording.toolbar")
        statusPanel.title = L10n.text("screenRecording.status")
        for panel in [toolbarPanel, statusPanel] {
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

        micButton.setButtonType(.pushOnPushOff)
        micButton.target = self
        micButton.action = #selector(toggleMicrophone)

        startButton.target = self
        startButton.action = #selector(startRequested)

        restartButton.target = self
        restartButton.action = #selector(restartRecording)

        finishButton.target = self
        finishButton.action = #selector(finishToPreview)

        cancelButton.target = self
        cancelButton.action = #selector(cancelSession)

        toolbar.primary.addArrangedSubview(formatControl)
        toolbar.primary.addArrangedSubview(formatDivider)
        for button in [micButton, startButton, restartButton, finishButton, cancelButton] {
            toolbar.primary.addArrangedSubview(button)
        }
        toolbar.addDeliverySlot()

        dragButton.onDragBegan = { [weak self] in
            guard let self else { return }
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

        statusMicBadge.image = Design.Icon.symbol("mic.fill", description: L10n.text("screenRecording.microphone"))?
            .withSymbolConfiguration(.init(pointSize: Design.ScreenshotEditor.sizeSymbolSize, weight: .regular))
        statusMicBadge.isHidden = true

        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.isDisplayedWhenStopped = false
        statusSpinner.widthAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true
        statusSpinner.heightAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true

        for view in [statusDot, statusSpinner, statusLabel, statusMicBadge] {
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
        guard globalEscapeMonitor == nil, localKeyMonitor == nil else { return }
        globalEscapeMonitor = events.addGlobal(matching: .keyDown) { [weak self] event in
            _ = self?.handleKeyEvent(event, local: false)
        }
        localKeyMonitor = events.addLocal(matching: .keyDown) { [weak self] event in
            if self?.handleKeyEvent(event, local: true) == true { return nil }
            return event
        }
    }

    private func handleKeyEvent(_ event: NSEvent, local: Bool) -> Bool {
        guard !cleanedUp, phase != .finishing, event.type == .keyDown,
              NSApp.modalWindow == nil, window?.attachedSheet == nil, toolbarPanel.attachedSheet == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty else { return false }

        if event.keyCode == 53 {
            cancelSession()
            return true
        }
        guard local else { return false }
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

    // MARK: - Actions

    private func selectFormat(index: Int) {
        guard phase == .ready else { return }
        let next: ScreenRecordingExportFormat = index == 1 ? .gif : .mp4
        guard next != selectedFormat else { return }
        selectedFormat = next
        preferences.selectedFormat = next
        if next == .gif {
            microphoneEnabled = false
        }
        applyPhaseUI()
    }

    @objc private func toggleMicrophone() {
        guard phase == .ready, selectedFormat == .mp4 else { return }
        if microphoneEnabled {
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
            Task { @MainActor [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                let granted = await ScreenRecordingMicrophonePermission.requestAccess()
                guard let self, !self.cleanedUp, self.phase == .ready else { return }
                self.microphoneEnabled = granted
                self.applyPhaseUI()
            }
        case .denied, .restricted:
            microphoneEnabled = false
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
        guard AppAlert.runModal(alert) == .alertFirstButtonReturn,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        Task { @MainActor in
            _ = await PermissionSettingsNavigator(workspace: SystemPermissionSettings()).open(url)
        }
    }

    @objc private func startRequested() {
        switch phase {
        case .ready:
            if preferences.countdownEnabled {
                beginCountdown()
            } else {
                beginRecording()
            }
        case .countdown:
            skipCountdownAndRecord()
        case .recording, .finishing:
            break
        }
    }

    private func beginCountdown() {
        countdownTask?.cancel()
        phase = .countdown(remaining: 3)
        applyPhaseUI()
        countdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: 3, through: 1, by: -1) {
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
        let config = ScreenRecordingConfiguration(
            region: captureRegion,
            excludedWindows: excludedWindows,
            microphoneEnabled: micActive,
            targetFormat: selectedFormat
        )
        let newEngine = makeEngine()
        newEngine.onUnexpectedFailure = { [weak self] error in
            self?.handleUnexpectedStreamFailure(error)
        }
        engine = newEngine
        phase = .recording(microphoneEnabled: micActive)
        startedUptime = ProcessInfo.processInfo.systemUptime
        applyPhaseUI()
        startElapsedTimer()

        Task { @MainActor [weak self] in
            guard let self, !self.cleanedUp else { return }
            do {
                try await newEngine.start(configuration: config)
            } catch {
                guard !self.cleanedUp else { return }
                self.stopElapsedTimer()
                self.engine = nil
                self.phase = .ready
                self.applyPhaseUI()
                self.showRecordingError(error)
            }
        }
    }

    @objc private func restartRecording() {
        guard case .recording = phase else { return }
        stopElapsedTimer()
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

    @objc private func finishToPreview() {
        guard case .recording = phase else { return }
        stopRecording(directDelivery: nil)
    }

    private func deliverDirectly(to target: ScreenshotDeliveryTarget, from button: NSView) {
        guard case .recording = phase, let coordinator = deliveryCoordinator else { return }
        let request = coordinator.begin(target, from: button)
        pendingDeliveryRequest = request
        stopRecording(directDelivery: request)
    }

    private func stopRecording(directDelivery: ScreenshotDeliveryRequest?) {
        guard let activeEngine = engine else { return }
        phase = .finishing
        stopElapsedTimer()
        applyPhaseUI()

        finishTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let clip = try await activeEngine.stop()
                guard !self.cleanedUp else {
                    try? FileManager.default.removeItem(at: clip.workspaceDirectory)
                    return
                }
                self.engine = nil

                if let directDelivery {
                    let format = clip.targetFormat
                    let trim = ScreenRecordingTrimRange.full(seconds: clip.seconds)
                    let exportRequest = ScreenRecordingExportRequest(
                        format: format, trim: trim, gifQuality: self.preferences.gifQuality
                    )
                    if let artifact = try? await ScreenRecordingExporter.export(clip: clip, request: exportRequest),
                       let copied = try? ScreenRecordingDelivery.copyToPasteboard(artifact: artifact) {
                        _ = copied.staged
                        ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                        self.cleanedUp = true
                        self.pendingDeliveryRequest = nil
                        let closingWindow = self.window
                        self.close()
                        directDelivery.copied(clipboardLease: copied.lease, editorWindow: closingWindow)
                        try? FileManager.default.removeItem(at: clip.workspaceDirectory)
                        self.onDeliveredDirectly()
                        return
                    }
                    // Fall back to the preview window if direct export fails so the recording is never lost.
                    directDelivery.cancel()
                    self.pendingDeliveryRequest = nil
                }

                self.cleanedUp = true
                self.close()
                self.onFinished(clip)
            } catch {
                guard !self.cleanedUp else { return }
                directDelivery?.cancel()
                self.pendingDeliveryRequest = nil
                self.engine = nil
                self.phase = .ready
                self.applyPhaseUI()
                self.showRecordingError(error)
            }
        }
    }

    @objc private func cancelSession() {
        cancelAndClose()
    }

    private func handleUnexpectedStreamFailure(_ error: Error) {
        guard case .recording = phase, !cleanedUp else { return }
        stopElapsedTimer()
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
        AppAlert.runModal(alert)
    }

    // MARK: - UI State & Layout

    private func applyPhaseUI() {
        let isReady = phase == .ready
        let isFinishing = phase == .finishing
        let isRecording: Bool
        if case .recording = phase { isRecording = true } else { isRecording = false }
        let countdownValue: Int?
        if case .countdown(let remaining) = phase { countdownValue = remaining } else { countdownValue = nil }

        borderView.update(phase: phase)
        formatControl.isHidden = !isReady
        formatDivider.isHidden = !isReady
        micButton.isHidden = !(isReady && selectedFormat == .mp4)
        micButton.state = microphoneEnabled ? .on : .off
        startButton.isHidden = !(isReady || countdownValue != nil)
        restartButton.isHidden = !isRecording
        finishButton.isHidden = !isRecording
        cancelButton.isHidden = isFinishing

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
        statusDot.alphaValue = 1
        if isFinishing {
            statusSpinner.isHidden = false
            statusSpinner.startAnimation(nil)
        } else {
            statusSpinner.stopAnimation(nil)
            statusSpinner.isHidden = true
        }
        statusMicBadge.isHidden = !(isRecording && selectedFormat == .mp4 && microphoneEnabled)

        updateButtonLabels()
        updateButtonStyling()
        updateStatusText()
        positionOverlays()
    }

    private func updateButtonLabels() {
        formatControl.setAccessibilityLabel(L10n.text("screenRecording.exportFormat"))
        let micTitle = microphoneEnabled
            ? L10n.text("screenRecording.microphoneOn")
            : L10n.text("screenRecording.microphoneOff")
        micButton.image = Design.Icon.symbol(microphoneEnabled ? "mic.fill" : "mic.slash", description: micTitle)?
            .withSymbolConfiguration(.init(pointSize: Design.ScreenshotEditor.toolbarSymbolSize, weight: .regular))
        micButton.updateLocalizedLabel(micTitle)

        let startTitle: String
        if case .countdown = phase {
            startTitle = L10n.text("screenRecording.startNow")
        } else {
            startTitle = L10n.text("screenRecording.start")
        }
        startButton.updateLocalizedLabel(startTitle)
        restartButton.updateLocalizedLabel(L10n.text("screenRecording.restart"))
        finishButton.updateLocalizedLabel(L10n.text("screenRecording.finish"))
        cancelButton.updateLocalizedLabel(L10n.text("cancel"))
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
        micButton.state = microphoneEnabled ? .on : .off
    }

    private func updateStatusText() {
        switch phase {
        case .ready:
            let w = Int(captureRect.width.rounded())
            let h = Int(captureRect.height.rounded())
            statusLabel.stringValue = L10n.format("screenRecording.readySize", Int64(w), Int64(h))
        case .countdown(let remaining):
            statusLabel.stringValue = L10n.format("screenRecording.startingIn", Int64(remaining))
        case .recording:
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startedUptime)
            statusLabel.stringValue = ScreenRecordingFormatting.clockText(seconds: elapsed)
        case .finishing:
            statusLabel.stringValue = L10n.text("screenRecording.finishing")
        }
        resizeStatusPanel()
    }

    private func positionOverlays() {
        let gap = Design.Space.s
        let maxPrimaryWidth = visibleScreenFrame.width - gap * 2
        toolbar.fitVisibleContent(maximumPrimaryWidth: maxPrimaryWidth)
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

    private func startElapsedTimer() {
        stopElapsedTimer()
        pulseBright = true
        let timer = Timer(timeInterval: Design.ScreenRecording.statusDotPulseInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, case .recording = self.phase else { return }
                self.updateStatusText()
                if !Design.Motion.reduced {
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
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        statusDot.alphaValue = 1.0
    }

    private func cleanupMonitorsAndTimers() {
        stopElapsedTimer()
        countdownTask?.cancel()
        countdownTask = nil
        finishTask?.cancel()
        finishTask = nil
        if let globalEscapeMonitor { events.remove(globalEscapeMonitor) }
        if let localKeyMonitor { events.remove(localKeyMonitor) }
        globalEscapeMonitor = nil
        localKeyMonitor = nil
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
        let windows = [primary, toolbarPanel, statusPanel]
            + [toolbarPanel, statusPanel].flatMap { $0.childWindows ?? [] }
        return Set(windows.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
    }
}

/// Draws the differentiated recording selection overlay:
/// - Ready/Countdown: dimmed outside mask + red dashed border + L-shaped recording corners (plus centered countdown badge).
/// - Recording: unmasked outside + crisp red solid border sitting just outside the captured region.
private final class ScreenRecordingBorderView: NSView {
    private let rect: CGRect
    private var phase: ScreenRecordingPhase = .ready

    init(frame: CGRect, rect: CGRect) {
        self.rect = rect
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    func update(phase: ScreenRecordingPhase) {
        self.phase = phase
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let red = Design.ScreenRecording.accent
        switch phase {
        case .ready, .countdown:
            FrozenCaptureMask.drawOverlay(in: bounds, revealing: rect)
            red.setStroke()
            let dashed = NSBezierPath(rect: rect)
            dashed.lineWidth = Design.ScreenshotCapture.borderWidth
            let pattern = Design.ScreenRecording.selectionDashLengths
            dashed.setLineDash(pattern, count: pattern.count, phase: 0)
            dashed.stroke()

            let inside = min(Design.ScreenshotCapture.cornerInside, min(rect.width, rect.height) / 2)
            let outside = Design.ScreenshotCapture.cornerOutside
            let corners = NSBezierPath()
            for (x, y, sx, sy) in [
                (rect.minX, rect.minY, CGFloat(1), CGFloat(1)),
                (rect.maxX, rect.minY, CGFloat(-1), CGFloat(1)),
                (rect.minX, rect.maxY, CGFloat(1), CGFloat(-1)),
                (rect.maxX, rect.maxY, CGFloat(-1), CGFloat(-1))
            ] {
                corners.move(to: CGPoint(x: x + sx * inside, y: y - sy * outside))
                corners.line(to: CGPoint(x: x - sx * outside, y: y - sy * outside))
                corners.line(to: CGPoint(x: x - sx * outside, y: y + sy * inside))
            }
            corners.lineWidth = Design.ScreenshotCapture.cornerWidth
            corners.stroke()

            if case .countdown(let remaining) = phase {
                drawCountdownBadge(remaining)
            }
        case .recording, .finishing:
            // Keep the area outside the recording region unmasked so the user can operate freely without a dark veil.
            let half = Design.ScreenRecording.recordingBorderWidth / 2
            let outerRect = rect.insetBy(dx: -half, dy: -half)
            red.setStroke()
            let border = NSBezierPath(rect: outerRect)
            border.lineWidth = Design.ScreenRecording.recordingBorderWidth
            border.stroke()
        }
    }

    private func drawCountdownBadge(_ remaining: Int) {
        let size = Design.ScreenRecording.countdownBadgeSize
        let badgeRect = CGRect(
            x: rect.midX - size / 2,
            y: rect.midY - size / 2,
            width: size,
            height: size
        )
        Design.ScreenRecording.countdownBadgeFill.setFill()
        NSBezierPath(
            roundedRect: badgeRect,
            xRadius: Design.ScreenRecording.countdownBadgeRadius,
            yRadius: Design.ScreenRecording.countdownBadgeRadius
        ).fill()

        let text = "\(remaining)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Design.ScreenRecording.countdownFont,
            .foregroundColor: Design.ScreenRecording.countdownText
        ]
        let textSize = text.size(withAttributes: attributes)
        let origin = CGPoint(
            x: badgeRect.midX - textSize.width / 2,
            y: badgeRect.midY - textSize.height / 2
        )
        text.draw(at: origin, withAttributes: attributes)
    }
}

private final class ScreenRecordingIndicatorDot: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Design.ScreenRecording.accent.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
