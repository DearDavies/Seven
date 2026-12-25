import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

/// The images the preview opens with, and how long its window may wait for the first one.
struct ScreenRecordingPreviewFrames: Sendable {
    var first: @Sendable (URL) async -> CGImage? = {
        let size = Design.ScreenRecording.previewVideoSize
        // Two pixels per point keeps the still as sharp as the video it stands in for.
        return await ScreenRecordingExporter.firstFrame(of: $0, maxSize: CGSize(width: size.width * 2, height: size.height * 2))
    }
    var timeline: @Sendable (URL, Double, Int) async -> [CGImage] = {
        await ScreenRecordingExporter.generateTimelineThumbnails(
            from: $0, totalSeconds: $1, count: $2, maxHeight: Design.ScreenRecording.trimTrackHeight * 2
        )
    }
    var deadline: @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(300)) }
}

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
        let dimensions: String
        let trimInfo: String
        let hasPlayerLayer: Bool
        let filmstrip: [CGImage]
        let coverImage: CGImage?
    }

    let clip: ScreenRecordingClip
    private let onFinished: () -> Void
    /// A successful copy, quick paste or save; sharing is not reported because the user can still cancel it.
    var onDelivered: (ScreenRecordingDelivered) -> Void = { _ in }

    private let format: ScreenRecordingExportFormat
    private var trim: ScreenRecordingTrimRange
    private var currentTime: Double = 0
    private var isPlaying = false
    private var cleanedUp = false
    var isClosed: Bool { cleanedUp }

    private let player: AVPlayer
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var localKeyMonitor: Any?

    typealias Export = @Sendable (ScreenRecordingClip, ScreenRecordingExportRequest) async throws -> ScreenRecordingExportArtifact
    private let export: Export
    private var artifact: ScreenRecordingExportArtifact?
    private var exportTask: Task<Void, Never>?
    private enum Output {
        case copy, save, share, paste(ScreenshotDeliveryRequest)

        @MainActor func cancelPaste() {
            if case .paste(let request) = self { request.cancel() }
        }
    }
    private var pendingOutput: Output?
    private var processingDelay: Task<Void, Never>?
    private var generation = 0
    private var trimming = false
    private(set) var showsProcessing = false
    private var delivering = false
    var canDeliver: Bool { !cleanedUp && !delivering && !trimming && exportTask == nil }
    private let frames: ScreenRecordingPreviewFrames
    private var thumbnailTask: Task<Void, Never>?
    private var firstFrameSettled = false
    private var firstFrameWaiter: CheckedContinuation<Void, Never>?
    private var deliveryTargets: [ScreenshotDeliveryTarget] = []
    private weak var deliveryCoordinator: ScreenshotDeliveryCoordinator?

    private let cardContainer = ScreenRecordingPreviewCardContainerView()
    private let videoViewport: ScreenRecordingVideoViewportView
    private let consoleSurface = NSView()
    private let cardOutline = ScreenRecordingPreviewCardOutlineView()

    private let speedButton = LanguageMenuButton(accessibilityLabel: "", isSecondary: true)
    private let dimensionsLabel = NSTextField(labelWithString: "")
    private let sizeSpinner = NSProgressIndicator()
    private let trimInfoLabel = NSTextField(labelWithString: "")
    private let playButton = ScreenRecordingPlayPauseButton()
    private let trimBar = ScreenRecordingTrimBar()

    private let actionBar = NSStackView()
    private let qualityLabel = NSTextField(labelWithString: "")
    private let deliveryButtons = ScreenshotDeliveryButtons()
    private let deliveryDivider = ScreenshotToolbarDivider()
    private let shareButton: ScreenshotToolbarButton
    private let saveButton: ScreenshotToolbarButton
    private let copyButton: ScreenshotToolbarButton

    private var palette = ThemePalette.system

    init(
        clip: ScreenRecordingClip,
        export: @escaping Export = { try await ScreenRecordingExporter.export(clip: $0, request: $1) },
        frames: ScreenRecordingPreviewFrames = ScreenRecordingPreviewFrames(),
        onFinished: @escaping () -> Void = {}
    ) {
        self.clip = clip
        self.frames = frames
        self.export = export
        self.onFinished = onFinished

        self.format = clip.targetFormat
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
        deliveryButtons.setBusy(!canDeliver)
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
        videoViewport.removeCoverWhenPlayerIsReady()
    }

    /// Returns once the first frame is in place, could not be read, took too long, or the preview was closed.
    func waitForFirstFrame() async {
        guard !firstFrameSettled else { return }
        let deadline = Task { [weak self, frames] in
            await frames.deadline()
            guard !Task.isCancelled else { return }
            self?.settleFirstFrame()
        }
        await withCheckedContinuation { firstFrameWaiter = $0 }
        deadline.cancel()
    }

    private func settleFirstFrame() {
        firstFrameSettled = true
        firstFrameWaiter?.resume()
        firstFrameWaiter = nil
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        qualityLabel.textColor = palette.ink
        dimensionsLabel.textColor = palette.inkSecondary
        trimInfoLabel.textColor = palette.inkSecondary
        playButton.applyTheme(palette)
        trimBar.applyTheme(palette)
    }

    func refreshInterfaceLanguage() {
        window?.title = L10n.text("screenRecording.previewTitle")
        shareButton.updateLocalizedLabel(L10n.text("share"))
        saveButton.updateLocalizedLabel(L10n.text("save"), toolTip: "\(L10n.text("save")) (⌘S)")
        copyButton.updateLocalizedLabel(L10n.text("copy"), toolTip: "\(L10n.text("copy")) (⌘C)")
        updateSpeedButton()
        playButton.refreshAccessibility(isPlaying: isPlaying)
        deliveryButtons.refresh()
        qualityLabel.stringValue = L10n.format("screenRecording.formatQuality", format.title, clip.quality.title(for: format))
        updateMetadataDisplay()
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
            dimensions: dimensionsLabel.stringValue,
            trimInfo: trimInfoLabel.stringValue,
            hasPlayerLayer: videoViewport.hasPlayerLayer,
            filmstrip: trimBar.thumbnails,
            coverImage: videoViewport.cover
        )
    }

    // MARK: - Layout

    private static let videoInset = Design.ScreenRecording.previewVideoInset

    static func initialWindowFrame(for clip: ScreenRecordingClip) -> CGRect {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(clip.captureRect) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? clip.screenFrame
        let nonVideoHeight = Design.ScreenRecording.previewHeaderHeight + Design.ScreenRecording.previewMetadataGap
            + Design.ScreenRecording.trimMetaRowHeight
            + Design.ScreenRecording.previewMetadataGap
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

        dimensionsLabel.font = Design.ScreenRecording.metadataFont
        dimensionsLabel.alignment = .right
        for view in [dimensionsLabel, videoViewport, consoleSurface, cardOutline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cardContainer.addSubview(view)
        }

        NSLayoutConstraint.activate([
            dimensionsLabel.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -Design.ScreenRecording.previewConsolePaddingH),
            dimensionsLabel.centerYAnchor.constraint(equalTo: cardContainer.topAnchor, constant: Design.ScreenRecording.previewHeaderHeight / 2),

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
        let metadataGap = Design.ScreenRecording.previewMetadataGap
        let padBottom = Design.ScreenRecording.previewConsolePaddingBottom

        // The speed menu remains available while the size estimate changes.
        speedButton.horizontalContentInset = Design.ScreenRecording.previewMenuInset
        speedButton.menuProvider = { [weak self] in self?.buildSpeedMenu() ?? NSMenu() }
        let metaSpacer = NSView()
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        trimInfoLabel.font = Design.ScreenRecording.metadataFont
        trimInfoLabel.alignment = .right
        trimInfoLabel.lineBreakMode = .byTruncatingTail

        sizeSpinner.style = .spinning
        sizeSpinner.controlSize = .small
        sizeSpinner.isDisplayedWhenStopped = false
        sizeSpinner.translatesAutoresizingMaskIntoConstraints = false
        let metaRow = NSStackView(views: [speedButton, metaSpacer, trimInfoLabel, sizeSpinner])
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

        let playButtonInset = Design.Space.xxs
        let trimRow = ScreenRecordingTrimSurface()
        trimRow.translatesAutoresizingMaskIntoConstraints = false
        trimRow.addSubview(playButton)
        trimRow.addSubview(trimBar)

        // A read-only description of the settings captured when recording began.
        qualityLabel.font = Design.Text.title.nsFont
        qualityLabel.lineBreakMode = .byTruncatingTail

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
            qualityLabel,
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
            sizeSpinner.widthAnchor.constraint(equalToConstant: Design.Icon.action),
            sizeSpinner.heightAnchor.constraint(equalToConstant: Design.Icon.action),
            speedButton.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimMetaRowHeight),
            metaRow.topAnchor.constraint(equalTo: consoleSurface.topAnchor, constant: metadataGap),
            metaRow.leadingAnchor.constraint(equalTo: consoleSurface.leadingAnchor, constant: padH),
            metaRow.trailingAnchor.constraint(equalTo: consoleSurface.trailingAnchor, constant: -padH - Design.ScreenRecording.previewMenuInset),
            metaRow.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimMetaRowHeight),

            trimRow.topAnchor.constraint(equalTo: metaRow.bottomAnchor, constant: metadataGap),
            trimRow.leadingAnchor.constraint(equalTo: consoleSurface.leadingAnchor, constant: padH),
            trimRow.trailingAnchor.constraint(equalTo: consoleSurface.trailingAnchor, constant: -padH),
            trimRow.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimSurfaceHeight),
            playButton.leadingAnchor.constraint(equalTo: trimRow.leadingAnchor, constant: playButtonInset),
            playButton.centerYAnchor.constraint(equalTo: trimRow.centerYAnchor),
            trimBar.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: playButtonInset),
            trimBar.trailingAnchor.constraint(equalTo: trimRow.trailingAnchor, constant: -Design.Space.xs),
            trimBar.centerYAnchor.constraint(equalTo: trimRow.centerYAnchor),
            trimBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.trimBarHeight),

            actionBar.topAnchor.constraint(equalTo: trimRow.bottomAnchor, constant: Design.ScreenRecording.previewConsoleSpacing),
            actionBar.leadingAnchor.constraint(equalTo: consoleSurface.leadingAnchor, constant: padH + Design.ScreenRecording.previewMenuInset + Design.Space.xxs),
            actionBar.trailingAnchor.constraint(equalTo: consoleSurface.trailingAnchor, constant: -padH),
            actionBar.heightAnchor.constraint(equalToConstant: Design.ScreenRecording.previewActionBarHeight),
            actionBar.bottomAnchor.constraint(equalTo: consoleSurface.bottomAnchor, constant: -padBottom)
        ])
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
        guard !delivering, !cleanedUp else { return }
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
            if !trimming {
                trimming = true
                invalidateExport()
                refreshOutputControls()
            }
            if isPlaying {
                player.pause()
                isPlaying = false
                playButton.setPlaying(false, animated: true)
            }
            seek(to: handle == .start ? updated.start : updated.end)
            updateMetadataDisplay()
        } else {
            trimming = false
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
        thumbnailTask = Task { @MainActor [weak self, frames] in
            let first = await frames.first(url)
            guard !Task.isCancelled, self?.cleanedUp == false else { return }
            if let first {
                self?.videoViewport.showCover(first)
                self?.trimBar.thumbnails = Array(repeating: first, count: count)
            }
            self?.settleFirstFrame()
            let images = await frames.timeline(url, seconds, count)
            guard let self, !Task.isCancelled, !self.cleanedUp, !images.isEmpty else { return }
            self.trimBar.thumbnails = images
        }
    }

    // MARK: - Export and delivery

    var currentRequest: ScreenRecordingExportRequest {
        ScreenRecordingExportRequest(format: format, trim: trim, gifQuality: clip.quality.gif)
    }

    private func invalidateExport() {
        generation += 1
        exportTask?.cancel()
        pendingOutput?.cancelPaste()
        pendingOutput = nil
        endProcessing()
    }

    private func beginProcessing() {
        endProcessing()
        processingDelay = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, !self.cleanedUp, !Task.isCancelled else { return }
            self.showsProcessing = true
            self.updateMetadataDisplay()
        }
    }

    private func endProcessing() {
        processingDelay?.cancel()
        processingDelay = nil
        showsProcessing = false
        sizeSpinner.stopAnimation(nil)
        sizeSpinner.isHidden = true
    }

    private func scheduleExport(then output: Output? = nil) {
        invalidateExport()
        let request = currentRequest
        let ticket = generation
        pendingOutput = output
        let previous = exportTask
        if output == nil, artifact?.request == request, previous == nil {
            refreshOutputControls()
            updateMetadataDisplay()
            return
        }
        if let old = artifact, old.url != clip.fileURL { try? FileManager.default.removeItem(at: old.url) }
        artifact = nil
        beginProcessing()
        let clip = self.clip
        let export = self.export
        exportTask = Task { @MainActor [weak self] in
            // Wait for cancellation to finish before starting another reader or encoder.
            await previous?.value
            guard !Task.isCancelled else { return }
            let result: Result<ScreenRecordingExportArtifact, Error>
            do { result = .success(try await export(clip, request)) }
            catch { result = .failure(error) }
            guard let self, self.generation == ticket, !self.cleanedUp, !Task.isCancelled else {
                if case .success(let file) = result, file.url != clip.fileURL {
                    try? FileManager.default.removeItem(at: file.url)
                }
                return
            }
            let pending = self.pendingOutput
            self.pendingOutput = nil
            self.exportTask = nil
            self.endProcessing()
            self.artifact = try? result.get()
            self.updateMetadataDisplay()
            self.refreshOutputControls()
            guard let pending else { return }
            switch result {
            case .success(let file): self.performOutput(pending, with: file)
            case .failure(let error):
                pending.cancelPaste()
                if !(error is CancellationError) { self.showError(error) }
            }
        }
        refreshOutputControls()
        updateMetadataDisplay()
    }

    private func updateMetadataDisplay() {
        let current = artifact?.request == currentRequest ? artifact : nil
        let pixels = current?.pixelSize ?? clip.pixelSize
        dimensionsLabel.stringValue = L10n.format(
            "screenRecording.outputDimensions", String(Int(pixels.width)), String(Int(pixels.height))
        )
        let duration = ScreenRecordingFormatting.previewDurationText(seconds: trim.length)
        let detail = showsProcessing ? L10n.text("screenRecording.processing") : current.map {
            ScreenRecordingFormatting.byteSizeText($0.byteSize)
        }
        if let detail {
            trimInfoLabel.stringValue = L10n.format("screenRecording.durationAndSize", duration, detail)
        } else {
            trimInfoLabel.stringValue = duration
        }
        trimInfoLabel.setAccessibilityLabel(L10n.text(current == nil ? "screenRecording.selectedDuration" : "screenRecording.selectedDurationAndSize"))
        sizeSpinner.isHidden = !showsProcessing
        if showsProcessing { sizeSpinner.startAnimation(nil) }
    }

    private func refreshOutputControls() {
        shareButton.isEnabled = canDeliver
        saveButton.isEnabled = canDeliver
        copyButton.isEnabled = canDeliver
        deliveryButtons.setBusy(!canDeliver)
    }

    @objc private func shareClicked() { requestOutput(.share) }
    @objc func copyClicked() { requestOutput(.copy) }
    @objc private func saveClicked() { requestOutput(.save) }

    private func deliver(to target: ScreenshotDeliveryTarget, from button: NSView) {
        guard canDeliver, let coordinator = deliveryCoordinator else { return }
        requestOutput(.paste(coordinator.begin(target, from: button)))
    }

    private func requestOutput(_ output: Output) {
        guard canDeliver else { output.cancelPaste(); return }
        guard let artifact, artifact.request == currentRequest else {
            // A failed preview export can be retried without locking playback or editing.
            scheduleExport(then: output)
            return
        }
        performOutput(output, with: artifact)
    }

    private func performOutput(_ output: Output, with file: ScreenRecordingExportArtifact) {
        guard canDeliver, file.request == currentRequest else { output.cancelPaste(); return }
        if isPlaying { togglePlayPause() }
        setControlsEnabled(false)
        do {
            switch output {
            case .copy, .paste:
                let copied = try ScreenRecordingDelivery.copyToPasteboard(artifact: file)
                ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                onDelivered(ScreenRecordingDelivered(file, file: copied.staged.fileURL, savedFile: nil))
                let preview = window
                close()
                if case .paste(let request) = output {
                    request.copied(clipboardLease: copied.lease, editorWindow: preview)
                }
            case .share:
                let session = try ScreenRecordingShareSession(
                    artifact: file,
                    onChosen: { [weak self] in self?.close() },
                    onDismissed: { [weak self] in self?.setControlsEnabled(true) }
                )
                session.show(relativeTo: shareButton)
            case .save:
                ScreenRecordingDelivery.save(artifact: file, presentingWindow: window) { [weak self] result in
                    guard let self, !self.cleanedUp else { return }
                    switch result {
                    case .success(.some(let saved)):
                        ScreenRecordingDelivery.playCompletionSoundIfEnabled()
                        self.onDelivered(ScreenRecordingDelivered(file, file: saved, savedFile: saved))
                        self.close()
                    case .success(nil):
                        self.setControlsEnabled(true)
                    case .failure(let error):
                        self.setControlsEnabled(true)
                        self.showError(error)
                    }
                }
            }
        } catch {
            output.cancelPaste()
            setControlsEnabled(true)
            showError(error)
        }
    }

    private func setControlsEnabled(_ enabled: Bool) {
        guard !cleanedUp else { return }
        delivering = !enabled
        refreshOutputControls()
        playButton.isEnabled = enabled
        trimBar.isInteractive = enabled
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
            guard !self.delivering, self.window?.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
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
        invalidateExport()
        thumbnailTask?.cancel()
        settleFirstFrame()
        trimBar.thumbnails = []
        player.replaceCurrentItem(with: nil)
        videoViewport.detachPlayer()
        window?.contentView = nil
        let directory = clip.workspaceDirectory
        let tasks = [exportTask, thumbnailTask].compactMap { $0 }
        Task {
            for task in tasks { await task.value }
            try? FileManager.default.removeItem(at: directory)
        }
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

/// The symbol transition provides feedback without highlighting the shared trim surface.
@MainActor
private final class ScreenRecordingPlayPauseButton: NSControl, ThemeApplying {
    var onToggle: (() -> Void)?

    private let iconView = NSImageView()
    private var palette = ThemePalette.system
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

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let onToggle else { return false }
        onToggle()
        return true
    }

    // Handle the click on release without NSControl's default press tracking.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onToggle?()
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

    func detachPlayer() {
        playerLayer?.player = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Shows the first frame over the player until the player can draw it.
@MainActor
private final class ScreenRecordingCoverView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    var image: CGImage? {
        didSet {
            layer?.contents = image
            isHidden = image == nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Video viewport: single click toggles playback, dragging moves the floating preview card.
@MainActor
private final class ScreenRecordingVideoViewportView: NSView {
    private let playerView: ScreenRecordingPlayerLayerView
    private let coverView = ScreenRecordingCoverView()
    private var readyObservation: NSKeyValueObservation?
    private var mouseDownPoint: CGPoint?
    private var mouseDownEvent: NSEvent?

    var onTogglePlay: (() -> Void)?

    var hasPlayerLayer: Bool { playerView.playerLayer != nil }
    var playerLayerFrame: CGRect { playerView.playerLayer?.frame ?? .zero }
    var cover: CGImage? { coverView.image }

    func showCover(_ image: CGImage) {
        // A late still must not cover a player that is already on screen.
        if readyObservation != nil, playerView.playerLayer?.isReadyForDisplay == true { return }
        coverView.image = image
    }

    /// Call once the window is on screen.
    func removeCoverWhenPlayerIsReady() {
        guard readyObservation == nil else { return }
        readyObservation = playerView.playerLayer?.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in self?.fadeCover() }
        }
    }

    private func fadeCover() {
        guard coverView.image != nil else { return }
        // Fading hides the moment the player's own first frame reaches the screen.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.reduced ? 0 : Design.Motion.fast
            coverView.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.coverView.image = nil }
        }
    }

    func detachPlayer() {
        readyObservation?.invalidate()
        readyObservation = nil
        coverView.image = nil
        playerView.detachPlayer()
    }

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
        coverView.frame = bounds
        coverView.autoresizingMask = [.width, .height]
        addSubview(coverView)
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
    var isInteractive = true {
        didSet { if !isInteractive { dragTarget = nil } }
    }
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
        guard isInteractive else { return }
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
