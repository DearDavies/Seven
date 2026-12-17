import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

/// Inset video and trimming controls share a single themed card.
@MainActor
final class ScreenRecordingPreviewWindowController: NSWindowController, NSWindowDelegate, ThemeApplying {
    struct LayoutSnapshotForTesting {
        let windowSize: CGSize
        let videoFrame: CGRect
        let playerLayerFrame: CGRect
        let consoleFrame: CGRect
        let actionBarFrame: CGRect
        let copyButtonFrame: CGRect
        let trimFrameInWindow: CGRect
        let fileSize: String
        let trimInfo: String
        let hasPlayerLayer: Bool
    }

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

    private let player: AVPlayer
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var localKeyMonitor: Any?

    private var exportCache: [ScreenRecordingExportRequest: ScreenRecordingExportArtifact] = [:]
    private var exportTask: Task<ScreenRecordingExportArtifact, Error>?
    private var thumbnailTask: Task<Void, Never>?
    private var deliveryTargets: [ScreenshotDeliveryTarget] = []
    private weak var deliveryCoordinator: ScreenshotDeliveryCoordinator?

    private let cardContainer = ScreenRecordingPreviewCardContainerView()
    private let videoViewport: ScreenRecordingVideoViewportView
    private let consoleSurface = NSView()
    private let cardOutline = ScreenRecordingPreviewCardOutlineView()

    private let speedButton = LanguageMenuButton(accessibilityLabel: "", isSecondary: true)
    private let fileSizeLabel = NSTextField(labelWithString: "")
    private let sizeSpinner = NSProgressIndicator()
    private let trimInfoLabel = NSTextField(labelWithString: "")
    private let playButton = ScreenRecordingPlayPauseButton()
    private let trimBar = ScreenRecordingTrimBar()

    private let actionBar = NSStackView()
    private let qualityButton = LanguageMenuButton(accessibilityLabel: "", noteStyle: .matchingTitle)
    private let deliveryButtons = ScreenshotDeliveryButtons()
    private let deliveryDivider = ScreenshotToolbarDivider()
    private let shareButton: ScreenshotToolbarButton
    private let saveButton: ScreenshotToolbarButton
    private let copyButton: ScreenshotToolbarButton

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
        self.videoViewport = ScreenRecordingVideoViewportView(player: player)

        self.shareButton = ScreenshotToolbarButton(
            symbol: "square.and.arrow.up",
            title: L10n.text("share"),
            target: nil,
            action: nil
        )
        self.saveButton = ScreenshotToolbarButton(
            symbol: "square.and.arrow.down",
            title: L10n.text("save"),
            target: nil,
            action: nil
        )
        self.copyButton = ScreenshotToolbarButton(
            symbol: "checkmark",
            title: L10n.text("copy"),
            target: nil,
            action: nil
        )

        let frame = Self.initialWindowFrame(for: clip)
        let panel = ScreenshotEditorToolsPanel(
            contentRect: frame,
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.text("screenRecording.previewTitle")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = ScreenshotPresentation.overlayLevel
        panel.isOpaque = false
        panel.backgroundColor = ThemePalette.clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        super.init(window: panel)
        panel.delegate = self

        setupUI(in: panel)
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
        let hasTargets = !targets.isEmpty
        deliveryButtons.isHidden = !hasTargets
        deliveryDivider.isHidden = !hasTargets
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
        fileSizeLabel.textColor = palette.inkSecondary
        trimInfoLabel.textColor = palette.inkSecondary
        playButton.applyTheme(palette)
        trimBar.applyTheme(palette)
    }

    func refreshInterfaceLanguage() {
        window?.title = L10n.text("screenRecording.previewTitle")
        shareButton.updateLocalizedLabel(L10n.text("share"))
        saveButton.updateLocalizedLabel(L10n.text("save"), toolTip: "\(L10n.text("save")) (⌘S)")
        copyButton.updateLocalizedLabel(L10n.text("copy"), toolTip: "\(L10n.text("copy")) (⌘C)")
        trimInfoLabel.setAccessibilityLabel(L10n.text("screenRecording.selectedDuration"))
        updateSpeedButton()
        playButton.refreshAccessibility(isPlaying: isPlaying)
        deliveryButtons.refresh()
        updateQualityButton()
        updateMetadataDisplay(artifact: exportCache[currentRequest], loading: exportTask != nil)
    }

    func windowWillClose(_ notification: Notification) {
        cleanup()
        onFinished()
    }

    func layoutSnapshotForTesting() -> LayoutSnapshotForTesting {
        window?.contentView?.layoutSubtreeIfNeeded()
        return LayoutSnapshotForTesting(
            windowSize: window?.frame.size ?? .zero,
            videoFrame: videoViewport.frame,
            playerLayerFrame: videoViewport.playerLayerFrame,
            consoleFrame: consoleSurface.frame,
            actionBarFrame: actionBar.frame,
            copyButtonFrame: copyButton.frame,
            trimFrameInWindow: trimBar.convert(trimBar.bounds, to: nil),
            fileSize: fileSizeLabel.stringValue,
            trimInfo: trimInfoLabel.stringValue,
            hasPlayerLayer: videoViewport.hasPlayerLayer
        )
    }

    // MARK: - Layout

    private static let videoInset = Design.ScreenRecording.previewVideoInset

    static func initialWindowFrame(for clip: ScreenRecordingClip) -> CGRect {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(clip.captureRect) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? clip.screenFrame
        let nonVideoHeight = Design.ScreenRecording.previewHeaderHeight + Design.ScreenRecording.previewConsolePaddingTop
            + Design.ScreenRecording.trimMetaRowHeight
            + Design.ScreenRecording.trimSurfaceGap
            + Design.ScreenRecording.trimSurfaceHeight
            + Design.ScreenRecording.previewConsoleSpacing
            + Design.ScreenRecording.previewActionBarHeight
            + Design.ScreenRecording.previewConsolePaddingBottom
        let edgeInset = Design.ScreenRecording.previewEdgeInset

        let video = Design.ScreenRecording.previewVideoSize
        let width = video.width + 2 * videoInset
        let height = video.height + nonVideoHeight

        let centeredX = clip.captureRect.midX - width / 2
        let centeredY = clip.captureRect.midY - height / 2
        let insetX = min(edgeInset, max(0, (visible.width - width) / 2))
        let insetY = min(edgeInset, max(0, (visible.height - height) / 2))
        let x = min(max(centeredX, visible.minX + insetX), visible.maxX - width - insetX)
        let y = min(max(centeredY, visible.minY + insetY), visible.maxY - height - insetY)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    private func setupUI(in panel: NSPanel) {
        cardContainer.autoresizingMask = [.width, .height]

        setupVideoViewport()
        setupConsole()

        fileSizeLabel.font = Design.ScreenRecording.metadataFont
        fileSizeLabel.alignment = .right
        sizeSpinner.style = .spinning
        sizeSpinner.controlSize = .small
        sizeSpinner.isDisplayedWhenStopped = false

        for view in [fileSizeLabel, sizeSpinner, videoViewport, consoleSurface, cardOutline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cardContainer.addSubview(view)
        }

        NSLayoutConstraint.activate([
            fileSizeLabel.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -Design.ScreenRecording.previewConsolePaddingH),
            fileSizeLabel.centerYAnchor.constraint(equalTo: cardContainer.topAnchor, constant: Design.ScreenRecording.previewHeaderHeight / 2),
            sizeSpinner.centerYAnchor.constraint(equalTo: fileSizeLabel.centerYAnchor),
            sizeSpinner.trailingAnchor.constraint(equalTo: fileSizeLabel.trailingAnchor),
            sizeSpinner.widthAnchor.constraint(equalToConstant: Design.Icon.action),
            sizeSpinner.heightAnchor.constraint(equalToConstant: Design.Icon.action),

            videoViewport.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: Design.ScreenRecording.previewHeaderHeight),
            videoViewport.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: Self.videoInset),
            videoViewport.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -Self.videoInset),
            videoViewport.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewVideoSize.height),

            consoleSurface.topAnchor.constraint(equalTo: videoViewport.bottomAnchor),
            consoleSurface.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            consoleSurface.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            consoleSurface.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),

            cardOutline.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            cardOutline.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),
            cardOutline.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            cardOutline.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor)
        ])

        panel.contentView = cardContainer
    }

    private func setupVideoViewport() {
        videoViewport.onTogglePlay = { [weak self] in self?.togglePlayPause() }
        videoViewport.setContentHuggingPriority(.defaultLow, for: .vertical)
        videoViewport.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    private func setupConsole() {
        let padH = Design.ScreenRecording.previewConsolePaddingH
        let padTop = Design.ScreenRecording.previewConsolePaddingTop
        let padBottom = Design.ScreenRecording.previewConsolePaddingBottom

        // The speed menu remains available while the size estimate changes.
        speedButton.horizontalContentInset = Design.ScreenRecording.previewMenuInset
        speedButton.menuProvider = { [weak self] in self?.buildSpeedMenu() ?? NSMenu() }
        let metaSpacer = NSView()
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        trimInfoLabel.font = Design.ScreenRecording.metadataFont
        trimInfoLabel.alignment = .right
        trimInfoLabel.lineBreakMode = .byTruncatingTail

        let metaRow = NSStackView(views: [speedButton, metaSpacer, trimInfoLabel])
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = Design.Space.xs
        metaRow.translatesAutoresizingMaskIntoConstraints = false

        // Row 2: Play/pause + theme-accented filmstrip trim bar.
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
        trimBar.onTrimChanged = { [weak self] updated, handle in
            self?.handleTrimChange(updated, handle: handle)
        }
        trimBar.onScrub = { [weak self] seconds in
            self?.seek(to: seconds)
        }

        let trimRow = ScreenRecordingTrimSurface()
        trimRow.translatesAutoresizingMaskIntoConstraints = false
        trimRow.addSubview(playButton)
        trimRow.addSubview(trimBar)

        // Row 3: A single quality menu for the recorded format, followed by delivery actions.
        qualityButton.horizontalContentInset = Design.ScreenRecording.previewMenuInset
        qualityButton.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewQualityButtonHeight).isActive = true
        qualityButton.menuProvider = { [weak self] in self?.buildQualityMenu() ?? NSMenu() }

        shareButton.target = self
        shareButton.action = #selector(shareClicked)
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        copyButton.target = self
        copyButton.action = #selector(copyClicked)

        deliveryDivider.boxType = .separator
        deliveryDivider.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerWidth).isActive = true
        deliveryDivider.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerHeight).isActive = true
        deliveryDivider.isHidden = true
        deliveryButtons.isHidden = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        actionBar.orientation = .horizontal
        actionBar.alignment = .centerY
        actionBar.spacing = Design.ScreenshotEditor.toolbarItemSpacing
        actionBar.translatesAutoresizingMaskIntoConstraints = false

        for view in [
            qualityButton,
            spacer,
            deliveryButtons, deliveryDivider,
            shareButton, saveButton, copyButton
        ] {
            actionBar.addArrangedSubview(view)
        }

        for subview in [metaRow, trimRow, actionBar] {
            consoleSurface.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            speedButton.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimMetaRowHeight),
            metaRow.topAnchor.constraint(equalTo: consoleSurface.topAnchor, constant: padTop),
            metaRow.leadingAnchor.constraint(equalTo: consoleSurface.leadingAnchor, constant: padH),
            metaRow.trailingAnchor.constraint(equalTo: consoleSurface.trailingAnchor, constant: -padH - Design.ScreenRecording.previewMenuInset),
            metaRow.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimMetaRowHeight),

            trimRow.topAnchor.constraint(equalTo: metaRow.bottomAnchor, constant: Design.ScreenRecording.trimSurfaceGap),
            trimRow.leadingAnchor.constraint(equalTo: consoleSurface.leadingAnchor, constant: padH),
            trimRow.trailingAnchor.constraint(equalTo: consoleSurface.trailingAnchor, constant: -padH),
            trimRow.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimSurfaceHeight),
            playButton.leadingAnchor.constraint(equalTo: trimRow.leadingAnchor),
            playButton.centerYAnchor.constraint(equalTo: trimRow.centerYAnchor),
            trimBar.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: Design.Space.xs),
            trimBar.trailingAnchor.constraint(equalTo: trimRow.trailingAnchor, constant: -Design.Space.xs),
            trimBar.centerYAnchor.constraint(equalTo: trimRow.centerYAnchor),
            trimBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimBarHeight),

            actionBar.topAnchor.constraint(equalTo: trimRow.bottomAnchor, constant: Design.ScreenRecording.previewConsoleSpacing),
            actionBar.leadingAnchor.constraint(equalTo: consoleSurface.leadingAnchor, constant: padH),
            actionBar.trailingAnchor.constraint(equalTo: consoleSurface.trailingAnchor, constant: -padH),
            actionBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewActionBarHeight),
            actionBar.bottomAnchor.constraint(equalTo: consoleSurface.bottomAnchor, constant: -padBottom)
        ])
    }

    private func updateQualityButton() {
        let labelText = format == .gif ? gifQuality.title : mp4Quality.title
        let help = format == .gif ? L10n.text("screenRecording.gifQuality") : L10n.text("screenRecording.mp4Quality")
        qualityButton.setAccessibilityLabel(help)
        qualityButton.apply(LanguageBarLabel(name: format.title, note: labelText), help: help)
    }

    private func buildQualityMenu() -> NSMenu {
        let menu = NSMenu()
        switch format {
        case .gif:
            for tier in ScreenRecordingGIFQuality.allCases {
                let item = NSMenuItem(title: tier.title, action: #selector(selectQualityMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = tier.rawValue
                item.state = tier == gifQuality ? .on : .off
                menu.addItem(item)
            }
        case .mp4:
            for tier in ScreenRecordingMP4Quality.allCases {
                let item = NSMenuItem(title: tier.title, action: #selector(selectQualityMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = tier.rawValue
                item.state = tier == mp4Quality ? .on : .off
                menu.addItem(item)
            }
        }
        return menu
    }

    // MARK: - Playback & Trimming

    private static let speeds: [Float] = [0.5, 0.75, 1, 1.5, 2]

    private static func speedTitle(_ rate: Float) -> String {
        let number = rate.formatted(.number.locale(L10n.locale).precision(.fractionLength(0...2)))
        return "\(number)×"
    }

    private func updateSpeedButton() {
        let help = L10n.text("screenRecording.playbackSpeed")
        speedButton.setAccessibilityLabel(help)
        let rate = Self.speedTitle(player.defaultRate)
        let title = L10n.format("screenRecording.speedValue", rate)
        speedButton.apply(LanguageBarLabel(name: title, note: nil), help: help)
        speedButton.setAccessibilityValue(rate)
    }

    private func buildSpeedMenu() -> NSMenu {
        let menu = NSMenu()
        for rate in Self.speeds {
            let item = NSMenuItem(title: Self.speedTitle(rate), action: #selector(selectSpeed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = rate
            item.state = player.defaultRate == rate ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func selectSpeed(_ sender: NSMenuItem) {
        guard let rate = sender.representedObject as? Float else { return }
        setPlaybackSpeed(rate)
    }

    var playbackRate: Float { player.rate }

    func setPlaybackSpeed(_ rate: Float) {
        guard Self.speeds.contains(rate) else { return }
        player.defaultRate = rate
        if isPlaying { player.rate = rate }
        updateSpeedButton()
    }

    private func setupPlayback() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                guard seconds.isFinite else { return }
                self.currentTime = seconds
                self.trimBar.playheadSeconds = seconds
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

    func togglePlayPause() {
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
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func handleTrimChange(_ updated: ScreenRecordingTrimRange, handle: ScreenRecordingTrimBar.Handle?) {
        trim = updated
        trimBar.trim = updated
        if let handle {
            if isPlaying {
                player.pause()
                isPlaying = false
                playButton.setPlaying(false, animated: true)
            }
            seek(to: handle == .start ? updated.start : updated.end)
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
        let estimatedWidth = Design.ScreenRecording.previewVideoSize.width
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

    var currentRequest: ScreenRecordingExportRequest {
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
        trimInfoLabel.stringValue = ScreenRecordingFormatting.previewDurationText(seconds: trim.length)
        if !loading, let artifact, artifact.request == currentRequest {
            let pixels = artifact.pixelSize
            fileSizeLabel.stringValue = L10n.format(
                "screenRecording.outputDetails", String(Int(pixels.width)), String(Int(pixels.height)),
                ScreenRecordingFormatting.byteSizeText(artifact.byteSize)
            )
        } else {
            fileSizeLabel.stringValue = ""
        }
        sizeSpinner.isHidden = !loading
        if loading {
            sizeSpinner.startAnimation(nil)
        } else {
            sizeSpinner.stopAnimation(nil)
        }
    }

    // MARK: - Actions

    @objc private func selectQualityMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        switch format {
        case .gif:
            guard let next = ScreenRecordingGIFQuality(rawValue: raw), next != gifQuality else { return }
            gifQuality = next
            preferences.gifQuality = next
            updateQualityButton()
            scheduleExport()
        case .mp4:
            guard let next = ScreenRecordingMP4Quality(rawValue: raw), next != mp4Quality else { return }
            mp4Quality = next
            preferences.mp4Quality = next
            updateQualityButton()
            scheduleExport()
        }
    }

    @objc private func shareClicked() {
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

    @objc private func copyClicked() {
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

    @objc private func saveClicked() {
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
        qualityButton.isEnabled = enabled
        shareButton.isEnabled = enabled
        saveButton.isEnabled = enabled
        copyButton.isEnabled = enabled
        speedButton.isEnabled = enabled
        window?.standardWindowButton(.closeButton)?.isEnabled = enabled
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.text("screenRecording.title")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.text("ok"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.window.level = NSWindow.Level(rawValue: ScreenshotPresentation.overlayLevel.rawValue + 5)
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
                if key == "w" { self.window?.performClose(nil); return nil }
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

/// The card and inset viewport use concentric corners.
@MainActor
private final class ScreenRecordingPreviewCardContainerView: ThemedDrawingView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Design.ScreenRecording.previewCardRadius
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.cornerRadius = Design.ScreenRecording.previewCardRadius
        layer?.masksToBounds = true
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = Design.ScreenRecording.previewCardRadius
        layer?.masksToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.surface.setFill()
        bounds.fill()
        theme.blockFill.setFill()
        bounds.fill()
    }
}

/// Top-most 1px outline around the entire preview card so white or dark recordings keep a sharp edge.
@MainActor
private final class ScreenRecordingPreviewCardOutlineView: ThemedDrawingView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenRecording.previewCardRadius
        let strokeWidth = 1 / (window?.backingScaleFactor ?? 1)
        let outline = NSBezierPath(
            roundedRect: bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2),
            xRadius: max(0, radius - strokeWidth / 2),
            yRadius: max(0, radius - strokeWidth / 2)
        )
        theme.swatch.border.withAlphaComponent(Design.ScreenshotEditor.toolbarBorderOpacity).setStroke()
        outline.lineWidth = strokeWidth
        outline.stroke()
    }
}

/// Shared background behind both controls, outside the video viewport.
@MainActor
private final class ScreenRecordingTrimSurface: ThemedDrawingView {
    override func draw(_ dirtyRect: NSRect) {
        let radius = Design.ScreenRecording.trimSurfaceRadius
        theme.segmentFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// Play/pause control with a momentary highlight and SF Symbol transitions.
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
        guard isEnabled, isPressed || isHovering else { return }
        (isPressed ? palette.toolbarPressedFill : palette.toolbarHoverFill).setFill()
        NSBezierPath(
            roundedRect: bounds,
            xRadius: Design.ScreenshotEditor.toolbarButtonRadius,
            yRadius: Design.ScreenshotEditor.toolbarButtonRadius
        ).fill()
    }
}

/// Layer-backed NSView whose backing layer is directly an AVPlayerLayer so AppKit always syncs its bounds.
@MainActor
private final class ScreenRecordingPlayerLayerView: NSView {
    private let player: AVPlayer

    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        wantsLayer = true
        if let avLayer = layer as? AVPlayerLayer {
            avLayer.player = player
            avLayer.videoGravity = .resizeAspect
            avLayer.backgroundColor = Design.ScreenRecording.trimTrackBackground.cgColor
        }
    }

    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer {
        let avLayer = AVPlayerLayer(player: player)
        avLayer.videoGravity = .resizeAspect
        avLayer.backgroundColor = Design.ScreenRecording.trimTrackBackground.cgColor
        return avLayer
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Video viewport: single click toggles playback, dragging moves the floating preview card.
@MainActor
private final class ScreenRecordingVideoViewportView: NSView {
    private let playerView: ScreenRecordingPlayerLayerView
    private var mouseDownPoint: CGPoint?
    private var mouseDownEvent: NSEvent?

    var onTogglePlay: (() -> Void)?

    var hasPlayerLayer: Bool { playerView.playerLayer != nil }
    var playerLayerFrame: CGRect { playerView.playerLayer?.frame ?? .zero }

    init(player: AVPlayer) {
        self.playerView = ScreenRecordingPlayerLayerView(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Design.ScreenRecording.previewVideoRadius
        layer?.masksToBounds = true
        playerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: topAnchor),
            playerView.bottomAnchor.constraint(equalTo: bottomAnchor),
            playerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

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
        mouseDownPoint = nil
        mouseDownEvent = nil
        onTogglePlay?()
    }
}

/// Filmstrip timeline with aspect-filled frames, Seven theme-accent trim handles, and a thin red playhead.
@MainActor
private final class ScreenRecordingTrimBar: NSView {
    enum Handle { case start, end }
    private enum DragTarget { case startHandle, endHandle, scrub }

    var trim = ScreenRecordingTrimRange.full(seconds: 1) {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var playheadSeconds: Double = 0 { didSet { needsDisplay = true } }
    var thumbnails: [CGImage] = [] { didSet { needsDisplay = true } }

    /// A nil handle commits the range on mouse-up.
    var onTrimChanged: ((ScreenRecordingTrimRange, Handle?) -> Void)?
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

        // Dim excluded head and tail regions outside the active trim frame.
        Design.ScreenRecording.trimDimFill.setFill()
        if startX > track.minX {
            CGRect(x: track.minX, y: track.minY, width: startX - track.minX, height: track.height).fill()
        }
        if endX < track.maxX {
            CGRect(x: endX, y: track.minY, width: track.maxX - endX, height: track.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Theme-accented trim frame: rounded outer handles + top/bottom horizontal rails.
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
        palette.accent.setFill()
        framePath.fill()

        // Crisp grip bar inside each theme-accent handle using palette.onAccent.
        palette.onAccent.withAlphaComponent(0.9).setFill()
        for handle in [leftHandle, rightHandle] {
            let gripHeight: CGFloat = 12
            let gripWidth: CGFloat = 2
            let rect = CGRect(
                x: handle.midX - gripWidth / 2,
                y: handle.midY - gripHeight / 2,
                width: gripWidth,
                height: gripHeight
            )
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
        }

        // Thin vertical red playhead inside the filmstrip rails.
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
            onTrimChanged?(updated, dragging ? .start : nil)
        case .endHandle:
            let updated = trim.updatingEnd(candidate)
            onTrimChanged?(updated, dragging ? .end : nil)
        case .scrub:
            let clamped = min(max(candidate, trim.start), trim.end)
            onScrub?(clamped)
        }
    }
}
