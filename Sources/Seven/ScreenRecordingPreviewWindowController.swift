import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

/// Resizable native preview window with a distinct header bar, framed video stage, QuickTime-style trim console, and delivery bar.
@MainActor
final class ScreenRecordingPreviewWindowController: NSWindowController, NSWindowDelegate, ThemeApplying {
    let clip: ScreenRecordingClip
    private let preferences: ScreenRecordingPreferences
    private let onFinished: () -> Void

    private let format: ScreenRecordingExportFormat
    private var gifQuality: ScreenRecordingGIFQuality
    private var mp4Quality: ScreenRecordingMP4Quality
    private var trim: ScreenRecordingTrimRange
    private var currentTime: Double = 0
    private var isPlaying = false
    private var cleanedUp = false
    private var toolbarVariant: ThemeVariant?

    private let player: AVPlayer
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var localKeyMonitor: Any?

    private var exportCache: [ScreenRecordingExportRequest: ScreenRecordingExportArtifact] = [:]
    private var exportTask: Task<ScreenRecordingExportArtifact, Error>?
    private var thumbnailTask: Task<Void, Never>?
    private var deliveryTargets: [ScreenshotDeliveryTarget] = []
    private weak var deliveryCoordinator: ScreenshotDeliveryCoordinator?

    private let rootContainer = ScreenRecordingPreviewSurfaceView(role: .window)
    private let headerBar = ScreenRecordingPreviewSurfaceView(role: .chrome)
    private let headerDivider = ScreenRecordingPreviewHairlineView()
    private let videoStage: ScreenRecordingVideoStageView
    private let consoleDivider = ScreenRecordingPreviewHairlineView()
    private let bottomConsole = ScreenRecordingPreviewSurfaceView(role: .chrome)
    private let actionDivider = ScreenRecordingPreviewHairlineView()

    private let titleLabel = NSTextField(labelWithString: "")
    private let formatBadge = ScreenRecordingFormatBadgeView()
    private let sizeSpinner = NSProgressIndicator()
    private let fileStatsLabel = NSTextField(labelWithString: "")
    private let qualityPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    private let trimRangeLabel = NSTextField(labelWithString: "")
    private let playheadLabel = NSTextField(labelWithString: "")
    private let playButton = ScreenRecordingPlayPauseButton()
    private let trimBar = ScreenRecordingTrimBar()

    private let deliveryButtons = ScreenshotDeliveryButtons()
    private let shareButton = ScreenRecordingPreviewActionButton(symbol: "square.and.arrow.up", emphasis: .secondary)
    private let saveButton = ScreenRecordingPreviewActionButton(symbol: "square.and.arrow.down", emphasis: .secondary)
    private let copyButton = ScreenRecordingPreviewActionButton(symbol: "checkmark", emphasis: .primary)

    private var palette = ThemePalette.system

    init(
        clip: ScreenRecordingClip,
        preferences: ScreenRecordingPreferences = ScreenRecordingPreferences(),
        onFinished: @escaping () -> Void = {}
    ) {
        self.clip = clip
        self.preferences = preferences
        self.onFinished = onFinished

        self.format = clip.targetFormat
        self.gifQuality = preferences.gifQuality
        self.mp4Quality = preferences.mp4Quality
        self.trim = ScreenRecordingTrimRange.full(seconds: clip.seconds)

        let item = AVPlayerItem(url: clip.fileURL)
        self.player = AVPlayer(playerItem: item)
        self.videoStage = ScreenRecordingVideoStageView(player: player, pixelSize: clip.pixelSize)

        let frame = Self.initialWindowFrame(for: clip)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text("screenRecording.previewTitle")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentMinSize = NSSize(
            width: Design.ScreenRecording.previewMinimumWidth,
            height: Design.ScreenRecording.previewMinimumHeight
        )

        super.init(window: window)
        window.delegate = self

        setupUI(in: window)
        setupPlayback()
        ThemeManager.shared.register(self)
        refreshInterfaceLanguage()
        loadThumbnails()
        scheduleExport()
    }

    required init?(coder: NSCoder) { nil }

    func configureDelivery(_ targets: [ScreenshotDeliveryTarget], coordinator: ScreenshotDeliveryCoordinator) {
        deliveryTargets = targets
        deliveryCoordinator = coordinator
        deliveryButtons.setTargets(targets) { [weak self] target, button in
            self?.deliver(to: target, from: button)
        }
        deliveryButtons.isHidden = targets.isEmpty
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        installKeyMonitor()
        player.isMuted = format == .gif
        // Start paused on the first frame; the user plays explicitly via the play button, video click, or Space.
        isPlaying = false
        player.pause()
        seek(to: trim.start)
        playButton.setPlaying(false, animated: false)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        if let window {
            window.backgroundColor = palette.windowBackground
            if #available(macOS 26, *) {
                let usesThemeSurface = palette.usesThemedTitlebar
                let appearanceChanged = toolbarVariant != palette.variant
                toolbarVariant = palette.variant
                if usesThemeSurface, window.titlebarAppearsTransparent, appearanceChanged {
                    // Let AppKit refresh the native glass material after propagating the new appearance.
                    window.titlebarAppearsTransparent = false
                    let variant = palette.variant
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, self.toolbarVariant == variant, ThemeManager.shared.palette.usesThemedTitlebar else { return }
                        window?.titlebarAppearsTransparent = true
                    }
                } else {
                    window.titlebarAppearsTransparent = usesThemeSurface
                }
            } else {
                window.titlebarAppearsTransparent = true
            }
        }
        titleLabel.textColor = palette.ink
        fileStatsLabel.textColor = palette.inkSecondary
        trimRangeLabel.textColor = palette.inkSecondary
        playheadLabel.textColor = palette.inkSecondary
        formatBadge.applyTheme(palette)
        videoStage.applyTheme(palette)
        playButton.applyTheme(palette)
        trimBar.applyTheme(palette)
        shareButton.applyTheme(palette)
        saveButton.applyTheme(palette)
        copyButton.applyTheme(palette)
    }

    func refreshInterfaceLanguage() {
        let title = L10n.text("screenRecording.previewTitle")
        window?.title = title
        titleLabel.stringValue = title
        formatBadge.text = format.title
        qualityPopup.setAccessibilityLabel(
            format == .gif ? L10n.text("screenRecording.gifQuality") : L10n.text("screenRecording.mp4Quality")
        )
        shareButton.configure(title: L10n.text("share"), toolTip: L10n.text("share"))
        saveButton.configure(title: L10n.text("save"), toolTip: "\(L10n.text("save")) (⌘S)")
        copyButton.configure(title: L10n.text("copy"), toolTip: "\(L10n.text("copy")) (⌘C)")
        playButton.refreshAccessibility(isPlaying: isPlaying)
        deliveryButtons.refresh()
        rebuildQualityMenu()
        updateMetadataDisplay(artifact: exportCache[currentRequest], loading: exportTask != nil)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minimum = sender.frameRect(
            forContentRect: NSRect(
                origin: .zero,
                size: NSSize(
                    width: Design.ScreenRecording.previewMinimumWidth,
                    height: Design.ScreenRecording.previewMinimumHeight
                )
            )
        ).size
        return NSSize(width: max(frameSize.width, minimum.width), height: max(frameSize.height, minimum.height))
    }

    func windowWillClose(_ notification: Notification) {
        cleanup()
        onFinished()
    }

    // MARK: - Layout

    static func initialWindowFrame(for clip: ScreenRecordingClip) -> CGRect {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(clip.captureRect) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? clip.screenFrame
        let trimSectionHeight = Design.ScreenRecording.previewConsolePaddingV * 2
            + Design.ScreenRecording.trimMetaRowHeight
            + Design.Space.xs
            + Design.ScreenRecording.trimBarHeight
        let chromeHeight = Design.ScreenRecording.previewHeaderHeight
            + trimSectionHeight
            + Design.ScreenRecording.previewActionBarHeight
            + 3
        let stagePadding = Design.ScreenRecording.previewStageInset * 2
        let edgeInset = Design.ScreenRecording.previewEdgeInset

        let maxWidth = max(Design.ScreenRecording.previewMinimumWidth, visible.width - edgeInset * 2)
        let maxHeight = max(Design.ScreenRecording.previewMinimumHeight, visible.height - edgeInset * 2)
        let maxStageWidth = max(240, maxWidth - stagePadding)
        let maxStageHeight = max(Design.ScreenRecording.previewMinimumStageHeight, maxHeight - chromeHeight - stagePadding)

        let aspect = clip.pixelSize.height > 0 ? (clip.pixelSize.width / clip.pixelSize.height) : 16.0 / 9.0
        var videoWidth = max(clip.captureRect.width, Design.ScreenRecording.previewMinimumWidth - stagePadding)
        var videoHeight = videoWidth / max(0.25, aspect)

        if videoWidth > maxStageWidth {
            videoWidth = maxStageWidth
            videoHeight = videoWidth / max(0.25, aspect)
        }
        if videoHeight > maxStageHeight {
            videoHeight = maxStageHeight
            videoWidth = videoHeight * max(0.25, aspect)
        }

        let width = min(maxWidth, max(Design.ScreenRecording.previewMinimumWidth, videoWidth + stagePadding))
        let height = min(
            maxHeight,
            max(Design.ScreenRecording.previewMinimumHeight, max(videoHeight, Design.ScreenRecording.previewMinimumStageHeight) + stagePadding + chromeHeight)
        )

        let centeredX = clip.captureRect.midX - width / 2
        let centeredY = clip.captureRect.midY - height / 2
        let x = min(max(centeredX, visible.minX + edgeInset), visible.maxX - width - edgeInset)
        let y = min(max(centeredY, visible.minY + edgeInset), visible.maxY - height - edgeInset)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    private func setupUI(in window: NSWindow) {
        rootContainer.translatesAutoresizingMaskIntoConstraints = false

        setupHeaderBar()
        setupVideoStage()
        setupBottomConsole()

        for view in [headerBar, headerDivider, videoStage, consoleDivider, bottomConsole] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rootContainer.addSubview(view)
        }

        NSLayoutConstraint.activate([
            rootContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: Design.ScreenRecording.previewMinimumWidth),
            rootContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: Design.ScreenRecording.previewMinimumHeight),

            headerBar.topAnchor.constraint(equalTo: rootContainer.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewHeaderHeight),

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),

            videoStage.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            videoStage.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            videoStage.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            videoStage.heightAnchor.constraint(greaterThanOrEqualToConstant: Design.ScreenRecording.previewMinimumStageHeight),

            consoleDivider.topAnchor.constraint(equalTo: videoStage.bottomAnchor),
            consoleDivider.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            consoleDivider.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),

            bottomConsole.topAnchor.constraint(equalTo: consoleDivider.bottomAnchor),
            bottomConsole.leadingAnchor.constraint(equalTo: rootContainer.leadingAnchor),
            bottomConsole.trailingAnchor.constraint(equalTo: rootContainer.trailingAnchor),
            bottomConsole.bottomAnchor.constraint(equalTo: rootContainer.bottomAnchor)
        ])

        window.contentView = rootContainer
    }

    private func setupHeaderBar() {
        titleLabel.font = Design.ScreenRecording.previewTitleFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sizeSpinner.style = .spinning
        sizeSpinner.controlSize = .small
        sizeSpinner.isDisplayedWhenStopped = false
        sizeSpinner.widthAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true
        sizeSpinner.heightAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true

        fileStatsLabel.font = Design.ScreenRecording.metadataFont
        fileStatsLabel.alignment = .right
        fileStatsLabel.lineBreakMode = .byTruncatingTail
        fileStatsLabel.setContentHuggingPriority(.required, for: .horizontal)

        qualityPopup.controlSize = .small
        qualityPopup.target = self
        qualityPopup.action = #selector(qualityChanged)
        qualityPopup.setContentHuggingPriority(.required, for: .horizontal)

        let leftGroup = NSStackView(views: [titleLabel, formatBadge])
        leftGroup.orientation = .horizontal
        leftGroup.alignment = .centerY
        leftGroup.spacing = Design.Space.s
        leftGroup.translatesAutoresizingMaskIntoConstraints = false

        let rightGroup = NSStackView(views: [sizeSpinner, fileStatsLabel, qualityPopup])
        rightGroup.orientation = .horizontal
        rightGroup.alignment = .centerY
        rightGroup.spacing = Design.Space.s
        rightGroup.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(leftGroup)
        headerBar.addSubview(rightGroup)

        NSLayoutConstraint.activate([
            leftGroup.leadingAnchor.constraint(
                equalTo: headerBar.leadingAnchor,
                constant: Design.ScreenRecording.previewHeaderTrafficLightInset
            ),
            leftGroup.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            rightGroup.trailingAnchor.constraint(
                equalTo: headerBar.trailingAnchor,
                constant: -Design.ScreenRecording.previewConsolePaddingH
            ),
            rightGroup.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            leftGroup.trailingAnchor.constraint(lessThanOrEqualTo: rightGroup.leadingAnchor, constant: -Design.Space.m)
        ])
    }

    private func setupVideoStage() {
        videoStage.onTogglePlay = { [weak self] in self?.togglePlayPause() }
        videoStage.setContentHuggingPriority(.defaultLow, for: .vertical)
        videoStage.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    private func setupBottomConsole() {
        let padH = Design.ScreenRecording.previewConsolePaddingH
        let padV = Design.ScreenRecording.previewConsolePaddingV

        // Section 3A: Trimming & Playback.
        trimRangeLabel.font = Design.ScreenRecording.metadataFont
        trimRangeLabel.alignment = .left
        trimRangeLabel.lineBreakMode = .byTruncatingTail

        playheadLabel.font = Design.ScreenRecording.metadataFont
        playheadLabel.alignment = .right
        playheadLabel.lineBreakMode = .byTruncatingTail

        let metaSpacer = NSView()
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let trimMetaRow = NSStackView(views: [trimRangeLabel, metaSpacer, playheadLabel])
        trimMetaRow.orientation = .horizontal
        trimMetaRow.alignment = .centerY
        trimMetaRow.spacing = Design.Space.s
        trimMetaRow.translatesAutoresizingMaskIntoConstraints = false

        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.onToggle = { [weak self] in self?.togglePlayPause() }
        NSLayoutConstraint.activate([
            playButton.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.trimPlayButtonSize),
            playButton.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimPlayButtonSize)
        ])

        trimBar.translatesAutoresizingMaskIntoConstraints = false
        trimBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        trimBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trimBar.trim = trim
        trimBar.onTrimChanged = { [weak self] updated, dragging, seekTarget in
            self?.handleTrimChange(updated, dragging: dragging, seekTarget: seekTarget)
        }
        trimBar.onScrub = { [weak self] seconds in
            self?.seek(to: seconds)
        }

        let trimRow = NSStackView(views: [playButton, trimBar])
        trimRow.orientation = .horizontal
        trimRow.alignment = .centerY
        trimRow.spacing = Design.Space.m
        trimRow.translatesAutoresizingMaskIntoConstraints = false

        // Section 3B: Delivery & Export Actions.
        deliveryButtons.isHidden = true
        shareButton.onPress = { [weak self] in self?.shareClicked() }
        saveButton.onPress = { [weak self] in self?.saveClicked() }
        copyButton.onPress = { [weak self] in self?.copyClicked() }

        let actionSpacer = NSView()
        actionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let actionsStack = NSStackView(views: [deliveryButtons, actionSpacer, shareButton, saveButton, copyButton])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = Design.ScreenRecording.previewActionButtonSpacing
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        actionDivider.translatesAutoresizingMaskIntoConstraints = false

        for subview in [trimMetaRow, trimRow, actionDivider, actionsStack] {
            bottomConsole.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            trimMetaRow.topAnchor.constraint(equalTo: bottomConsole.topAnchor, constant: padV),
            trimMetaRow.leadingAnchor.constraint(equalTo: bottomConsole.leadingAnchor, constant: padH),
            trimMetaRow.trailingAnchor.constraint(equalTo: bottomConsole.trailingAnchor, constant: -padH),
            trimMetaRow.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimMetaRowHeight),

            trimRow.topAnchor.constraint(equalTo: trimMetaRow.bottomAnchor, constant: Design.Space.xs),
            trimRow.leadingAnchor.constraint(equalTo: bottomConsole.leadingAnchor, constant: padH),
            trimRow.trailingAnchor.constraint(equalTo: bottomConsole.trailingAnchor, constant: -padH),
            trimBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimBarHeight),

            actionDivider.topAnchor.constraint(equalTo: trimRow.bottomAnchor, constant: padV),
            actionDivider.leadingAnchor.constraint(equalTo: bottomConsole.leadingAnchor, constant: padH),
            actionDivider.trailingAnchor.constraint(equalTo: bottomConsole.trailingAnchor, constant: -padH),

            actionsStack.topAnchor.constraint(equalTo: actionDivider.bottomAnchor),
            actionsStack.leadingAnchor.constraint(equalTo: bottomConsole.leadingAnchor, constant: padH),
            actionsStack.trailingAnchor.constraint(equalTo: bottomConsole.trailingAnchor, constant: -padH),
            actionsStack.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewActionBarHeight),
            actionsStack.bottomAnchor.constraint(equalTo: bottomConsole.bottomAnchor)
        ])
    }

    private func rebuildQualityMenu() {
        qualityPopup.removeAllItems()
        switch format {
        case .gif:
            for tier in ScreenRecordingGIFQuality.allCases {
                qualityPopup.addItem(withTitle: tier.title)
                qualityPopup.lastItem?.representedObject = tier.rawValue
            }
            if let index = ScreenRecordingGIFQuality.allCases.firstIndex(of: gifQuality) {
                qualityPopup.selectItem(at: index)
            }
        case .mp4:
            for tier in ScreenRecordingMP4Quality.allCases {
                qualityPopup.addItem(withTitle: tier.title)
                qualityPopup.lastItem?.representedObject = tier.rawValue
            }
            if let index = ScreenRecordingMP4Quality.allCases.firstIndex(of: mp4Quality) {
                qualityPopup.selectItem(at: index)
            }
        }
    }

    // MARK: - Playback & Trimming

    private func setupPlayback() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                guard seconds.isFinite else { return }
                self.currentTime = seconds
                self.trimBar.playheadSeconds = seconds
                self.playheadLabel.stringValue = ScreenRecordingFormatting.preciseClockText(seconds: seconds)
                if self.isPlaying && seconds >= self.trim.end - 0.02 {
                    self.stopAtTrimEnd()
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.stopAtTrimEnd()
            }
        }
    }

    private func stopAtTrimEnd() {
        player.pause()
        isPlaying = false
        playButton.setPlaying(false, animated: true)
        seek(to: trim.start)
    }

    private func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
            playButton.setPlaying(false, animated: true)
        } else {
            if currentTime < trim.start || currentTime >= trim.end - 0.03 {
                seek(to: trim.start)
            }
            player.play()
            isPlaying = true
            playButton.setPlaying(true, animated: true)
        }
    }

    private func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), clip.seconds)
        currentTime = clamped
        trimBar.playheadSeconds = clamped
        playheadLabel.stringValue = ScreenRecordingFormatting.preciseClockText(seconds: clamped)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func handleTrimChange(_ updated: ScreenRecordingTrimRange, dragging: Bool, seekTarget: Double) {
        trim = updated
        trimBar.trim = updated
        if dragging {
            if isPlaying {
                player.pause()
                isPlaying = false
                playButton.setPlaying(false, animated: true)
            }
            seek(to: seekTarget)
            updateMetadataDisplay(artifact: exportCache[currentRequest], loading: false)
        } else {
            if currentTime < trim.start || currentTime > trim.end {
                seek(to: trim.start)
            }
            scheduleExport()
        }
    }

    private func loadThumbnails() {
        thumbnailTask?.cancel()
        let url = clip.fileURL
        let seconds = clip.seconds
        let estimatedWidth = window?.frame.width ?? Design.ScreenRecording.previewMinimumWidth
        let count = max(10, min(18, Int((estimatedWidth / 44).rounded())))
        thumbnailTask = Task { @MainActor [weak self] in
            let images = await ScreenRecordingExporter.generateTimelineThumbnails(
                from: url, totalSeconds: seconds, count: count, maxHeight: Design.ScreenRecording.trimTrackHeight * 2
            )
            guard let self, !Task.isCancelled, !self.cleanedUp else { return }
            self.trimBar.thumbnails = images
        }
    }

    // MARK: - Export & Caching

    private var currentRequest: ScreenRecordingExportRequest {
        ScreenRecordingExportRequest(format: format, trim: trim, gifQuality: gifQuality, mp4Quality: mp4Quality)
    }

    private func scheduleExport() {
        let request = currentRequest
        if let cached = exportCache[request] {
            exportTask?.cancel()
            exportTask = nil
            updateMetadataDisplay(artifact: cached, loading: false)
            return
        }
        exportTask?.cancel()
        updateMetadataDisplay(artifact: nil, loading: true)
        let clip = self.clip
        let task = Task<ScreenRecordingExportArtifact, Error> {
            try await ScreenRecordingExporter.export(clip: clip, request: request)
        }
        exportTask = task
        Task { @MainActor [weak self] in
            do {
                let artifact = try await task.value
                guard let self, !self.cleanedUp else { return }
                self.exportCache[request] = artifact
                if self.currentRequest == request {
                    self.exportTask = nil
                    self.updateMetadataDisplay(artifact: artifact, loading: false)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !self.cleanedUp, self.currentRequest == request else { return }
                self.exportTask = nil
                self.updateMetadataDisplay(artifact: nil, loading: false)
            }
        }
    }

    private func resolveCurrentArtifact() async throws -> ScreenRecordingExportArtifact {
        let request = currentRequest
        if let cached = exportCache[request] {
            return cached
        }
        if let existing = exportTask {
            do {
                let artifact = try await existing.value
                if artifact.request == request {
                    exportCache[request] = artifact
                    return artifact
                }
            } catch is CancellationError {
                // Fall through and run a fresh export for the active request.
            }
        }
        updateMetadataDisplay(artifact: nil, loading: true)
        let artifact = try await ScreenRecordingExporter.export(clip: clip, request: request)
        exportCache[request] = artifact
        updateMetadataDisplay(artifact: artifact, loading: false)
        return artifact
    }

    private func updateMetadataDisplay(artifact: ScreenRecordingExportArtifact?, loading: Bool) {
        let startText = ScreenRecordingFormatting.preciseClockText(seconds: trim.start)
        let endText = ScreenRecordingFormatting.preciseClockText(seconds: trim.end)
        trimRangeLabel.stringValue = "\(startText) – \(endText)"
        playheadLabel.stringValue = ScreenRecordingFormatting.preciseClockText(seconds: currentTime)
        let durationText = ScreenRecordingFormatting.preciseClockText(seconds: trim.length)
        if loading {
            sizeSpinner.isHidden = false
            sizeSpinner.startAnimation(nil)
            fileStatsLabel.stringValue = durationText
        } else {
            sizeSpinner.stopAnimation(nil)
            sizeSpinner.isHidden = true
            if let artifact {
                let sizeText = ScreenRecordingFormatting.byteSizeText(artifact.byteSize)
                fileStatsLabel.stringValue = "\(durationText) · \(sizeText)"
            } else {
                fileStatsLabel.stringValue = durationText
            }
        }
    }

    // MARK: - Actions

    @objc private func qualityChanged() {
        let index = qualityPopup.indexOfSelectedItem
        switch format {
        case .gif:
            guard ScreenRecordingGIFQuality.allCases.indices.contains(index) else { return }
            let next = ScreenRecordingGIFQuality.allCases[index]
            guard next != gifQuality else { return }
            gifQuality = next
            preferences.gifQuality = next
            scheduleExport()
        case .mp4:
            guard ScreenRecordingMP4Quality.allCases.indices.contains(index) else { return }
            let next = ScreenRecordingMP4Quality.allCases[index]
            guard next != mp4Quality else { return }
            mp4Quality = next
            preferences.mp4Quality = next
            scheduleExport()
        }
    }

    private func shareClicked() {
        if isPlaying {
            player.pause()
            isPlaying = false
            playButton.setPlaying(false, animated: true)
        }
        setControlsEnabled(false)
        Task { @MainActor [weak self] in
            guard let self, !self.cleanedUp else { return }
            do {
                let artifact = try await self.resolveCurrentArtifact()
                guard !self.cleanedUp else { return }
                let session = try ScreenRecordingShareSession(
                    artifact: artifact,
                    onChosen: { [weak self] in
                        guard let self, !self.cleanedUp else { return }
                        ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                        self.close()
                    },
                    onDismissed: { [weak self] in
                        guard let self, !self.cleanedUp else { return }
                        self.setControlsEnabled(true)
                    }
                )
                session.show(relativeTo: self.shareButton)
            } catch is CancellationError {
                self.setControlsEnabled(true)
            } catch {
                self.setControlsEnabled(true)
                self.showError(error)
            }
        }
    }

    private func copyClicked() {
        setControlsEnabled(false)
        Task { @MainActor [weak self] in
            guard let self, !self.cleanedUp else { return }
            do {
                let artifact = try await self.resolveCurrentArtifact()
                _ = try ScreenRecordingDelivery.copyToPasteboard(artifact: artifact)
                ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                self.close()
            } catch is CancellationError {
                self.setControlsEnabled(true)
            } catch {
                self.setControlsEnabled(true)
                self.showError(error)
            }
        }
    }

    private func saveClicked() {
        if isPlaying {
            player.pause()
            isPlaying = false
            playButton.setPlaying(false, animated: true)
        }
        setControlsEnabled(false)
        Task { @MainActor [weak self] in
            guard let self, !self.cleanedUp else { return }
            do {
                let artifact = try await self.resolveCurrentArtifact()
                guard !self.cleanedUp else { return }
                ScreenRecordingDelivery.save(artifact: artifact, presentingWindow: self.window) { [weak self] result in
                    guard let self, !self.cleanedUp else { return }
                    switch result {
                    case .success(let savedURL):
                        if savedURL != nil {
                            ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                            self.close()
                        } else {
                            self.setControlsEnabled(true)
                        }
                    case .failure(let error):
                        self.setControlsEnabled(true)
                        self.showError(error)
                    }
                }
            } catch is CancellationError {
                self.setControlsEnabled(true)
            } catch {
                self.setControlsEnabled(true)
                self.showError(error)
            }
        }
    }

    private func deliver(to target: ScreenshotDeliveryTarget, from button: NSView) {
        guard let coordinator = deliveryCoordinator else { return }
        let request = coordinator.begin(target, from: button)
        setControlsEnabled(false)
        Task { @MainActor [weak self] in
            guard let self, !self.cleanedUp else {
                request.cancel()
                return
            }
            do {
                let artifact = try await self.resolveCurrentArtifact()
                let copied = try ScreenRecordingDelivery.copyToPasteboard(artifact: artifact)
                _ = copied.staged
                ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                let previewWindow = self.window
                self.close()
                request.copied(clipboardLease: copied.lease, editorWindow: previewWindow)
            } catch {
                request.cancel()
                self.setControlsEnabled(true)
                if !(error is CancellationError) {
                    self.showError(error)
                }
            }
        }
    }

    private func setControlsEnabled(_ enabled: Bool) {
        playButton.isEnabled = enabled
        qualityPopup.isEnabled = enabled
        shareButton.isEnabled = enabled
        saveButton.isEnabled = enabled
        copyButton.isEnabled = enabled
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.text("screenRecording.title")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.text("ok"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            AppAlert.runModal(alert)
        }
    }

    // MARK: - Keyboard & Cleanup

    private func installKeyMonitor() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, !self.cleanedUp else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags.isEmpty {
                switch event.keyCode {
                case 53: // Esc is intentionally ignored so an accidental press never discards a finished recording.
                    return nil
                case 49: // Space
                    self.togglePlayPause()
                    return nil
                case 36: // Return
                    self.copyClicked()
                    return nil
                default:
                    break
                }
            } else if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
                if key == "c" { self.copyClicked(); return nil }
                if key == "s" { self.saveClicked(); return nil }
                if key == "w" { self.close(); return nil }
            }
            return event
        }
    }

    private func cleanup() {
        guard !cleanedUp else { return }
        cleanedUp = true
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        exportTask?.cancel()
        exportTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        player.replaceCurrentItem(with: nil)
        // Staged clipboard/share exports live in separate 24-hour directories, so removing the session workspace is safe.
        try? FileManager.default.removeItem(at: clip.workspaceDirectory)
    }
}

/// Themed solid surface distinguishing preview chrome zones (header and bottom console) from the video stage.
@MainActor
private final class ScreenRecordingPreviewSurfaceView: ThemedDrawingView {
    enum Role {
        case window
        case chrome
    }

    private let role: Role

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let color = role == .chrome ? theme.surfaceRaised : theme.windowBackground
        color.setFill()
        dirtyRect.fill()
    }
}

/// Crisp 1px horizontal divider separating the preview header, video stage, trim editor, and action bar.
@MainActor
private final class ScreenRecordingPreviewHairlineView: ThemedDrawingView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let thickness = 1 / (window?.backingScaleFactor ?? 1)
        theme.separator.setFill()
        NSRect(x: 0, y: (bounds.height - thickness) / 2, width: bounds.width, height: thickness).fill()
    }
}

/// Read-only format pill displayed beside the preview title to show the locked recording format (MP4 or GIF).
@MainActor
private final class ScreenRecordingFormatBadgeView: ThemedDrawingView {
    private let label = NSTextField(labelWithString: "")

    var text = "" {
        didSet {
            label.stringValue = text
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = Design.ScreenRecording.previewBadgeFont
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        let padH = Design.ScreenRecording.previewBadgePaddingH
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewBadgeHeight),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padH),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padH),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        label.textColor = palette.inkSecondary
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenRecording.previewBadgeRadius
        theme.blockFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// Labeled button for preview delivery actions, highlighting the primary export action with the theme accent.
@MainActor
private final class ScreenRecordingPreviewActionButton: NSControl, ThemeApplying {
    enum Emphasis {
        case primary
        case secondary
    }

    var onPress: (() -> Void)?

    private let symbolName: String
    private let emphasis: Emphasis
    private var titleText = ""
    private var palette = ThemePalette.system
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var hoverTrackingArea: NSTrackingArea?

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    init(symbol: String, emphasis: Emphasis) {
        self.symbolName = symbol
        self.emphasis = emphasis
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewActionButtonHeight).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }

    func configure(title: String, toolTip: String) {
        self.titleText = title
        self.toolTip = toolTip
        setAccessibilityLabel(title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let font = Design.ScreenRecording.previewActionButtonFont
        let textWidth = (titleText as NSString).size(withAttributes: [.font: font]).width
        let iconWidth = Design.ScreenRecording.previewActionSymbolSize + 2
        let gap: CGFloat = titleText.isEmpty ? 0 : 6
        let width = ceil(Design.ScreenRecording.previewActionButtonPaddingH * 2 + iconWidth + gap + textWidth)
        return NSSize(width: width, height: Design.ScreenRecording.previewActionButtonHeight)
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

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if isEnabled && inside {
            onPress?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenRecording.previewActionButtonRadius
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let alphaScale: CGFloat = isEnabled ? 1.0 : 0.45

        let fillColor: NSColor
        let foregroundColor: NSColor
        switch emphasis {
        case .primary:
            let base = palette.accent
            fillColor = pressed ? base.withAlphaComponent(0.80 * alphaScale)
                : hovering ? base.withAlphaComponent(0.92 * alphaScale) : base.withAlphaComponent(alphaScale)
            foregroundColor = palette.onAccent.withAlphaComponent(alphaScale)
        case .secondary:
            let isDark = palette.variant == .dark
            let base: NSColor
            if pressed {
                base = isDark
                    ? Design.ScreenRecording.previewSecondaryButtonDarkPress
                    : Design.ScreenRecording.previewSecondaryButtonLightPress
            } else if hovering {
                base = isDark
                    ? Design.ScreenRecording.previewSecondaryButtonDarkHover
                    : Design.ScreenRecording.previewSecondaryButtonLightHover
            } else {
                base = isDark
                    ? Design.ScreenRecording.previewSecondaryButtonDarkFill
                    : Design.ScreenRecording.previewSecondaryButtonLightFill
            }
            fillColor = base.withAlphaComponent(base.alphaComponent * alphaScale)
            foregroundColor = palette.ink.withAlphaComponent(alphaScale)
        }

        fillColor.setFill()
        path.fill()

        if emphasis == .secondary {
            let strokeWidth = 1 / (window?.backingScaleFactor ?? 1)
            let outline = NSBezierPath(
                roundedRect: bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2),
                xRadius: max(0, radius - strokeWidth / 2),
                yRadius: max(0, radius - strokeWidth / 2)
            )
            palette.swatch.border.withAlphaComponent(0.38 * alphaScale).setStroke()
            outline.lineWidth = strokeWidth
            outline.stroke()
        }

        let font = Design.ScreenRecording.previewActionButtonFont
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: foregroundColor
        ]
        let text = titleText as NSString
        let textSize = text.size(withAttributes: attrs)
        let symbolConfig = NSImage.SymbolConfiguration(
            pointSize: Design.ScreenRecording.previewActionSymbolSize,
            weight: .medium
        )
        let symbolImage = Design.Icon.symbol(symbolName, description: titleText)?.withSymbolConfiguration(symbolConfig)
        let symbolSize = symbolImage?.size ?? .zero
        let gap: CGFloat = (!titleText.isEmpty && symbolImage != nil) ? 6 : 0
        let totalWidth = symbolSize.width + gap + textSize.width
        let startX = (bounds.width - totalWidth) / 2

        if let symbolImage {
            let tinted = NSImage(size: symbolSize, flipped: false) { rect in
                symbolImage.draw(in: rect)
                foregroundColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let iconRect = NSRect(
                x: startX,
                y: (bounds.height - symbolSize.height) / 2,
                width: symbolSize.width,
                height: symbolSize.height
            )
            tinted.draw(in: iconRect)
        }

        if !titleText.isEmpty {
            text.draw(
                at: CGPoint(x: startX + symbolSize.width + gap, y: (bounds.height - textSize.height) / 2),
                withAttributes: attrs
            )
        }
    }
}

/// Play/pause control with a subtle rounded backing and macOS 14+ SF Symbol `.replace` morph transitions.
@MainActor
private final class ScreenRecordingPlayPauseButton: NSControl, ThemeApplying {
    var onToggle: (() -> Void)?

    private let iconView = NSImageView()
    private var palette = ThemePalette.system
    private var hoverTrackingArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }
    private var currentPlaying = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleNone
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityRole(.button)
        setPlaying(false, animated: false)
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        iconView.contentTintColor = palette.ink
        needsDisplay = true
    }

    func setPlaying(_ playing: Bool, animated: Bool) {
        let changed = playing != currentPlaying
        currentPlaying = playing
        let symbolName = playing ? "pause.fill" : "play.fill"
        let label = playing ? L10n.text("screenRecording.pause") : L10n.text("screenRecording.play")
        let config = NSImage.SymbolConfiguration(pointSize: Design.ScreenRecording.trimPlaySymbolSize, weight: .semibold)
        let image = Design.Icon.symbol(symbolName, description: label)?.withSymbolConfiguration(config)
        if let image {
            if animated && changed && !Design.Motion.reduced {
                iconView.setSymbolImage(image, contentTransition: .replace)
            } else {
                iconView.image = image
            }
        }
        iconView.contentTintColor = palette.ink
        refreshAccessibility(isPlaying: playing)
    }

    func refreshAccessibility(isPlaying: Bool) {
        let label = isPlaying ? L10n.text("screenRecording.pause") : L10n.text("screenRecording.play")
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false; isPressed = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if isEnabled && inside {
            onToggle?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled else { return }
        let baseFill = palette.variant == .dark
            ? Design.ScreenRecording.previewPlayButtonDarkFill
            : Design.ScreenRecording.previewPlayButtonLightFill
        let fill: NSColor = isPressed ? palette.toolbarPressedFill : (isHovering ? palette.toolbarHoverFill : baseFill)
        fill.setFill()
        NSBezierPath(
            roundedRect: bounds,
            xRadius: Design.ScreenRecording.previewActionButtonRadius,
            yRadius: Design.ScreenRecording.previewActionButtonRadius
        ).fill()
    }
}

/// Recessed stage framing the aspect-fitted video viewport with crisp edges and soft elevation shadow.
/// Single click on the video toggles playback; dragging anywhere on the stage moves the preview window.
@MainActor
private final class ScreenRecordingVideoStageView: NSView, ThemeApplying {
    private let pixelSize: CGSize
    private let stageBackgroundLayer = CALayer()
    private let videoShadowLayer = CALayer()
    private let videoFrameLayer = CALayer()
    private let playerLayer: AVPlayerLayer
    private let videoBorderLayer = CAShapeLayer()

    private var palette = ThemePalette.system
    private var videoRect: CGRect = .zero
    private var mouseDownPoint: CGPoint?
    private var mouseDownEvent: NSEvent?

    var onTogglePlay: (() -> Void)?

    init(player: AVPlayer, pixelSize: CGSize) {
        self.pixelSize = pixelSize
        self.playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true

        guard let rootLayer = layer else { return }
        rootLayer.addSublayer(stageBackgroundLayer)

        videoShadowLayer.shadowColor = Design.ScreenRecording.previewVideoShadowColor.cgColor
        videoShadowLayer.shadowOpacity = 0.20
        videoShadowLayer.shadowRadius = 12
        videoShadowLayer.shadowOffset = CGSize(width: 0, height: -4)
        rootLayer.addSublayer(videoShadowLayer)

        videoFrameLayer.cornerRadius = Design.ScreenRecording.previewVideoCornerRadius
        videoFrameLayer.masksToBounds = true
        playerLayer.videoGravity = .resizeAspectFill
        videoFrameLayer.addSublayer(playerLayer)
        rootLayer.addSublayer(videoFrameLayer)

        videoBorderLayer.fillColor = nil
        rootLayer.addSublayer(videoBorderLayer)

        updateStageColors()
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        updateStageColors()
    }

    private func updateStageColors() {
        let isDark = palette.variant == .dark
        let stageFill = isDark
            ? Design.ScreenRecording.previewStageDarkFill
            : Design.ScreenRecording.previewStageLightFill
        let borderColor = isDark
            ? Design.ScreenRecording.previewVideoBorderDark
            : Design.ScreenRecording.previewVideoBorderLight

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stageBackgroundLayer.backgroundColor = stageFill.cgColor
        videoShadowLayer.shadowOpacity = isDark ? 0.42 : 0.18
        videoBorderLayer.strokeColor = borderColor.cgColor
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let inset = Design.ScreenRecording.previewStageInset
        let available = bounds.insetBy(dx: inset, dy: inset)
        let aspect = pixelSize.height > 0 ? (pixelSize.width / pixelSize.height) : 16.0 / 9.0
        let fitted = Self.aspectFitRect(aspect: max(0.1, aspect), inside: available)
        videoRect = fitted

        let scale = window?.backingScaleFactor ?? 2
        let strokeWidth = 1 / scale
        let radius = Design.ScreenRecording.previewVideoCornerRadius

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stageBackgroundLayer.frame = bounds
        videoShadowLayer.frame = fitted
        videoShadowLayer.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: fitted.size),
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        videoFrameLayer.frame = fitted
        playerLayer.frame = videoFrameLayer.bounds
        videoBorderLayer.frame = fitted
        videoBorderLayer.lineWidth = strokeWidth
        videoBorderLayer.path = CGPath(
            roundedRect: CGRect(origin: .zero, size: fitted.size).insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2),
            cornerWidth: max(0, radius - strokeWidth / 2),
            cornerHeight: max(0, radius - strokeWidth / 2),
            transform: nil
        )
        CATransaction.commit()
    }

    private static func aspectFitRect(aspect: CGFloat, inside bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let containerAspect = bounds.width / bounds.height
        let width: CGFloat
        let height: CGFloat
        if containerAspect > aspect {
            height = bounds.height
            width = height * aspect
        } else {
            width = bounds.width
            height = width / aspect
        }
        return CGRect(
            x: (bounds.midX - width / 2).rounded(),
            y: (bounds.midY - height / 2).rounded(),
            width: max(1, width.rounded()),
            height: max(1, height.rounded())
        )
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) > 4 else { return }
        let dragEvent = mouseDownEvent ?? event
        mouseDownPoint = nil
        mouseDownEvent = nil
        window?.performDrag(with: dragEvent)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownPoint != nil else { return }
        let upPoint = convert(event.locationInWindow, from: nil)
        mouseDownPoint = nil
        mouseDownEvent = nil
        if videoRect.contains(upPoint) {
            onTogglePlay?()
        }
    }
}

/// QuickTime Player-style filmstrip timeline with aspect-filled frames, yellow trim handles, and a thin red playhead.
@MainActor
private final class ScreenRecordingTrimBar: NSView {
    private enum DragTarget { case startHandle, endHandle, scrub }

    var trim = ScreenRecordingTrimRange.full(seconds: 1) {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var playheadSeconds: Double = 0 { didSet { needsDisplay = true } }
    var thumbnails: [CGImage] = [] { didSet { needsDisplay = true } }

    var onTrimChanged: ((ScreenRecordingTrimRange, Bool, Double) -> Void)?
    var onScrub: ((Double) -> Void)?

    private var palette = ThemePalette.system
    private var dragTarget: DragTarget?

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    private var trackRect: CGRect {
        let height = min(Design.ScreenRecording.trimTrackHeight, bounds.height)
        let y = (bounds.height - height) / 2
        return CGRect(x: 0, y: y, width: bounds.width, height: height)
    }

    private var innerTrackRect: CGRect {
        let handle = Design.ScreenRecording.trimHandleWidth
        return trackRect.insetBy(dx: handle, dy: 0)
    }

    private func xPosition(for seconds: Double) -> CGFloat {
        let inner = innerTrackRect
        guard trim.totalSeconds > 0, inner.width > 0 else { return inner.minX }
        let ratio = min(max(0, seconds / trim.totalSeconds), 1)
        return inner.minX + inner.width * CGFloat(ratio)
    }

    private func seconds(at x: CGFloat) -> Double {
        let inner = innerTrackRect
        guard trim.totalSeconds > 0, inner.width > 0 else { return 0 }
        let ratio = min(max(0, (x - inner.minX) / inner.width), 1)
        return Double(ratio) * trim.totalSeconds
    }

    private var leftHandleRect: CGRect {
        let track = trackRect
        let handleW = Design.ScreenRecording.trimHandleWidth
        return CGRect(x: xPosition(for: trim.start) - handleW, y: track.minY, width: handleW, height: track.height)
    }

    private var rightHandleRect: CGRect {
        let track = trackRect
        let handleW = Design.ScreenRecording.trimHandleWidth
        return CGRect(x: xPosition(for: trim.end), y: track.minY, width: handleW, height: track.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(leftHandleRect.insetBy(dx: -4, dy: 0), cursor: .resizeLeftRight)
        addCursorRect(rightHandleRect.insetBy(dx: -4, dy: 0), cursor: .resizeLeftRight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = trackRect
        let handleW = Design.ScreenRecording.trimHandleWidth
        guard track.width > handleW * 2 else { return }

        let radius = Design.ScreenRecording.trimCornerRadius
        let clipPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        Design.ScreenRecording.trimTrackBackground.setFill()
        track.fill()

        // Draw aspect-filled filmstrip frames so thumbnails stay crisp and undistorted.
        if !thumbnails.isEmpty, let ctx = NSGraphicsContext.current?.cgContext {
            let tileWidth = track.width / CGFloat(thumbnails.count)
            for (index, image) in thumbnails.enumerated() {
                let tileRect = CGRect(
                    x: track.minX + CGFloat(index) * tileWidth,
                    y: track.minY,
                    width: ceil(tileWidth) + 0.5,
                    height: track.height
                )
                drawAspectFill(image, in: tileRect, context: ctx)
            }
        }

        let startX = xPosition(for: trim.start)
        let endX = xPosition(for: trim.end)

        // Dim excluded head and tail regions outside the yellow trim frame.
        Design.ScreenRecording.trimDimFill.setFill()
        if startX > track.minX {
            CGRect(x: track.minX, y: track.minY, width: startX - track.minX, height: track.height).fill()
        }
        if endX < track.maxX {
            CGRect(x: endX, y: track.minY, width: track.maxX - endX, height: track.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Classic QuickTime yellow frame: rounded outer handles + top/bottom horizontal rails.
        let leftHandle = leftHandleRect
        let rightHandle = rightHandleRect
        let frameRect = CGRect(
            x: leftHandle.minX,
            y: track.minY,
            width: rightHandle.maxX - leftHandle.minX,
            height: track.height
        )
        let innerCutout = CGRect(
            x: startX,
            y: track.minY + Design.ScreenRecording.trimBorderWidth,
            width: max(0, endX - startX),
            height: max(0, track.height - Design.ScreenRecording.trimBorderWidth * 2)
        )
        let framePath = NSBezierPath(roundedRect: frameRect, xRadius: radius, yRadius: radius)
        framePath.appendRect(innerCutout)
        framePath.windingRule = .evenOdd
        Design.ScreenRecording.trimFrame.setFill()
        framePath.fill()

        let outlinePath = NSBezierPath(roundedRect: frameRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        outlinePath.lineWidth = 1
        Design.ScreenRecording.trimFrameStroke.setStroke()
        outlinePath.stroke()

        // QuickTime-style twin thin vertical grip lines inside each yellow handle.
        Design.ScreenRecording.trimHandleGrip.setFill()
        for handle in [leftHandle, rightHandle] {
            let lineHeight: CGFloat = 14
            let y = handle.midY - lineHeight / 2
            CGRect(x: handle.midX - 2, y: y, width: 1, height: lineHeight).fill()
            CGRect(x: handle.midX + 1, y: y, width: 1, height: lineHeight).fill()
        }

        // Thin vertical red playhead inside the filmstrip rails, matching QuickTime Player.
        let playX = min(max(xPosition(for: playheadSeconds), startX), endX)
        let lineW = Design.ScreenRecording.trimPlayheadWidth
        let playhead = CGRect(
            x: playX - lineW / 2,
            y: innerCutout.minY,
            width: lineW,
            height: innerCutout.height
        )
        Design.ScreenRecording.trimPlayheadFill.setFill()
        playhead.fill()
    }

    private func drawAspectFill(_ image: CGImage, in targetRect: CGRect, context: CGContext) {
        let imageW = CGFloat(image.width)
        let imageH = CGFloat(image.height)
        guard imageW > 0, imageH > 0, targetRect.width > 0, targetRect.height > 0 else { return }

        let scale = max(targetRect.width / imageW, targetRect.height / imageH)
        let drawW = imageW * scale
        let drawH = imageH * scale
        let drawRect = CGRect(
            x: targetRect.midX - drawW / 2,
            y: targetRect.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
        context.saveGState()
        context.clip(to: targetRect)
        context.interpolationQuality = .medium
        context.draw(image, in: drawRect)
        context.restoreGState()
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let leftZone = leftHandleRect.insetBy(dx: -5, dy: 0)
        let rightZone = rightHandleRect.insetBy(dx: -5, dy: 0)

        if leftZone.contains(point) {
            dragTarget = .startHandle
            updateDrag(at: point.x, dragging: true)
        } else if rightZone.contains(point) {
            dragTarget = .endHandle
            updateDrag(at: point.x, dragging: true)
        } else {
            dragTarget = .scrub
            let clamped = min(max(seconds(at: point.x), trim.start), trim.end)
            onScrub?(clamped)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateDrag(at: point.x, dragging: true)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateDrag(at: point.x, dragging: false)
        dragTarget = nil
    }

    private func updateDrag(at x: CGFloat, dragging: Bool) {
        guard let dragTarget else { return }
        let candidate = seconds(at: x)
        switch dragTarget {
        case .startHandle:
            let updated = trim.updatingStart(candidate)
            onTrimChanged?(updated, dragging, updated.start)
        case .endHandle:
            let updated = trim.updatingEnd(candidate)
            onTrimChanged?(updated, dragging, updated.end)
        case .scrub:
            let clamped = min(max(candidate, trim.start), trim.end)
            onScrub?(clamped)
        }
    }
}
