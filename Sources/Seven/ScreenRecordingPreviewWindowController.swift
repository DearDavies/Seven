import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

/// In-place looping preview with head/tail trimming, MP4/GIF switching, drag-out, and quick delivery.
@MainActor
final class ScreenRecordingPreviewWindowController: NSWindowController, NSWindowDelegate, ThemeApplying {
    let clip: ScreenRecordingClip
    private let preferences: ScreenRecordingPreferences
    private let onFinished: () -> Void

    private var format: ScreenRecordingExportFormat
    private var gifQuality: ScreenRecordingGIFQuality
    private var trim: ScreenRecordingTrimRange
    private var currentTime: Double = 0
    private var isPlaying = true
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

    private let surface = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotEditor.toolbarRadius)
    private let videoContainer: ScreenRecordingVideoStageView
    private let trimBar = ScreenRecordingTrimBar()
    private let trimMetadataContainer = NSView()
    private let trimInfoLabel = NSTextField(labelWithString: "")
    private let sizeSpinner = NSProgressIndicator()
    private let audioNoticeLabel = NSTextField(labelWithString: "")

    private let formatControl = SlidingSegmentedControl(size: .regular)
    private let gifQualityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let deliveryButtons = ScreenshotDeliveryButtons()
    private let deliveryDivider = ScreenshotToolbarDivider()
    private let saveButton: ScreenshotToolbarButton
    private let copyButton: ScreenshotToolbarButton
    private let closeButton: ScreenshotToolbarButton

    private var palette = ThemePalette.system

    init(
        clip: ScreenRecordingClip,
        preferences: ScreenRecordingPreferences = ScreenRecordingPreferences(),
        onFinished: @escaping () -> Void = {}
    ) {
        self.clip = clip
        self.preferences = preferences
        self.onFinished = onFinished

        self.format = preferences.defaultExportFormat(hasAudio: clip.hasAudio)
        self.gifQuality = preferences.gifQuality
        self.trim = ScreenRecordingTrimRange.full(seconds: clip.seconds)

        let item = AVPlayerItem(url: clip.fileURL)
        self.player = AVPlayer(playerItem: item)
        self.videoContainer = ScreenRecordingVideoStageView(player: player)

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
        self.closeButton = ScreenshotToolbarButton(
            symbol: "xmark",
            title: L10n.text("close"),
            target: nil,
            action: nil
        )

        let frame = Self.initialWindowFrame(for: clip)
        let panel = ScreenshotEditorToolsPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.text("screenRecording.previewTitle")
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
        player.play()
        isPlaying = true
        videoContainer.setPausedOverlayVisible(false)
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        trimInfoLabel.textColor = palette.inkSecondary
        audioNoticeLabel.textColor = palette.inkSecondary
        trimBar.applyTheme(palette)
    }

    func refreshInterfaceLanguage() {
        window?.title = L10n.text("screenRecording.previewTitle")
        saveButton.updateLocalizedLabel(L10n.text("save"))
        copyButton.updateLocalizedLabel(L10n.text("copy"))
        closeButton.updateLocalizedLabel(L10n.text("close"))
        audioNoticeLabel.stringValue = L10n.text("screenRecording.gifMutedNotice")
        formatControl.setAccessibilityLabel(L10n.text("screenRecording.exportFormat"))
        gifQualityPopup.setAccessibilityLabel(L10n.text("screenRecording.gifQuality"))
        deliveryButtons.refresh()
        rebuildGIFQualityMenu()
        updateFormatUI()
        updateMetadataDisplay(artifact: exportCache[currentRequest], loading: exportTask != nil)
    }

    func windowWillClose(_ notification: Notification) {
        cleanup()
        onFinished()
    }

    // MARK: - Layout

    static func initialWindowFrame(for clip: ScreenRecordingClip) -> CGRect {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(clip.captureRect) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? clip.screenFrame
        let chromeHeight = Design.Space.s * 4
            + Design.ScreenRecording.trimBarHeight
            + Design.ScreenRecording.previewControlsHeight
            + Design.Space.l
        let inset = Design.ScreenRecording.previewEdgeInset
        let maxWidth = max(Design.ScreenRecording.previewMinimumWidth, visible.width - inset * 2)
        let maxHeight = max(Design.ScreenRecording.previewMinimumHeight + chromeHeight, visible.height - inset * 2)

        let aspect = clip.pixelSize.height > 0 ? (clip.pixelSize.width / clip.pixelSize.height) : 16.0 / 9.0
        var videoWidth = max(clip.captureRect.width, Design.ScreenRecording.previewMinimumWidth - Design.Space.s * 2)
        var videoHeight = videoWidth / max(0.25, aspect)

        let maxVideoWidth = maxWidth - Design.Space.s * 2
        let maxVideoHeight = max(Design.ScreenRecording.previewMinimumHeight, maxHeight - chromeHeight)
        if videoWidth > maxVideoWidth {
            videoWidth = maxVideoWidth
            videoHeight = videoWidth / max(0.25, aspect)
        }
        if videoHeight > maxVideoHeight {
            videoHeight = maxVideoHeight
            videoWidth = videoHeight * max(0.25, aspect)
        }
        let width = min(maxWidth, max(Design.ScreenRecording.previewMinimumWidth, videoWidth + Design.Space.s * 2))
        let height = min(maxHeight, videoHeight + chromeHeight)

        let centeredX = clip.captureRect.midX - width / 2
        let centeredY = clip.captureRect.midY - height / 2
        let x = min(max(centeredX, visible.minX + inset), visible.maxX - width - inset)
        let y = min(max(centeredY, visible.minY + inset), visible.maxY - height - inset)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    private func setupUI(in panel: NSPanel) {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = Design.Space.s
        root.translatesAutoresizingMaskIntoConstraints = false

        videoContainer.translatesAutoresizingMaskIntoConstraints = false
        videoContainer.onTogglePlay = { [weak self] in self?.togglePlayPause() }
        videoContainer.dragFileProvider = { [weak self] in self?.prepareStagedDragFile() }
        videoContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        videoContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        // Trim row: flexible timeline bar + fixed-width metadata slot so changing size text never shifts the timeline.
        let trimRow = NSStackView()
        trimRow.orientation = .horizontal
        trimRow.alignment = .centerY
        trimRow.spacing = Design.Space.s
        trimRow.translatesAutoresizingMaskIntoConstraints = false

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

        trimMetadataContainer.translatesAutoresizingMaskIntoConstraints = false
        let metadataStack = NSStackView()
        metadataStack.orientation = .horizontal
        metadataStack.alignment = .centerY
        metadataStack.spacing = Design.Space.xs
        metadataStack.translatesAutoresizingMaskIntoConstraints = false

        sizeSpinner.style = .spinning
        sizeSpinner.controlSize = .small
        sizeSpinner.isDisplayedWhenStopped = false
        sizeSpinner.widthAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true
        sizeSpinner.heightAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true

        trimInfoLabel.font = Design.ScreenRecording.metadataFont
        trimInfoLabel.alignment = .right
        trimInfoLabel.lineBreakMode = .byTruncatingTail

        metadataStack.addArrangedSubview(sizeSpinner)
        metadataStack.addArrangedSubview(trimInfoLabel)
        trimMetadataContainer.addSubview(metadataStack)
        NSLayoutConstraint.activate([
            trimMetadataContainer.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.trimMetadataWidth),
            metadataStack.trailingAnchor.constraint(equalTo: trimMetadataContainer.trailingAnchor),
            metadataStack.leadingAnchor.constraint(greaterThanOrEqualTo: trimMetadataContainer.leadingAnchor),
            metadataStack.centerYAnchor.constraint(equalTo: trimMetadataContainer.centerYAnchor),
            trimMetadataContainer.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimBarHeight)
        ])

        trimRow.addArrangedSubview(trimBar)
        trimRow.addArrangedSubview(trimMetadataContainer)

        // Audio notice (shown only when switching a microphone recording to GIF).
        audioNoticeLabel.font = Design.Text.note.nsFont
        audioNoticeLabel.isHidden = true

        // Bottom controls row using Seven's custom SlidingSegmentedControl.
        let controlsRow = NSStackView()
        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = Design.ScreenRecording.controlSpacing
        controlsRow.translatesAutoresizingMaskIntoConstraints = false

        formatControl.segmentCount = 2
        formatControl.trackingMode = .selectOne
        formatControl.widthMode = .equal
        formatControl.setLabel("MP4", forSegment: 0)
        formatControl.setLabel("GIF", forSegment: 1)
        formatControl.setSelectedSegment(format == .mp4 ? 0 : 1, animated: false)
        formatControl.onSelectionChange = { [weak self] index in
            self?.selectFormat(index: index)
        }

        gifQualityPopup.controlSize = .small
        gifQualityPopup.target = self
        gifQualityPopup.action = #selector(gifQualityChanged)

        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)

        deliveryDivider.boxType = .separator
        deliveryDivider.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerWidth).isActive = true
        deliveryDivider.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarDividerHeight).isActive = true
        deliveryDivider.isHidden = true
        deliveryButtons.isHidden = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        for view in [
            formatControl, gifQualityPopup,
            spacer,
            deliveryButtons, deliveryDivider,
            saveButton, copyButton, closeButton
        ] {
            controlsRow.addArrangedSubview(view)
        }

        root.addArrangedSubview(videoContainer)
        root.addArrangedSubview(trimRow)
        root.addArrangedSubview(audioNoticeLabel)
        root.addArrangedSubview(controlsRow)

        surface.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: Design.Space.s),
            root.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -Design.Space.s),
            root.topAnchor.constraint(equalTo: surface.topAnchor, constant: Design.Space.s),
            root.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -Design.Space.s),
            videoContainer.widthAnchor.constraint(equalTo: root.widthAnchor),
            trimRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            trimBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimBarHeight),
            controlsRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            controlsRow.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewControlsHeight)
        ])

        panel.contentView = surface
    }

    private func rebuildGIFQualityMenu() {
        gifQualityPopup.removeAllItems()
        for tier in ScreenRecordingGIFQuality.allCases {
            gifQualityPopup.addItem(withTitle: tier.title)
            gifQualityPopup.lastItem?.representedObject = tier.rawValue
        }
        if let index = ScreenRecordingGIFQuality.allCases.firstIndex(of: gifQuality) {
            gifQualityPopup.selectItem(at: index)
        }
    }

    private func updateFormatUI() {
        formatControl.setSelectedSegment(format == .mp4 ? 0 : 1, animated: false)
        gifQualityPopup.isHidden = format != .gif
        audioNoticeLabel.isHidden = !(clip.hasAudio && format == .gif)
        player.isMuted = format == .gif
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
                if self.isPlaying && seconds >= self.trim.end - 0.02 {
                    self.seek(to: self.trim.start)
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
                self.seek(to: self.trim.start)
                self.player.play()
            }
        }
    }

    private func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
            videoContainer.setPausedOverlayVisible(true)
        } else {
            if currentTime < trim.start || currentTime >= trim.end - 0.03 {
                seek(to: trim.start)
            }
            player.play()
            isPlaying = true
            videoContainer.setPausedOverlayVisible(false)
        }
    }

    private func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), clip.seconds)
        currentTime = clamped
        trimBar.playheadSeconds = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func handleTrimChange(_ updated: ScreenRecordingTrimRange, dragging: Bool, seekTarget: Double) {
        trim = updated
        trimBar.trim = updated
        if dragging {
            if isPlaying {
                player.pause()
            }
            seek(to: seekTarget)
            updateMetadataDisplay(artifact: exportCache[currentRequest], loading: false)
        } else {
            seek(to: trim.start)
            if isPlaying {
                player.play()
            }
            scheduleExport()
        }
    }

    private func loadThumbnails() {
        thumbnailTask?.cancel()
        let url = clip.fileURL
        let seconds = clip.seconds
        thumbnailTask = Task { @MainActor [weak self] in
            let images = await ScreenRecordingExporter.generateTimelineThumbnails(from: url, totalSeconds: seconds)
            guard let self, !Task.isCancelled, !self.cleanedUp else { return }
            self.trimBar.thumbnails = images
        }
    }

    // MARK: - Export & Caching

    private var currentRequest: ScreenRecordingExportRequest {
        ScreenRecordingExportRequest(format: format, trim: trim, gifQuality: gifQuality)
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
        let durationText = ScreenRecordingFormatting.clockText(seconds: trim.length)
        if loading {
            sizeSpinner.isHidden = false
            sizeSpinner.startAnimation(nil)
            trimInfoLabel.stringValue = durationText
        } else {
            sizeSpinner.stopAnimation(nil)
            sizeSpinner.isHidden = true
            if let artifact {
                let sizeText = ScreenRecordingFormatting.byteSizeText(artifact.byteSize)
                trimInfoLabel.stringValue = "\(durationText) · \(sizeText)"
            } else {
                trimInfoLabel.stringValue = durationText
            }
        }
    }

    /// Supplies a staged file URL for drag-out. Uses the cached export immediately when ready.
    private func prepareStagedDragFile() -> ScreenRecordingStagedFile? {
        guard let artifact = exportCache[currentRequest] else { return nil }
        let filename = ScreenRecordingFormatting.defaultFilename(format: artifact.format)
        return try? ScreenRecordingTemporaryStore.stageForDelivery(source: artifact.url, filename: filename)
    }

    // MARK: - Actions

    private func selectFormat(index: Int) {
        let next: ScreenRecordingExportFormat = index == 1 ? .gif : .mp4
        guard next != format else { return }
        format = next
        preferences.rememberFormatIfSilent(next, hasAudio: clip.hasAudio)
        gifQualityPopup.isHidden = format != .gif
        audioNoticeLabel.isHidden = !(clip.hasAudio && format == .gif)
        player.isMuted = format == .gif
        scheduleExport()
    }

    @objc private func gifQualityChanged() {
        let index = gifQualityPopup.indexOfSelectedItem
        guard ScreenRecordingGIFQuality.allCases.indices.contains(index) else { return }
        let next = ScreenRecordingGIFQuality.allCases[index]
        guard next != gifQuality else { return }
        gifQuality = next
        preferences.gifQuality = next
        scheduleExport()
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
        let wasPlaying = isPlaying
        player.pause()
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
                            if wasPlaying { self.player.play() }
                        }
                    case .failure(let error):
                        self.setControlsEnabled(true)
                        if wasPlaying { self.player.play() }
                        self.showError(error)
                    }
                }
            } catch is CancellationError {
                self.setControlsEnabled(true)
                if wasPlaying { self.player.play() }
            } catch {
                self.setControlsEnabled(true)
                if wasPlaying { self.player.play() }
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

    @objc private func closeClicked() {
        close()
    }

    private func setControlsEnabled(_ enabled: Bool) {
        formatControl.isEnabled = enabled
        gifQualityPopup.isEnabled = enabled
        saveButton.isEnabled = enabled
        copyButton.isEnabled = enabled
        closeButton.isEnabled = enabled
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.text("screenRecording.title")
        alert.informativeText = error.localizedDescription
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
                case 53: // Esc
                    self.closeClicked()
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
                if key == "w" { self.closeClicked(); return nil }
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
        // Staged clipboard/drag exports live in separate 24-hour directories, so removing the session workspace is safe.
        try? FileManager.default.removeItem(at: clip.workspaceDirectory)
    }
}

/// Hosts the AVPlayerLayer, click-to-pause/resume overlay, and drag-out file export.
@MainActor
private final class ScreenRecordingVideoStageView: NSView, NSDraggingSource {
    private let playerLayer: AVPlayerLayer
    private let pauseBadge = NSView()
    private let pauseIcon = NSImageView()
    private var mouseDownPoint: CGPoint?
    private var activeDragFile: ScreenRecordingStagedFile?

    var onTogglePlay: (() -> Void)?
    var dragFileProvider: (() -> ScreenRecordingStagedFile?)?

    init(player: AVPlayer) {
        self.playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Design.ScreenRecording.trimCornerRadius
        layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)

        pauseBadge.wantsLayer = true
        pauseBadge.layer?.backgroundColor = Design.ScreenRecording.playBadgeFill.cgColor
        pauseBadge.layer?.cornerRadius = Design.ScreenRecording.playBadgeSize / 2
        pauseBadge.translatesAutoresizingMaskIntoConstraints = false
        pauseBadge.isHidden = true

        pauseIcon.image = Design.Icon.symbol("play.fill", description: L10n.text("screenRecording.play"))?
            .withSymbolConfiguration(.init(pointSize: Design.ScreenRecording.playBadgeSymbolSize, weight: .semibold))
        pauseIcon.contentTintColor = Design.ScreenRecording.playBadgeForeground
        pauseIcon.translatesAutoresizingMaskIntoConstraints = false
        pauseBadge.addSubview(pauseIcon)
        addSubview(pauseBadge)

        NSLayoutConstraint.activate([
            pauseBadge.centerXAnchor.constraint(equalTo: centerXAnchor),
            pauseBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            pauseBadge.widthAnchor.constraint(equalToConstant: Design.ScreenRecording.playBadgeSize),
            pauseBadge.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.playBadgeSize),
            pauseIcon.centerXAnchor.constraint(equalTo: pauseBadge.centerXAnchor),
            pauseIcon.centerYAnchor.constraint(equalTo: pauseBadge.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func setPausedOverlayVisible(_ visible: Bool) {
        pauseBadge.isHidden = !visible
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) > 6 else { return }
        mouseDownPoint = nil

        guard let staged = dragFileProvider?() else { return }
        activeDragFile = staged
        let item = NSDraggingItem(pasteboardWriter: staged.fileURL as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: staged.fileURL.fileSystemPath)
        let size = NSSize(width: 48, height: 48)
        icon.size = size
        item.setDraggingFrame(CGRect(origin: CGPoint(x: current.x - size.width / 2, y: current.y - size.height / 2), size: size), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownPoint != nil else { return }
        mouseDownPoint = nil
        onTogglePlay?()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] {
            activeDragFile?.retainForReceiver()
        } else {
            activeDragFile?.cancel()
        }
        activeDragFile = nil
    }
}

/// Filmstrip timeline with left/right head-tail trim handles and a high-contrast playhead.
@MainActor
private final class ScreenRecordingTrimBar: NSView {
    private enum DragTarget { case startHandle, endHandle, scrub }

    var trim = ScreenRecordingTrimRange.full(seconds: 1) { didSet { needsDisplay = true } }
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

    override func draw(_ dirtyRect: NSRect) {
        let track = trackRect
        guard track.width > Design.ScreenRecording.trimHandleWidth * 2 else { return }

        let clipPath = NSBezierPath(
            roundedRect: track,
            xRadius: Design.ScreenRecording.trimCornerRadius,
            yRadius: Design.ScreenRecording.trimCornerRadius
        )

        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        palette.surfaceInset.setFill()
        track.fill()

        if !thumbnails.isEmpty, let ctx = NSGraphicsContext.current?.cgContext {
            let tileWidth = track.width / CGFloat(thumbnails.count)
            for (index, image) in thumbnails.enumerated() {
                let tileRect = CGRect(
                    x: track.minX + CGFloat(index) * tileWidth,
                    y: track.minY,
                    width: ceil(tileWidth) + 1,
                    height: track.height
                )
                ctx.draw(image, in: tileRect)
            }
        }

        let startX = xPosition(for: trim.start)
        let endX = xPosition(for: trim.end)
        let handleW = Design.ScreenRecording.trimHandleWidth

        // Dim excluded head and tail intervals.
        Design.ScreenRecording.trimDimFill.setFill()
        if startX > track.minX {
            CGRect(x: track.minX, y: track.minY, width: startX - track.minX, height: track.height).fill()
        }
        if endX < track.maxX {
            CGRect(x: endX, y: track.minY, width: track.maxX - endX, height: track.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Active selection border and handles.
        let accent = Design.ScreenRecording.accent
        accent.setFill()
        let leftHandle = CGRect(x: startX - handleW, y: track.minY, width: handleW, height: track.height)
        let rightHandle = CGRect(x: endX, y: track.minY, width: handleW, height: track.height)
        NSBezierPath(roundedRect: leftHandle, xRadius: Design.ScreenRecording.trimCornerRadius / 2, yRadius: Design.ScreenRecording.trimCornerRadius / 2).fill()
        NSBezierPath(roundedRect: rightHandle, xRadius: Design.ScreenRecording.trimCornerRadius / 2, yRadius: Design.ScreenRecording.trimCornerRadius / 2).fill()

        let borderWidth = Design.ScreenRecording.trimBorderWidth
        CGRect(x: startX, y: track.maxY - borderWidth, width: max(0, endX - startX), height: borderWidth).fill()
        CGRect(x: startX, y: track.minY, width: max(0, endX - startX), height: borderWidth).fill()

        // Grip lines inside handles.
        Design.ScreenRecording.trimHandleGrip.setFill()
        for handle in [leftHandle, rightHandle] {
            let grip = CGRect(x: handle.midX - 1, y: handle.midY - 8, width: 2, height: 16)
            NSBezierPath(roundedRect: grip, xRadius: 1, yRadius: 1).fill()
        }

        // High-contrast playhead: dark halo + bright core + top cap so it stays legible over both white and dark footage.
        let playX = min(max(xPosition(for: playheadSeconds), startX), endX)
        let coreW = Design.ScreenRecording.trimPlayheadWidth
        let strokeW = Design.ScreenRecording.trimPlayheadStrokeWidth
        let capSize = Design.ScreenRecording.trimPlayheadCapSize
        let stemRect = CGRect(
            x: playX - coreW / 2,
            y: track.minY - 2,
            width: coreW,
            height: track.height + 4
        )
        let capRect = CGRect(
            x: playX - capSize / 2,
            y: track.maxY - capSize / 2 + 1,
            width: capSize,
            height: capSize
        )

        let haloStem = NSBezierPath(roundedRect: stemRect.insetBy(dx: -strokeW, dy: -strokeW), xRadius: (coreW + strokeW * 2) / 2, yRadius: (coreW + strokeW * 2) / 2)
        let haloCap = NSBezierPath(ovalIn: capRect.insetBy(dx: -strokeW, dy: -strokeW))
        Design.ScreenRecording.trimPlayheadStroke.setFill()
        haloStem.fill()
        haloCap.fill()

        let coreStem = NSBezierPath(roundedRect: stemRect, xRadius: coreW / 2, yRadius: coreW / 2)
        let coreCap = NSBezierPath(ovalIn: capRect)
        Design.ScreenRecording.trimPlayheadFill.setFill()
        coreStem.fill()
        coreCap.fill()
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let startX = xPosition(for: trim.start)
        let endX = xPosition(for: trim.end)
        let tolerance = Design.ScreenRecording.trimHandleWidth + 6

        if abs(point.x - (startX - Design.ScreenRecording.trimHandleWidth / 2)) <= tolerance {
            dragTarget = .startHandle
            updateDrag(at: point.x, dragging: true)
        } else if abs(point.x - (endX + Design.ScreenRecording.trimHandleWidth / 2)) <= tolerance {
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
