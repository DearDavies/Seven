import AppKit
import CoreGraphics

enum ScreenshotScrollAction: Equatable {
    /// `save` writes to the fixed save folder; `saveTo` writes to the file chosen in the capture's own save panel.
    case edit, copy, save, saveTo(URL), ocr, pin, deliver(ScreenshotDeliveryRequest)

    /// Copy, delivery and saving output the stitched image directly, so the capture interface can leave at once and the
    /// editor appears only if the output fails.
    var outputsWithoutEditor: Bool {
        switch self {
        case .copy, .deliver, .save, .saveTo: true
        case .edit, .ocr, .pin: false
        }
    }
}

@MainActor protocol ScreenshotScrollEventMonitoring {
    func addGlobal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any?
    func addLocal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any?
    func remove(_ monitor: Any)
}

@MainActor struct ScreenshotScrollSystemEvents: ScreenshotScrollEventMonitoring {
    func addGlobal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
    }
    func addLocal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
    }
    func remove(_ monitor: Any) { NSEvent.removeMonitor(monitor) }
}

private struct ScreenshotScrollUpdate: Sendable {
    let result: ScreenshotScrollSample
    let preview: ScreenshotScrollPreviewContent?
    let info: ScreenshotScrollMatchInfo
}

private actor ScreenshotScrollProcessor {
    private var matcher: ScreenshotScrollMatcher?

    func consume(_ image: CGImage, direction: Int) throws -> ScreenshotScrollUpdate {
        try Task.checkCancellation()
        let frame = try ScreenshotScrollFrame(image: image)
        try Task.checkCancellation()
        if matcher == nil {
            matcher = ScreenshotScrollMatcher(initial: frame)
            return .init(result: .unchanged, preview: matcher?.preview, info: .init())
        }
        let result = matcher?.consume(frame, directionHint: direction) ?? .noMatch
        let preview: ScreenshotScrollPreviewContent?
        if case .addedPixels = result { preview = matcher?.preview } else { preview = nil }
        return .init(result: result, preview: preview, info: matcher?.matchInfo ?? .init())
    }

    var isEmpty: Bool { matcher == nil }
    func snapshot() -> ScreenshotScrollPreviewContent? { matcher?.preview }
    func finish() -> ScreenshotScrollPreviewContent? {
        defer { matcher = nil }
        return snapshot()
    }
}

/// The selection stays pass-through so the target app scrolls normally.
/// The border also acts as the exclusion sentinel for compatibility captures below it.
@MainActor final class ScreenshotScrollWindowController: NSWindowController, NSWindowDelegate, ThemeApplying {
    let sessionID: UUID
    private let rect: CGRect
    private let screenFrame: CGRect
    private let previewScreen: CGRect
    private let capture: (CGRect, CGWindowID) -> CGImage?
    private let makeFrameSource: ((ScreenshotScrollCaptureRegion, Set<CGWindowID>) -> any ScreenshotScrollFrameSource)?
    private let captureRegion: ScreenshotScrollCaptureRegion?
    private var streamBuffer: ScreenshotScrollFrameBuffer?
    private var streamTask: Task<Void, Never>?
    private let captureBackground: (CGRect, CGWindowID) -> CGImage?
    private let completed: (NSImage) -> Void
    private let trace: ScreenshotScrollTrace?
    private var sequence = 0
    private var directionHint = 0
    private var processor = ScreenshotScrollProcessor()
    private var sharing:ScreenshotSharingSession?
    private(set) var sharingServiceActive=false
    /// Set once the stitched image reaches its height or pixel limit: capture stops and the preview stays as it is.
    private(set) var captureLimitReached = false
    private var collectionPaused: Bool { sharingServiceActive || captureLimitReached }
    private var sharingTask:Task<Void,Never>?
    private let playCompletionSound:()->Void
    /// Shown when an output that already hid the interface has nothing to deliver.
    var presentUnavailableScreenshot: () -> Void
    private var interfaceConcealed = false
    private let toolbarPreferences:ScreenshotToolbarPreferences
    private var toolbarObserver:NSObjectProtocol?
    private var actionButtons:[ScreenshotToolbarAction:NSButton]=[:]
    private let dragButton = ScreenshotToolbarDragButton()
    private let toolbar = ScreenshotEditorToolbar(compactStatus: true)
    private let toolbarPanel = ScreenshotEditorToolsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let statusPanel = ScreenshotEditorToolsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let previewPanel = ScreenshotEditorToolsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let preview = ScreenshotScrollPreviewImage()
    private let previewScroll = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: L10n.text("scrollUpOrDownInsideTheSelection"))
    private let progress = NSProgressIndicator()
    private var outputButtons: [NSButton] = []
    private var globalMonitor: Any?, localMonitor: Any?
    private var escapeMonitor: Any?
    private let events: any ScreenshotScrollEventMonitoring
    private var timer: Timer?
    private var schedulesSamples = false
    private(set) var sampling: Task<Void, Never>?
    private var finishing: Task<Void, Never>?
    private var generation = UUID()
    private var stopped = false
    private var delivered = false, cleanedUp = false
    private var needsRecovery = false
    private var recoveryNotice: Task<Void, Never>?
    private var lastActivity = Date.distantPast
    private var scale: CGFloat = 1
    private var toolbarDragStart: CGPoint?
    private var manualToolbarTopLeft: CGPoint?
    private(set) var outputAction: ScreenshotScrollAction = .edit
    private(set) var backgroundFrame: FrozenScreenshotFrame?
    var isCapturing: Bool { !stopped }
    var statusTextForTesting: String { statusLabel.stringValue }

    init(rect: CGRect, sessionID: UUID = UUID(),
         capture: ((CGRect, CGWindowID) -> CGImage?)? = nil,
         captureBackground: ((CGRect, CGWindowID) -> CGImage?)? = nil,
         diagnostics: ScreenshotScrollTrace? = nil,
         toolbarPreferences:ScreenshotToolbarPreferences? = nil,
         events: (any ScreenshotScrollEventMonitoring)? = nil,
         makeFrameSource: ((ScreenshotScrollCaptureRegion, Set<CGWindowID>) -> any ScreenshotScrollFrameSource)? = nil,
         completed: @escaping (NSImage) -> Void) {
        self.events = events ?? ScreenshotScrollSystemEvents()
        playCompletionSound=capture == nil ? {if ScreenshotCapturePreferences(defaults:.standard).completionSound {ScreenshotCompletionSound.play()}}:{}
        presentUnavailableScreenshot = capture == nil ? { Self.presentUnavailableScreenshotAlert() } : {}
        self.toolbarPreferences=toolbarPreferences ?? (capture == nil ? .shared:ScreenshotToolbarPreferences())
        self.rect = rect; self.sessionID = sessionID; self.completed = completed
        trace = diagnostics ?? (capture == nil ? ScreenshotScrollTrace.start(defaults: .standard) : nil)
        self.capture = capture ?? { FrozenSystemImage.capture(rect: $0, options: .optionOnScreenBelowWindow, windowID: $1) }
        // Tests injecting a mock sampling backend must never trigger real screen capture.
        self.captureBackground = captureBackground ?? capture ?? { FrozenSystemImage.capture(rect: $0, options: .optionOnScreenBelowWindow, windowID: $1) }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })
        let displayFrame = screen?.frame ?? rect
        screenFrame = displayFrame
        previewScreen = screen?.visibleFrame ?? rect
        let screenNumber = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        captureRegion = screenNumber.map { .init(displayID: $0.uint32Value, viewport: rect, displayFrame: displayFrame) }
        self.makeFrameSource = makeFrameSource ?? (capture == nil ? { ScreenshotScrollScreenStream(region: $0, excludedWindows: $1) } : nil)
        let border = NSPanel(contentRect: screenFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        border.title = L10n.text("scrollingScreenshotArea"); border.isReleasedWhenClosed = false
        border.level = ScreenshotPresentation.overlayLevel; border.isOpaque = false; border.backgroundColor = ThemePalette.clear
        border.hasShadow = false; border.hidesOnDeactivate = false; border.ignoresMouseEvents = true; border.animationBehavior = .none
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        border.contentView = ScreenshotScrollBorder(frame: CGRect(origin: .zero, size: screenFrame.size), rect: rect.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY))
        super.init(window: border)
        border.delegate = self
        toolbarPanel.title = L10n.text("scrollingScreenshotToolbar"); statusPanel.title = L10n.text("scrollingScreenshotStatus"); previewPanel.title = L10n.text("liveScrollingScreenshotPreview")
        for panel in [toolbarPanel, statusPanel, previewPanel] {
            panel.isReleasedWhenClosed = false; panel.animationBehavior = .none; panel.becomesKeyOnlyIfNeeded = true
            panel.isOpaque = false; panel.backgroundColor = ThemePalette.clear
            panel.hasShadow = false; panel.hidesOnDeactivate = false; panel.level = NSWindow.Level(rawValue: border.level.rawValue+1)
            panel.collectionBehavior = border.collectionBehavior
            border.addChildWindow(panel, ordered: .above)
        }
        toolbarPanel.installToolbarShadow()
        statusPanel.installToolbarShadow()
        for (symbol, title, action) in [
            ("square.and.pencil", L10n.text("editScrollingScreenshot"), #selector(editImage)), ("arrow.counterclockwise", L10n.text("resetScrollingScreenshot"), #selector(resetCapture)),
            ("text.viewfinder", L10n.text("recognizeText"), #selector(ocrImage)), ("square.and.arrow.down", L10n.text("saveScreenshot"), #selector(saveImage)),
            ("square.and.arrow.up", L10n.text("share"), #selector(shareImage(_:))), ("pin", L10n.text("pinImage"), #selector(pinImage)), ("xmark", L10n.text("exitScrollingScreenshot"), #selector(cancelCapture)),
            ("checkmark", L10n.text("capture.finishAndCopy"), #selector(copyImage))
        ] {
            let button = ScreenshotToolbarButton(symbol: symbol, title: title, target: self, action: action)
            if action != #selector(cancelCapture) { outputButtons.append(button) }
            toolbar.primary.addArrangedSubview(button)
            let kind:ScreenshotToolbarAction=action == #selector(editImage) ? .edit:action == #selector(resetCapture) ? .reset:action == #selector(ocrImage) ? .ocr:action == #selector(saveImage) ? .save:action == #selector(shareImage(_:)) ? .share:action == #selector(pinImage) ? .pin:action == #selector(cancelCapture) ? .cancel:.copy
            actionButtons[kind]=button
        }
        let drag = dragButton
        drag.onDragBegan = { [weak self] in
            guard let self else { return }
            let frame = self.toolbarPanel.frame
            self.toolbarDragStart = CGPoint(x: frame.minX, y: frame.maxY)
        }
        drag.onDrag = { [weak self] delta in
            guard let self, let start = self.toolbarDragStart else { return }
            self.manualToolbarTopLeft = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
            self.positionToolbar()
            self.positionPreview()
        }
        drag.onDragEnded = { [weak self] in self?.toolbarDragStart = nil }
        toolbar.addDeliverySlot()
        toolbar.primary.addArrangedSubview(drag);actionButtons[.drag]=drag
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        progress.widthAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true
        progress.heightAnchor.constraint(equalToConstant: Design.Icon.action).isActive = true
        statusLabel.font = Design.Text.note.nsFont
        statusLabel.setAccessibilityLabel(L10n.text("scrollingScreenshotStatus"))
        statusLabel.alignment = .center
        toolbar.options.addArrangedSubview(statusLabel)
        statusLabel.lineBreakMode = .byTruncatingTail
        toolbar.fitVisibleContent(maximumOptionsWidth: previewScreen.width - Design.Space.s*2)
        if let statusBar = toolbar.optionsSurface {
            toolbar.removeArrangedSubview(statusBar); statusBar.removeFromSuperview()
            statusPanel.contentView = statusBar; statusPanel.setContentSize(statusBar.fittingSize)
        }
        statusPanel.ignoresMouseEvents = true
        toolbarPanel.contentView = toolbar; toolbarPanel.setContentSize(toolbar.fittingSize)
        preview.focusRingType = .none; previewScroll.focusRingType = .none
        preview.setAccessibilityElement(true)
        preview.setAccessibilityRole(.image)
        preview.setAccessibilityLabel(L10n.text("fullStitchedScreenshot"))
        let surface = ScreenshotToolbarSurface(cornerRadius: 0)
        previewScroll.documentView = preview
        previewScroll.hasVerticalScroller = true; previewScroll.autohidesScrollers = true
        previewScroll.drawsBackground = false; OverlayScrollerPolicy.configure(previewScroll)
        previewScroll.setAccessibilityLabel(L10n.text("scrollingScreenshotPreviewScrollToViewIt"))
        previewScroll.translatesAutoresizingMaskIntoConstraints = false; surface.addSubview(previewScroll)
        NSLayoutConstraint.activate([
            previewScroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: Design.Space.s),
            previewScroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -Design.Space.s),
            previewScroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: Design.Space.s),
            previewScroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -Design.Space.s)
        ])
        previewPanel.contentView = surface; previewPanel.ignoresMouseEvents = false
        ThemeManager.shared.register(self)
        previewPanel.setFrame(.zero, display: false)
        updateToolbar()
        toolbarObserver=NotificationCenter.default.addObserver(forName:ScreenshotToolbarPreferences.changed,object:self.toolbarPreferences,queue:.main){[weak self] _ in MainActor.assumeIsolated{self?.updateToolbar()}}
        trace?.record(.started,generation:generation,rect:rect)
    }
    required init?(coder: NSCoder) { nil }
    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        toolbarPanel.orderFrontRegardless()
        statusPanel.orderFrontRegardless()
        if !previewPanel.frame.isEmpty { previewPanel.orderFrontRegardless() }
        if !schedulesSamples && !stopped {
            schedulesSamples = true
            globalMonitor = events.addGlobal(matching: .scrollWheel) { [weak self] event in self?.wheel(event) }
            // Keep focus in the target app; this monitor handles only cancellation and runs no tool shortcuts.
            escapeMonitor = events.addGlobal(matching: .keyDown) { [weak self] event in
                _ = self?.cancelOnEscape(event)
            }
            localMonitor = events.addLocal(matching: [.scrollWheel, .keyDown]) { [weak self] event in
                if event.type == .scrollWheel { self?.wheel(event) }
                else if let self {
                    if self.cancelOnEscape(event) { return nil }
                    if event.window === self.toolbarPanel, self.performShortcut(event) {return nil}
                }
                return event
            }
            if let captureRegion, let makeFrameSource, let window {
                let captureWindows = [window, toolbarPanel, statusPanel, previewPanel]
                    + [toolbarPanel, statusPanel].flatMap { $0.childWindows ?? [] }
                let exclusions = Set(captureWindows.map { CGWindowID(clamping: $0.windowNumber) })
                startStream(makeFrameSource(captureRegion, exclusions))
            } else {
                scheduleNextSample(after: ScreenshotScrollPolicy.sampleInterval)
            }
        }
    }
    private func cancelOnEscape(_ event: NSEvent) -> Bool {
        guard !stopped, !sharingServiceActive, event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              NSApp.modalWindow == nil, window?.attachedSheet == nil, toolbarPanel.attachedSheet == nil else { return false }
        close()
        return true
    }
    func refreshInterfaceLanguage() {
        window?.title = L10n.text("scrollingScreenshotArea")
        toolbarPanel.title = L10n.text("scrollingScreenshotToolbar")
        statusPanel.title = L10n.text("scrollingScreenshotStatus")
        previewPanel.title = L10n.text("liveScrollingScreenshotPreview")
        statusLabel.setAccessibilityLabel(L10n.text("scrollingScreenshotStatus"))
        preview.setAccessibilityLabel(L10n.text("fullStitchedScreenshot"))
        previewScroll.setAccessibilityLabel(L10n.text("scrollingScreenshotPreviewScrollToViewIt"))
        statusLabel.stringValue = statusMessage.text
        dragButton.updateLocalizedLabel(L10n.text("dragToolbar"))
        toolbar.deliveryButtons.refresh()
        updateToolbar()
    }

    private func updateToolbar() {
        for (action,button) in actionButtons {
            button.isHidden = !toolbarPreferences.item(action).visible
            let title: String
            switch action {
            case .copy: title = L10n.text("capture.finishAndCopy")
            case .edit: title = L10n.text("editScrollingScreenshot")
            case .cancel: title = L10n.text("exitScrollingScreenshot")
            default: title = action.title
            }
            let key = toolbarPreferences.hint(action)
            if button.title != title {
                let imagePosition = button.imagePosition
                button.title = title
                button.imagePosition = imagePosition
            }
            button.updateLocalizedLabel(title, toolTip: key.isEmpty ? title : L10n.format("shortcutHint", title, key))
        }
        resizeToolbarAndPositionPanels()
    }
    @discardableResult func performShortcut(_ event:NSEvent)->Bool {
        guard let action=toolbarPreferences.action(for:event,context:.longCapture) else{return false}
        if event.isARepeat {return true}
        switch action {
        case .edit:editImage()
        case .reset:resetCapture()
        case .ocr:ocrImage()
        case .share:if let button=actionButtons[.share] {shareImage(button)}
        case .save:saveImage()
        case .pin:pinImage()
        case .copy:copyImage()
        case .cancel:cancelCapture()
        default:return false
        }
        return true
    }
    private(set) var scheduledSampleDelays: [TimeInterval] = []
    private func scheduleNextSample(after delay: TimeInterval) {
        guard schedulesSamples,!collectionPaused,!stopped else { return }
        if scheduledSampleDelays.count < 32 { scheduledSampleDelays.append(delay) }
        timer?.invalidate()
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.timer = nil; self?.tick() }
        }
        timer = next
        // Keep sampling active even when the main RunLoop enters tracking mode during tool menus or preview drags.
        RunLoop.main.add(next, forMode: .common)
    }
    private func resizeToolbarAndPositionPanels() {
        let maximumWidth = previewScreen.width - Design.Space.s * 2
        toolbar.fitVisibleContent(maximumOptionsWidth: maximumWidth, maximumPrimaryWidth: maximumWidth)
        toolbarPanel.setContentSize(toolbar.fittingSize)
        toolbar.layoutSubtreeIfNeeded()
        toolbar.updateShadow()
        positionToolbar()
        positionStatus()
        positionPreview()
    }

    private func positionToolbar() {
        let size = toolbarPanel.frame.size
        let origin: CGPoint
        if let topLeft = manualToolbarTopLeft {
            origin = CGPoint(x: topLeft.x, y: topLeft.y - size.height)
        } else {
            let x = rect.maxX - size.width
            let below = rect.minY - size.height - Design.Space.s
            let above = rect.maxY + Design.Space.s
            origin = CGPoint(x: x, y: below >= screenFrame.minY ? below : above)
        }
        let clamped = ScreenshotScrollLayout.clamped(origin, size: size, to: screenFrame)
        toolbarPanel.setFrameOrigin(clamped)
        if manualToolbarTopLeft != nil {
            manualToolbarTopLeft = CGPoint(x: clamped.x, y: clamped.y + size.height)
        }
    }

    private func positionStatus() {
        guard let content = statusPanel.contentView else { return }
        statusPanel.setContentSize(content.fittingSize)
        let frame = ScreenshotScrollLayout.statusRect(size: statusPanel.frame.size, selection: rect, screen: previewScreen)
        statusPanel.setFrameOrigin(frame.origin)
        let radius = (content as? ScreenshotToolbarSurface)?.cornerRadius ?? Design.ScreenshotEditor.sizeToolbarRadius
        statusPanel.updateToolbarShadow(bars: [ScreenshotToolbarShadowBar(frame: content.convert(content.bounds, to: nil), cornerRadius: radius)])
    }
    private var pointerIsOverPreview: Bool { previewPanel.isVisible && previewPanel.frame.contains(NSEvent.mouseLocation) }
    func wheel(_ event: NSEvent) {
        guard !stopped,!collectionPaused, event.window !== previewPanel, rect.contains(NSEvent.mouseLocation), !pointerIsOverPreview else { return }
        if event.deltaY != 0 { directionHint = event.deltaY < 0 ? 1 : -1 }
        trace?.record(.wheel,generation:generation,wheelDeltaY:event.deltaY)
        let wasIdle = Date().timeIntervalSince(lastActivity) >= ScreenshotScrollPolicy.activityTimeout
        lastActivity = Date()
        if wasIdle, schedulesSamples, streamBuffer == nil, timer == nil { sample() }
    }
    private func startStream(_ source: any ScreenshotScrollFrameSource) {
        let buffer = ScreenshotScrollFrameBuffer(trace: trace)
        streamBuffer = buffer
        streamTask = Task { [weak self] in
            do {
                try await source.start(deliveringTo: buffer)
                for await _ in buffer.updates {
                    while !Task.isCancelled, let frame = buffer.pop() {
                        await self?.consumeStreamFrame(frame)
                    }
                }
            } catch {
                buffer.finish(discard: true, failed: true)
            }
            await source.stop()
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.streamBuffer = nil
            self.streamTask = nil
            if buffer.failed { self.trace?.record(.streamFailed, generation: self.generation) }
            // Always take a baseline on a backend change, even if the wheel is idle.
            self.sample()
        }
    }

    private func consumeStreamFrame(_ frame: ScreenshotScrollCapturedFrame) async {
        guard !cleanedUp, !collectionPaused else { return }
        sequence += 1
        let frameID = sequence, token = generation, image = frame.image
        let processor = self.processor, trace = self.trace
        trace?.record(.sampleStarted, sequence: frameID, generation: token)
        do {
            let update = try await processor.consume(image, direction: directionHint)
            guard !Task.isCancelled, generation == token else {
                trace?.record(.discarded, sequence: frameID, generation: token)
                return
            }
            didProcessFrame(frame, id: frameID, token: token, update: update)
            if !stopped, !collectionPaused {
                present(update, frameHeight: image.height, received: frame.time, id: frameID)
            }
        } catch {
            trace?.record(.discarded, sequence: frameID, generation: token)
            if !Task.isCancelled, generation == token, !stopped, !collectionPaused {
                setStatus(.key("couldNotProcessTheCurrentFrameThe"), error: true)
            }
        }
    }

    func tick() {
        guard !stopped, !collectionPaused, streamBuffer == nil else { return }
        if sequence == 0 || Date().timeIntervalSince(lastActivity) < ScreenshotScrollPolicy.activityTimeout {
            sample()
        }
    }
    private func capturedFrame() -> CGImage? {
        guard let window, rect.width > 0 else { return nil }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let quartz = CGRect(x: rect.minX, y: primaryTop-rect.maxY, width: rect.width, height: rect.height)
        return capture(quartz, CGWindowID(window.windowNumber))
    }
    func sample() {
        guard !stopped,!collectionPaused, streamBuffer == nil, sampling == nil else { return }
        timer?.invalidate(); timer = nil
        sequence += 1
        let frameID = sequence, started = ProcessInfo.processInfo.systemUptime
        trace?.record(.sampleStarted,sequence:frameID,generation:generation)
        guard let image = capturedFrame() else {
            trace?.record(.captureFailed,sequence:frameID,generation:generation)
            setStatus(.key("couldNotSampleTheAreaCheckScreen"), error: true)
            scheduleNextSample(after: ScreenshotScrollPolicy.delayUntilNextSample(elapsed: ProcessInfo.processInfo.systemUptime-started))
            return
        }
        let token = generation, processor = processor, direction = directionHint, trace = trace
        sampling = Task { [weak self] in
            do {
                let update = try await processor.consume(image, direction: direction)
                guard let self, self.generation == token, !Task.isCancelled else {
                    trace?.record(.discarded, sequence: frameID, generation: token); return
                }
                self.didProcessFrame(.init(image: image, time: started), id: frameID, token: token, update: update)
                if !self.collectionPaused, !self.stopped {
                    self.present(update, frameHeight: image.height, received: started, id: frameID)
                }
            } catch {
                trace?.record(.discarded, sequence: frameID, generation: token)
                guard let self, self.generation == token, !Task.isCancelled else { return }
                if !self.collectionPaused, !self.stopped {
                    self.setStatus(.key("couldNotProcessTheCurrentFrameThe"), error: true)
                }
            }
            guard let self else { return }
            self.sampling = nil
            self.scheduleNextSample(after: ScreenshotScrollPolicy.delayUntilNextSample(elapsed: ProcessInfo.processInfo.systemUptime - started))
        }
    }

    private func didProcessFrame(_ frame: ScreenshotScrollCapturedFrame, id: Int, token: UUID, update: ScreenshotScrollUpdate) {
        if update.info.reason == .initial { scale = CGFloat(frame.image.width) / rect.width }
        trace?.record(.sampleFinished, sequence: id, generation: token, pixelWidth: frame.image.width, pixelHeight: frame.image.height,
                      scale: Double(scale), elapsedMS: (ProcessInfo.processInfo.systemUptime - frame.time) * 1000, match: update.info)
    }

    private func present(_ update: ScreenshotScrollUpdate, frameHeight: Int, received: TimeInterval, id: Int) {
        let info = update.info
        let total = frameHeight + info.upper - info.lower
        if let content = update.preview {
            preview.content = content
            positionPreview()
        }
        switch update.result {
        case .noMatch, .limitReached: preview.viewport = nil
        default:
            preview.viewport = CGRect(x: 0, y: CGFloat(info.position - info.lower) / CGFloat(total),
                                      width: 1, height: CGFloat(frameHeight) / CGFloat(total))
        }
        if update.preview != nil || update.result == .movedWithinRange {
            followViewport(info, frameHeight: frameHeight)
            preview.recordNextDraw(sequence: id, generation: generation, received: received, trace: trace)
        }

        switch update.result {
        case .addedPixels:
            clearRecovery()
            guard let size = update.preview?.size else { return }
            setStatus(.key("stitchedPixelDimensions", .text(String(Int(size.width))), .text(String(total))))
        case .movedWithinRange:
            clearRecovery()
            setStatus(.key("thisAreaIsAlreadyCapturedKeepScrolling"))
        case .noMatch:
            if !needsRecovery {
                needsRecovery = true
                setStatus(.key("findingTheOverlapYourCaptureIsSafe"))
                recoveryNotice = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(ScreenshotScrollPolicy.failureNoticeDelay))
                    guard !Task.isCancelled, let self, !self.stopped, self.needsRecovery,
                          self.statusMessage == .key("findingTheOverlapYourCaptureIsSafe") else { return }
                    self.setStatus(.key("noOverlapFoundReturnToACaptured"))
                }
            }
        case .limitReached:
            clearRecovery()
            reachCaptureLimit(info.reason == .heightLimit ? "reachedMaximumScrollingScreenshotHeight" : "reachedMaximumScrollingScreenshotPixels",
                              width: Int(preview.content?.size.width ?? 0), height: total)
        case .unchanged:
            // Scroll events reach the target app asynchronously; an unchanged frame does not imply reaching the document end.
            if needsRecovery {
                clearRecovery()
                setStatus(.key("foundTheSeamYouCanContinueScrolling"))
            }
        }
    }

    private func reachCaptureLimit(_ key: String, width: Int, height: Int) {
        captureLimitReached = true
        streamBuffer?.setPaused(true)
        timer?.invalidate(); timer = nil
        setStatus(.key(key, .text(String(width)), .text(String(height))))
    }

    private func clearRecovery() {
        needsRecovery = false
        recoveryNotice?.cancel()
        recoveryNotice = nil
    }

    private func followViewport(_ info: ScreenshotScrollMatchInfo, frameHeight: Int) {
        let maximum = max(0,preview.frame.height-previewScroll.contentSize.height)
        let y: CGFloat
        switch info.reason {
        case .extendedTop,.initial: y = 0
        case .extendedBottom: y = maximum
        case .withinRange where info.displacement != 0 || info.reference == .collectedViewport:
            let total = CGFloat(frameHeight+info.upper-info.lower)
            y = (CGFloat(info.position-info.lower)+CGFloat(frameHeight)/2)/max(1,total)*preview.frame.height-previewScroll.contentSize.height/2
        default: return // Do not repeatedly snap the user back to the end on idle frames while browsing the preview.
        }
        previewScroll.contentView.scroll(to:CGPoint(x:0,y:min(max(0,y),maximum)))
        previewScroll.reflectScrolledClipView(previewScroll.contentView)
    }
    private func positionPreview() {
        guard let content = preview.content,
              let space = ScreenshotScrollLayout.previewSpace(outside: rect, screen: screenFrame, visibleScreen: previewScreen,
                                                              avoiding: toolbarPanel.frame, alsoAvoiding: statusPanel.frame),
              let frame = ScreenshotScrollLayout.previewRect(imageSize:content.size,within:space,beside:rect) else {
            previewPanel.orderOut(nil); return
        }
        let previousY = previewScroll.contentView.bounds.minY
        if previewPanel.frame != frame {
            previewPanel.setFrame(frame, display: false)
            previewPanel.contentView?.layoutSubtreeIfNeeded()
        }
        let width = max(1,frame.width-Design.Space.s*2)
        let documentFrame = CGRect(x: 0, y: 0, width: width, height: width * content.size.height / content.size.width)
        if preview.frame != documentFrame { preview.frame = documentFrame }
        previewScroll.contentView.scroll(to:CGPoint(x:0,y:min(previousY,max(0,preview.frame.height-previewScroll.contentSize.height))))
        if previewPanel.parent !== window,let window { window.addChildWindow(previewPanel,ordered:.above) }
        if window?.isVisible == true, !previewPanel.isVisible { previewPanel.orderFrontRegardless() }
    }
    private var palette = ThemePalette.system
    private var statusIsError = false

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        statusLabel.textColor = statusIsError ? palette.error : palette.ink
    }

    private var statusMessage = LocalizedMessage.key("scrollUpOrDownInsideTheSelection")

    private func setStatus(_ message: LocalizedMessage, error: Bool = false) {
        guard message != statusMessage || error != statusIsError else { return }
        statusMessage = message
        statusIsError = error
        statusLabel.stringValue = message.text
        statusLabel.textColor = error ? palette.error : palette.ink
        resizeToolbarAndPositionPanels()
    }
    @objc func resetCapture() {
        guard !stopped, !choosingSaveFile else { return }
        generation = UUID(); sharingTask?.cancel();sharingTask=nil;directionHint = 0; sampling?.cancel(); sampling = nil
        trace?.record(.reset,generation:generation)
        processor = ScreenshotScrollProcessor(); clearRecovery()
        captureLimitReached = false; streamBuffer?.setPaused(sharingServiceActive)
        preview.content = nil; preview.viewport = nil; lastActivity = .distantPast; setStatus(.key("captureResetStitchingWillStartFromThe"))
        if let streamBuffer { streamBuffer.restartFromLatest() } else { sample() }
    }
    @objc private func shareImage(_ sender:NSButton) {
        guard !stopped, sharingTask == nil, !sharingServiceActive, !choosingSaveFile else { return }
        let token=generation,processor=processor
        sharingTask=Task { [weak self,weak sender] in
            let content=await processor.snapshot()
            guard let self,!self.stopped,!Task.isCancelled,self.generation == token else{return}
            self.sharingTask=nil
            if let content,let sender {
                let output=ScreenshotBandImage(content, scale: self.scale).makeImage()
                ScreenshotSharingSession.present(output,from:sender,current:&self.sharing,activityChanged:{ [weak self] active in self?.setSharingServiceActive(active) },serviceChosen:{ [weak self] in
                    guard let self,!self.stopped else{return}
                    self.delivered=true;self.playCompletionSound();self.close()
                })
            }
        }
    }
    func setSharingServiceActive(_ active:Bool) {
        guard !stopped else{return}
        sharingServiceActive=active
        streamBuffer?.setPaused(active || captureLimitReached)
        if active { timer?.invalidate(); timer = nil }
        else { lastActivity = .distantPast; directionHint = 0 }
    }
    func configureDelivery(_ targets: [ScreenshotDeliveryTarget], coordinator: ScreenshotDeliveryCoordinator) {
        toolbar.deliveryButtons.setTargets(targets) { [weak self, weak coordinator] target, button in
            guard let self, let coordinator, !self.stopped, !self.sharingServiceActive else { return }
            self.finish(.deliver(coordinator.begin(target, from: button)))
        }
        updateToolbar()
    }

    @objc private func editImage() { finish(.edit) }
    @objc private func copyImage() { finish(.copy) }
    /// With a fixed save folder the capture saves at once; otherwise its own save panel asks first while capture pauses,
    /// so cancelling returns to the running capture, as sharing does.
    @objc private func saveImage() {
        guard !stopped, !sharingServiceActive else { return }
        if saveDestination().folder != nil { finish(.save); return }
        let previous = NSWorkspace.shared.frontmostApplication
        let lowered = [window, toolbarPanel, statusPanel, previewPanel].compactMap { $0 }.map { ($0, $0.level) }
        setSharingServiceActive(true)
        choosingSaveFile = true
        lowered.forEach { $0.0.level = .normal }
        dismissSavePanel = chooseSaveFile(saveDestination().format) { [weak self] url in
            guard let self, self.choosingSaveFile else { return }
            self.choosingSaveFile = false
            self.dismissSavePanel = nil
            lowered.forEach { $0.0.level = $0.1 }
            if let url {
                self.finish(.saveTo(url))
            } else {
                self.setSharingServiceActive(false)
                if let previous, previous != NSRunningApplication.current { previous.activate() }
            }
        }
    }
    /// The fixed save folder (nil asks every time) and format, read when the capture saves.
    var saveDestination: () -> (folder: URL?, format: ScreenshotSaveFormat) = {
        let preferences = ScreenshotSavePreferences(defaults: .standard)
        return (preferences.directory, preferences.format)
    }
    /// Shows the save panel and reports the chosen file, or nil when cancelled; returns a way to dismiss the panel.
    /// A cancel is reported only once the panel has left the screen: the capture stream does not exclude it, so
    /// resuming during its closing animation would stitch the panel into the image.
    var chooseSaveFile: (ScreenshotSaveFormat, @escaping (URL?) -> Void) -> () -> Void = { format, chosen in
        let panel = ScreenshotSaving.makePanel(parent: nil, format: format)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            let window = CGWindowID(clamping: max(0, panel.windowNumber))
            if response == .OK { chosen(panel.url) } else { ScreenshotScrollWindowController.afterLeavingScreen(window) { chosen(nil) } }
        }
        return { panel.cancel(nil) }
    }
    /// Runs `body` once the window is no longer composited on screen, plus one display refresh, waiting at most a second.
    static func afterLeavingScreen(_ window: CGWindowID, _ body: @escaping @MainActor () -> Void) {
        let deadline = Date().addingTimeInterval(1)
        func check() {
            let info = window == 0 ? [] : (CGWindowListCopyWindowInfo([.optionIncludingWindow], window) as? [[String: Any]] ?? [])
            let visible = info.contains { ($0[kCGWindowIsOnscreen as String] as? Bool) == true }
            if visible, Date() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { MainActor.assumeIsolated { check() } }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { MainActor.assumeIsolated { body() } }
            }
        }
        check()
    }
    private var choosingSaveFile = false
    private var dismissSavePanel: (() -> Void)?
    @objc private func ocrImage() { finish(.ocr) }
    @objc private func pinImage() { finish(.pin) }
    private func finish(_ action: ScreenshotScrollAction) {
        guard !stopped, !choosingSaveFile else { return }
        stopped = true; outputAction = action; removeInputs()
        if action.outputsWithoutEditor { concealInterface() }
        toolbar.deliveryButtons.setBusy(true)
        toolbar.options.insertArrangedSubview(progress, at: 0)
        progress.startAnimation(nil); setStatus(.key("finishingScrollingScreenshot")); outputButtons.forEach { $0.isEnabled = false }
        let token = generation, processor = processor, inFlight = sampling, stream = streamTask, buffer = streamBuffer
        finishing = Task { [weak self] in
            if let buffer {
                // Give the compositor time to send the viewport following the final input event.
                try? await Task.sleep(for: .milliseconds(34))
                buffer.finish()
                await stream?.value
            }
            await inFlight?.value
            let needsFinalCapture: Bool
            if let buffer, !buffer.failed {
                needsFinalCapture = await processor.isEmpty
            } else {
                needsFinalCapture = true
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            if needsFinalCapture, let frame = self.capturedFrame() {
                self.sequence += 1
                let frameID = self.sequence, started = ProcessInfo.processInfo.systemUptime
                self.trace?.record(.sampleStarted,sequence:frameID,generation:token)
                do {
                    let update = try await processor.consume(frame, direction: self.directionHint)
                    guard !Task.isCancelled,self.generation == token else { self.trace?.record(.discarded,sequence:frameID,generation:token); return }
                    self.didProcessFrame(.init(image: frame, time: started), id: frameID, token: token, update: update)
                } catch { self.trace?.record(.discarded,sequence:frameID,generation:token) }
            }
            guard !Task.isCancelled else { return }
            let content = await processor.finish()
            guard !Task.isCancelled, self.generation == token else { return }
            self.progress.stopAnimation(nil)
            self.toolbar.options.removeArrangedSubview(self.progress); self.progress.removeFromSuperview()
            if let content {
                if !action.outputsWithoutEditor, let window = self.window {
                    let quartz = CGRect(x: self.screenFrame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0)-self.screenFrame.maxY, width: self.screenFrame.width, height: self.screenFrame.height)
                    if let background = self.captureBackground(quartz, CGWindowID(window.windowNumber)) { self.backgroundFrame = .init(screenFrame: self.screenFrame, image: background) }
                }
                self.trace?.record(.finished,generation:token,pixelWidth:Int(content.size.width),pixelHeight:Int(content.size.height))
                await self.trace?.flushed()
                guard !Task.isCancelled,self.generation == token else { return }
                self.delivered = true
                self.preview.content = nil
                self.completed(ScreenshotBandImage(content, scale: self.scale).makeImage())
                self.close()
                if action.outputsWithoutEditor { Self.advanceEventLoop() }
            } else {
                if case .deliver(let request) = action { request.cancel() }
                if self.interfaceConcealed {
                    let present = self.presentUnavailableScreenshot
                    self.close()
                    present()
                } else {
                    self.setStatus(.key("noScreenshotIsAvailableExitAndSelect"), error: true)
                }
            }
        }
    }
    @objc private func cancelCapture() { close() }
    private func concealInterface() {
        interfaceConcealed = true
        for panel in [toolbarPanel, statusPanel, previewPanel] { panel.orderOut(nil) }
        window?.orderOut(nil)
        CATransaction.flush()
    }
    /// After a direct output Seven shows no window, so no further event arrives to end the event loop iteration that
    /// still references the closed capture panels and their full-screen backing stores. Queue one windowless event
    /// behind any pending input so that iteration finishes and releases them. The event is posted from the main queue
    /// so it follows the deferred release of this controller that closing scheduled; an event handled while the
    /// controller still lives would autorelease its panels into the next iteration's pool instead.
    private static func advanceEventLoop() {
        DispatchQueue.main.async { MainActor.assumeIsolated { postWindowlessEvent() } }
    }
    private static func postWindowlessEvent() {
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                             context: nil, subtype: 0, data1: 0, data2: 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }
    private static func presentUnavailableScreenshotAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("noScreenshotIsAvailableExitAndSelect")
        alert.addButton(withTitle: L10n.text("ok"))
        AppAlert.runModal(alert)
    }
    override func close() { cleanUp(); super.close() }
    func windowWillClose(_ notification: Notification) { cleanUp() }
    private func cleanUp() {
        guard !cleanedUp else { return }
        cleanedUp = true
        if !delivered {
            if case .deliver(let request) = outputAction { request.cancel() }
            trace?.record(.cancelled,generation:generation)
        }
        stopped = true; generation = UUID(); removeInputs(); clearRecovery()
        preview.content = nil; preview.viewport = nil
        processor = ScreenshotScrollProcessor()
        streamBuffer?.finish(discard: true); streamBuffer = nil
        streamTask?.cancel(); streamTask = nil
        if let toolbarObserver {NotificationCenter.default.removeObserver(toolbarObserver);self.toolbarObserver=nil}
        sharingTask?.cancel();sharingTask=nil;sampling?.cancel(); finishing?.cancel(); sampling = nil; finishing = nil
        choosingSaveFile = false
        if let dismissSavePanel { self.dismissSavePanel = nil; dismissSavePanel() }
        for panel in [toolbarPanel, statusPanel, previewPanel] { window?.removeChildWindow(panel); panel.close() }
    }
    private func removeInputs() {
        schedulesSamples = false
        timer?.invalidate(); timer = nil
        if let globalMonitor { events.remove(globalMonitor); self.globalMonitor = nil }
        if let escapeMonitor { events.remove(escapeMonitor); self.escapeMonitor = nil }
        if let localMonitor { events.remove(localMonitor); self.localMonitor = nil }
    }
}

/// Prefer placing outside the selection; if the minimum width does not fit, tuck against the inner edge while staying on-screen and clear of the toolbar.
enum ScreenshotScrollLayout {
    static func clamped(_ point:CGPoint,size:CGSize,to screen:CGRect)->CGPoint {
        let m = Design.Space.s
        return CGPoint(x:min(max(point.x,screen.minX+m),max(screen.minX+m,screen.maxX-size.width-m)),
                       y:min(max(point.y,screen.minY+m),max(screen.minY+m,screen.maxY-size.height-m)))
    }
    /// Matches the standard screenshot size bar position: prefer above the selection's top-left, moving inside the top-left corner when space is tight.
    static func statusRect(size: CGSize, selection: CGRect, screen: CGRect) -> CGRect {
        let margin = Design.Space.s
        let above = selection.maxY + margin
        let y = above + size.height <= screen.maxY - margin ? above : selection.maxY - size.height - margin
        return CGRect(origin: clamped(CGPoint(x: selection.minX, y: y), size: size, to: screen), size: size)
    }
    private static func pieces(in area:CGRect,avoiding toolbar:CGRect)->[CGRect] {
        guard !area.isNull,!area.isEmpty else { return [] }
        let m = Design.Space.s,hit = toolbar.insetBy(dx:-m,dy:-m).intersection(area)
        if toolbar.isEmpty || hit.isNull { return [area] }
        return [
            CGRect(x:area.minX,y:hit.maxY,width:area.width,height:max(0,area.maxY-hit.maxY)),
            CGRect(x:area.minX,y:area.minY,width:area.width,height:max(0,hit.minY-area.minY)),
            CGRect(x:area.minX,y:area.minY,width:max(0,hit.minX-area.minX),height:area.height),
            CGRect(x:hit.maxX,y:area.minY,width:max(0,area.maxX-hit.maxX),height:area.height)
        ]
    }
    static func previewSpace(outside rect: CGRect, screen: CGRect, visibleScreen: CGRect,
                             avoiding toolbar: CGRect = .zero, alsoAvoiding status: CGRect = .zero) -> CGRect? {
        let margin = Design.Space.s
        let safe = visibleScreen.insetBy(dx: margin, dy: margin)
        let minimumWidth = Design.ScreenshotScroll.minimumPreviewWidth + 2 * margin
        let maximumWidth = Design.ScreenshotScroll.previewWidth + 2 * margin
        let maximumHeight = max(rect.height, Design.ScreenshotScroll.previewHeight + 2 * margin)
        func fitting(_ area: CGRect) -> [CGRect] {
            pieces(in: area, avoiding: toolbar).flatMap { pieces(in: $0, avoiding: status) }.filter {
                $0.width >= minimumWidth && $0.height >= Design.ScreenshotScroll.minimumPreviewSpace
            }
        }

        // Grow the right-side preview down from the selection's top, within the full display vertically.
        let rightTop = min(rect.maxY, screen.maxY)
        let rightX = max(rect.maxX + margin, safe.minX)
        let rightHeight = min(maximumHeight, max(0, rightTop - screen.minY))
        let rightSlot = CGRect(x: rightX, y: rightTop - rightHeight, width: max(0, safe.maxX - rightX), height: rightHeight)
        let aligned = fitting(rightSlot).filter { $0.maxY == rightSlot.maxY }.map { area in
            CGRect(x: area.minX, y: area.minY, width: min(area.width, maximumWidth), height: area.height)
        }
        if let right = aligned.max(by: { $0.width * $0.height < $1.width * $1.height }) { return right }

        let slots = [
            CGRect(x: safe.minX, y: safe.minY, width: max(0, rect.minX - margin - safe.minX), height: safe.height),
            CGRect(x: safe.minX, y: rect.maxY + margin, width: safe.width, height: max(0, safe.maxY - rect.maxY - margin)),
            CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: max(0, rect.minY - margin - safe.minY))
        ]
        var options: [CGRect] = []
        for (index, slot) in slots.enumerated() {
            for area in fitting(slot.intersection(safe)).sorted(by: { $0.width * $0.height > $1.width * $1.height }) {
                let width = min(area.width, maximumWidth)
                let height = min(area.height, maximumHeight)
                let x = index == 0 ? area.maxX - width : min(max(rect.maxX - width, area.minX), area.maxX - width)
                let y = min(max(rect.maxY - height, area.minY), area.maxY - height)
                let candidate = CGRect(x: x, y: y, width: width, height: height)
                if width == maximumWidth && height == maximumHeight { return candidate }
                options.append(candidate)
            }
        }
        if let outside = options.max(by: { $0.width * $0.height < $1.width * $1.height }) { return outside }
        // Allow overflowing the selection edge when narrower than 160pt while maintaining the minimum width and clamping to the current screen.
        let inside = fitting(rect.intersection(safe).insetBy(dx: margin, dy: margin))
        let fallback = inside.isEmpty ? fitting(safe) : inside
        guard let area = fallback.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        let width = min(area.width, maximumWidth)
        let height = min(area.height, maximumHeight)
        return CGRect(x: min(max(rect.maxX - width - margin, area.minX), area.maxX - width),
                      y: min(max(rect.maxY - height - margin, area.minY), area.maxY - height), width: width, height: height)
    }
    static func previewRect(imageSize:CGSize,within space:CGRect,beside rect:CGRect)->CGRect? {
        let m = Design.Space.s
        guard imageSize.width>0,imageSize.height>0,space.width>=Design.ScreenshotScroll.minimumPreviewWidth+2*m else { return nil }
        let width = min(space.width-2*m,Design.ScreenshotScroll.previewWidth)
        let height = min(space.height,width*imageSize.height/imageSize.width+2*m)
        let x = space.maxX<=rect.minX ? space.maxX-width-2*m : space.minX
        let y = min(max(rect.maxY-height,space.minY),space.maxY-height)
        return CGRect(x:x,y:y,width:width+2*m,height:height)
    }
}

final class ScreenshotScrollBorder: ThemedDrawingView {
    let rect: CGRect
    init(frame: CGRect, rect: CGRect) { self.rect = rect; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        FrozenCaptureMask.drawOverlay(in: bounds, revealing: rect)
        theme.captureAccent.setStroke()
        let path = NSBezierPath(rect:rect);path.lineWidth = Design.ScreenshotCapture.borderWidth;path.stroke()
        // The fixed capture region renders only L-shaped corner accents, with no handles, tracking areas, or resize/move interactions.
        let inside = min(Design.ScreenshotCapture.cornerInside,min(rect.width,rect.height)/2)
        let outside = Design.ScreenshotCapture.cornerOutside
        let corners = NSBezierPath()
        for (x,y,sx,sy) in [(rect.minX,rect.minY,CGFloat(1),CGFloat(1)),(rect.maxX,rect.minY,CGFloat(-1),CGFloat(1)),
                            (rect.minX,rect.maxY,CGFloat(1),CGFloat(-1)),(rect.maxX,rect.maxY,CGFloat(-1),CGFloat(-1))] {
            corners.move(to:CGPoint(x:x+sx*inside,y:y-sy*outside))
            corners.line(to:CGPoint(x:x-sx*outside,y:y-sy*outside))
            corners.line(to:CGPoint(x:x-sx*outside,y:y+sy*inside))
        }
        corners.lineWidth = Design.ScreenshotCapture.cornerWidth;corners.stroke()
    }
}
/// Normalized coordinates span the full stitched image; overlays scroll with the document and clip naturally via NSClipView.
final class ScreenshotScrollPreviewImage: NSView, ThemeApplying {
    private var palette = ThemePalette.system

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { ThemeManager.shared.register(self) }
    }

    var content: ScreenshotScrollPreviewContent? {
        didSet { if content == nil { nextDraw = nil }; needsDisplay = true }
    }
    var viewport: CGRect? { didSet { if viewport != oldValue { needsDisplay = true } } }
    private var nextDraw: (sequence: Int, generation: UUID, received: TimeInterval, trace: ScreenshotScrollTrace)?

    func recordNextDraw(sequence: Int, generation: UUID, received: TimeInterval, trace: ScreenshotScrollTrace?) {
        if let trace { nextDraw = (sequence, generation, received, trace) }
    }
    override var isFlipped: Bool { true }
    var viewportRect: CGRect? {
        guard let viewport else { return nil }
        return CGRect(x: bounds.minX + viewport.minX*bounds.width,
                      y: bounds.minY + viewport.minY*bounds.height,
                      width: viewport.width*bounds.width, height: viewport.height*bounds.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        if let content, let context = NSGraphicsContext.current?.cgContext, bounds.width > 0 {
            let scale = bounds.width / content.size.width
            context.saveGState()
            context.translateBy(x: bounds.minX, y: bounds.maxY)
            context.scaleBy(x: scale, y: -scale)
            context.interpolationQuality = .high
            content.draw(in: context, rows: ((dirtyRect.minY - bounds.minY) / scale)..<((dirtyRect.maxY - bounds.minY) / scale))
            context.restoreGState()
            if let nextDraw {
                self.nextDraw = nil
                nextDraw.trace.record(.previewPresented, sequence: nextDraw.sequence, generation: nextDraw.generation,
                                      elapsedMS: (ProcessInfo.processInfo.systemUptime - nextDraw.received) * 1000)
            }
        }
        guard let viewportRect else { return }
        let line = Design.ScreenshotScroll.viewportLineWidth
        let box = viewportRect.insetBy(dx: line, dy: line)
        guard box.width > 0, box.height > 0 else { return }
        palette.accent.setStroke()
        let border = NSBezierPath(rect: box); border.lineWidth = line; border.stroke()
        let length = min(Design.ScreenshotScroll.viewportCornerLength, min(box.width, box.height)/2)
        let corners = NSBezierPath()
        for (x,y,sx,sy) in [(box.minX,box.minY,CGFloat(1),CGFloat(1)),(box.maxX,box.minY,CGFloat(-1),CGFloat(1)),
                            (box.minX,box.maxY,CGFloat(1),CGFloat(-1)),(box.maxX,box.maxY,CGFloat(-1),CGFloat(-1))] {
            corners.move(to: CGPoint(x:x+sx*length,y:y)); corners.line(to: CGPoint(x:x,y:y))
            corners.line(to: CGPoint(x:x,y:y+sy*length))
        }
        corners.lineWidth = Design.ScreenshotScroll.viewportCornerWidth; corners.stroke()
    }
}
