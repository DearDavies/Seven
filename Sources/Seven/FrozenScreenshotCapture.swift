import AppKit
import CoreGraphics

/// Each frozen image corresponds to one display; once selection finishes, crop the source image in that display's pixel coordinates.
struct FrozenScreenshotFrame: Sendable {
    let screenFrame: CGRect
    let image: CGImage

    func croppedImage(in localRect: CGRect, independentPixels: Bool = false) -> NSImage? {
        let rect = localRect.intersection(CGRect(origin: .zero, size: screenFrame.size))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        let pixels = ScreenshotGeometry.displayRect(
            for: rect, screenSize: screenFrame.size,
            displaySpaceSize: CGSize(width: image.width, height: image.height)
        )
        guard let cropped = image.cropping(to: pixels) else { return nil }
        if independentPixels, cropped.width != image.width || cropped.height != image.height,
           let bitmap = Self.copyPixels(from: cropped) {
            let result = NSImage(cgImage: bitmap, size: rect.size)
            result.cacheMode = .never
            return result
        }
        let result = NSImage(cgImage: cropped, size: rect.size)
        result.cacheMode = .never
        return result
    }

    private static func copyPixels(from image: CGImage) -> CGImage? {
        guard let colorSpace = image.colorSpace,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: image.bitsPerComponent, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: image.bitmapInfo) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

/// Translation and OCR reuse the same region selector without exposing screenshot-only actions or mutating global preferences.
enum FrozenCapturePurpose: String {
    case screenshot, translation, ocr, scroll, record
    var isTextSelection: Bool { self == .translation || self == .ocr }
    var previousAreaKey: String { self == .screenshot ? "screenshotPreviousArea.v1" : "\(rawValue).previousArea.v1" }
    func permits(_ command: FrozenSelectionCommand) -> Bool {
        if self == .scroll || self == .record { return command != .copyColor }
        return !isTextSelection || command == .cancel || command == .previousArea
    }
}

/// Screenshot helper keys: R restores the last region, F captures full screen, and C copies the current HEX color.
enum FrozenSelectionCommand: Equatable {
    case cancel, fullScreen, previousArea, copyColor
    init?(keyCode: UInt16) {
        switch keyCode {
        case 53: self = .cancel
        case 3: self = .fullScreen
        case 15: self = .previousArea
        case 8: self = .copyColor
        default: return nil
        }
    }
}

@MainActor
protocol FrozenScreenshotCapturing {
    func freezeScreens() async throws -> [FrozenScreenshotFrame]
}

@MainActor
final class FrozenScreenshotCaptureCoordinator {
    func refreshInterfaceLanguage() {
        for panel in panels {
            panel.frozenSelectionView?.refreshInterfaceLanguage()
        }
    }

    typealias Completion = (Result<NSImage, ScreenshotTranslationError>) -> Void
    private let capture: FrozenScreenshotCapturing
    private let hasPermission: () -> Bool
    private let hasAccessibilityPermission: () -> Bool
    private let defaults: UserDefaults
    private let windowCapture: IndependentWindowCapturing
    private let windowCandidatesProvider: (() -> [FrozenWindowCandidate])?
    private var multiSelection = FrozenMultiWindowSelection()
    private var freezeTask: Task<Void, Never>?
    private var windowCaptureTask: Task<Void, Never>?
    private static let previousAreaKey = "screenshotPreviousArea.v1"
    private var purpose = FrozenCapturePurpose.screenshot
    /// Just below 1, which looks identical but keeps macOS from reporting covered windows as hidden. Chromium pauses hidden pages,
    /// so a fully opaque overlay kept a browser from publishing its page tree for as long as the capture stayed open.
    private static let overlayAlpha: CGFloat = 0.999
    private var panels: [ScreenshotEditorOverlayPanel] = []
    private var pendingEditorPanel: ScreenshotEditorOverlayPanel?
    private var completion: Completion?
    private var captureGeneration: UUID?
    private var cursorIsPushed = false
    private(set) var lastCaptureRect: CGRect?
    private(set) var lastCaptureScreenFrame: CGRect?
    /// Handed off to the editor only inside the successful capture callback; full-screen pixel buffers stay owned by the session or editor.
    private(set) var lastSelectionContext: FrozenSelectionContext?
    var isCapturing: Bool { captureGeneration != nil }
    var willCapture: (() -> Void)?

    init(capture: FrozenScreenshotCapturing? = nil,
         hasPermission: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         defaults: UserDefaults = .standard,
         windowCapture: IndependentWindowCapturing? = nil,
         windowCandidatesProvider: (() -> [FrozenWindowCandidate])? = nil,
         hasAccessibilityPermission: @escaping () -> Bool = { SelectionReader.isAccessibilityTrusted }) {
        self.windowCandidatesProvider = windowCandidatesProvider
        self.windowCapture = windowCapture ?? SystemIndependentWindowCapture()
        self.capture = capture ?? SystemFrozenScreenshotCapture()
        self.hasPermission = hasPermission
        self.hasAccessibilityPermission = hasAccessibilityPermission
        self.defaults = defaults
    }

    func start(purpose: FrozenCapturePurpose = .screenshot, usesTextSelectionGuides: Bool = false, completion: @escaping Completion) {
        guard prepareCapture(completion) else { return }
        self.purpose = purpose
        if purpose == .ocr || purpose == .translation { OCRWorkerClient.shared.prepare() }
        freeze(completion) { coordinator, frames, token in
            guard !frames.isEmpty else {
                coordinator.finish(.failure(.captureFailed), token: token)
                return
            }
            coordinator.showSelection(frames: frames, purpose: purpose, usesTextSelectionGuides: usesTextSelectionGuides, token: token)
        }
    }

    private func showSelection(frames: [FrozenScreenshotFrame], purpose: FrozenCapturePurpose, usesTextSelectionGuides: Bool, token: UUID) {
        let mouse = NSEvent.mouseLocation
        let candidates: [FrozenWindowCandidate]
        if let windowCandidatesProvider { candidates = windowCandidatesProvider() }
        else {
            let windowInfo = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            let translationWindows = Set(NSApp.windows.filter { $0 is TranslationPanel && $0.isVisible }.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
            candidates = FrozenWindowCandidate.candidates(from: windowInfo, primaryScreenTop: NSScreen.screens.first?.frame.maxY ?? 0, includingWindowIDs: translationWindows)
        }
        multiSelection = FrozenMultiWindowSelection()
        let smartSelectionEnabled = hasAccessibilityPermission()
        for frame in frames {
            let panel = ScreenshotEditorOverlayPanel(contentRect: frame.screenFrame,
                                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.animationBehavior = .none
            panel.isReleasedWhenClosed = false
            panel.level = .screenSaver
            panel.hasShadow = false
            panel.isOpaque = true
            panel.alphaValue = Self.overlayAlpha
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let backdrop = FrozenScreenshotBackdrop(frame: CGRect(origin: .zero, size: frame.screenFrame.size), image: frame.image)
            panel.contentView = backdrop
            let selectionView = FrozenSelectionView(
                frame: CGRect(origin: .zero, size: frame.screenFrame.size), image: frame.image,
                screenFrame: frame.screenFrame, candidates: candidates, smartSelectionEnabled: smartSelectionEnabled,
                outputCornerRadius: (purpose.isTextSelection || purpose == .record) ? 0 : ScreenshotToolPreferences(defaults: defaults).outputCornerRadius,
                capturePreferences: ScreenshotCapturePreferences(defaults: defaults), purpose: purpose,
                usesTextSelectionGuides: usesTextSelectionGuides, fullScreen: { [weak self] in
                self?.finishArea(CGRect(origin: .zero, size: frame.screenFrame.size), in: frame, token: token)
            }, previousArea: { [weak self] in
                guard let self, self.captureGeneration == token,
                      let saved = self.defaults.string(forKey: self.purpose.previousAreaKey) else { NSSound.beep(); return }
                let previous = NSRectFromString(saved)
                guard previous != .zero else { NSSound.beep(); return }
                self.finishArea(Self.previousArea(previous, fitting: frame.screenFrame.size), in: frame, token: token)
            }, toggleWindow: { [weak self] candidate in
                guard let self, self.captureGeneration == token else { return }
                self.multiSelection.toggle(candidate, on: frame.screenFrame)
                self.refreshSelectedWindows(candidates)
            }, finishWindows: { [weak self] in
                guard let self, self.captureGeneration == token, let screen = self.multiSelection.screenFrame else { return }
                let windows = self.multiSelection.ordered(in: candidates)
                guard !windows.isEmpty else { return }
                self.captureSelectedWindows(windows, screenFrame: screen, backgroundImage: frames.first { $0.screenFrame == screen }?.image, token: token)
            }) { [weak self] rect, candidate in
                guard let self, self.captureGeneration == token else { return }
                if let candidate {
                    self.captureSelectedWindows([candidate], screenFrame: frame.screenFrame, backgroundImage: frame.image, token: token)
                    return
                }
                guard let rect else { self.finish(.failure(.cancelled), token: token); return }
                self.finishArea(rect, in: frame, token: token)
            }
            backdrop.install(selectionView)
            panels.append(panel)
            if frame.screenFrame.contains(mouse) {
                panel.frozenSelectionView?.refreshHover(at: CGPoint(x: mouse.x - frame.screenFrame.minX, y: mouse.y - frame.screenFrame.minY))
            }
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        for panel in panels {
            if panel.frame.contains(mouse) {
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(panel.frozenSelectionView)
            } else { panel.orderFrontRegardless() }
        }
        NSCursor.crosshair.push()
        cursorIsPushed = true
    }

    func captureFullScreen(completion: @escaping Completion) {
        guard prepareCapture(completion) else { return }
        let mouse = NSEvent.mouseLocation
        freeze(completion) { coordinator, frames, token in
            guard let frame = frames.first(where: { $0.screenFrame.contains(mouse) }) ?? frames.first else {
                coordinator.finish(.failure(.captureFailed), token: token)
                return
            }
            coordinator.lastCaptureRect = frame.screenFrame
            coordinator.lastCaptureScreenFrame = frame.screenFrame
            let context = FrozenSelectionContext(screenFrame: frame.screenFrame,
                localSelection: CGRect(origin: .zero, size: frame.screenFrame.size), image: frame.image)
            let image = NSImage(cgImage: frame.image, size: frame.screenFrame.size)
            coordinator.finish(.success(image), token: token, editorContext: context)
        }
    }

    /// Saves the last region on export and preserves the previously saved region if editing is cancelled.
    func rememberArea(_ globalRect: CGRect, on screenFrame: CGRect) {
        let local = globalRect.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
        defaults.set(NSStringFromRect(local), forKey: Self.previousAreaKey)
    }

    /// Reuses the last region on the current display in points: moves it inside bounds, and clips it only when it is larger than the display.
    static func previousArea(_ rect: CGRect, fitting size: CGSize) -> CGRect {
        var adjusted = rect
        adjusted.size.width = min(adjusted.width, size.width)
        adjusted.size.height = min(adjusted.height, size.height)
        adjusted.origin.x = max(0, min(adjusted.minX, size.width - adjusted.width))
        adjusted.origin.y = max(0, min(adjusted.minY, size.height - adjusted.height))
        return adjusted
    }

    var hasPreviousArea: Bool {
        guard let value = defaults.string(forKey: Self.previousAreaKey) else { return false }
        return NSRectFromString(value) != .zero
    }

    func capturePreviousArea(completion: @escaping Completion) {
        guard prepareCapture(completion) else { return }
        guard let saved = defaults.string(forKey: Self.previousAreaKey) else { NSSound.beep(); return }
        let previous = NSRectFromString(saved)
        guard previous != .zero else { NSSound.beep(); return }
        let mouse = NSEvent.mouseLocation
        freeze(completion) { coordinator, frames, token in
            guard let frame = frames.first(where: { $0.screenFrame.contains(mouse) }) ?? frames.first else {
                coordinator.finish(.failure(.captureFailed), token: token)
                return
            }
            let local = Self.previousArea(previous, fitting: frame.screenFrame.size)
            guard let image = frame.croppedImage(in: local) else {
                coordinator.finish(.failure(.captureFailed), token: token)
                return
            }
            coordinator.lastCaptureRect = local.offsetBy(dx: frame.screenFrame.minX, dy: frame.screenFrame.minY)
            coordinator.lastCaptureScreenFrame = frame.screenFrame
            let context = FrozenSelectionContext(screenFrame: frame.screenFrame, localSelection: local, image: frame.image)
            coordinator.finish(.success(image), token: token, editorContext: context)
        }
    }

    private func prepareCapture(_ completion: Completion) -> Bool {
        cancel()
        // The cancel callback may synchronously start another session.
        guard captureGeneration == nil else { completion(.failure(.cancelled)); return false }
        guard hasPermission() else { completion(.failure(.permissionDenied)); return false }
        willCapture?()
        return true
    }

    private func freeze(_ completion: @escaping Completion,
                        receive: @escaping (FrozenScreenshotCaptureCoordinator, [FrozenScreenshotFrame], UUID) -> Void) {
        let token = UUID()
        captureGeneration = token
        self.completion = completion
        freezeTask = Task { [weak self, capture] in
            do {
                try Task.checkCancellation()
                let frames = try await capture.freezeScreens()
                guard let self, self.captureGeneration == token, !Task.isCancelled else { return }
                self.freezeTask = nil
                autoreleasepool { receive(self, frames, token) }
            } catch {
                guard let self, self.captureGeneration == token, !Task.isCancelled else { return }
                self.finish(.failure(.captureFailed), token: token)
            }
        }
    }

    func cancel() {
        guard let captureGeneration else { return }
        finish(.failure(.cancelled), token: captureGeneration)
    }

    private func finishArea(_ rect: CGRect, in frame: FrozenScreenshotFrame, token: UUID) {
        guard captureGeneration == token else { return }
        guard let image = frame.croppedImage(in: rect, independentPixels: purpose == .ocr) else {
            finish(.failure(.captureFailed), token: token)
            return
        }
        lastCaptureRect = rect.offsetBy(dx: frame.screenFrame.minX, dy: frame.screenFrame.minY)
        lastCaptureScreenFrame = frame.screenFrame
        if purpose != .screenshot { defaults.set(NSStringFromRect(rect), forKey: purpose.previousAreaKey) }
        let editorContext = purpose == .screenshot
            ? FrozenSelectionContext(screenFrame: frame.screenFrame, localSelection: rect, image: frame.image)
            : nil
        finish(.success(image), token: token, editorContext: editorContext)
    }

    private func refreshSelectedWindows(_ candidates: [FrozenWindowCandidate]) {
        let selected = multiSelection.ordered(in: candidates)
        for panel in panels { panel.frozenSelectionView?.selectedWindows = selected }
    }

    /// Multi-window capture entry point shared with interactive flows, allowing isolated backend testing of errors and cancellation.
    func captureWindows(_ candidates: [FrozenWindowCandidate], on screenFrame: CGRect, completion: @escaping Completion) {
        guard prepareCapture(completion) else { return }
        guard !candidates.isEmpty else { completion(.failure(.captureFailed)); return }
        freeze(completion) { coordinator, frames, token in
            let background = frames.first { $0.screenFrame == screenFrame }?.image
            coordinator.captureSelectedWindows(candidates, screenFrame: screenFrame, backgroundImage: background, token: token)
        }
    }

    private func captureSelectedWindows(_ candidates: [FrozenWindowCandidate], screenFrame: CGRect, backgroundImage: CGImage?, token: UUID) {
        guard windowCaptureTask == nil, !candidates.isEmpty else { return }
        // The standalone window backend captures by WindowID without hiding overlays; keep the frozen desktop visible until the editor takes over.
        panels.forEach { $0.frozenSelectionView?.beginWindowCapture() }
        windowCaptureTask = Task { [weak self] in
            guard let self else { return }
            do {
                var resolvedCandidates = candidates
                var images: [NSImage] = []
                for (index, candidate) in candidates.enumerated() {
                    try Task.checkCancellation()
                    let image = try await self.windowCapture.capture(candidate)
                    try Task.checkCancellation()
                    guard let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                        throw ScreenshotTranslationError.captureFailed
                    }
                    guard FrozenMultiWindowComposition.isFullyTransparent(raster) else {
                        images.append(image)
                        continue
                    }
                    guard let backgroundImage else { throw ScreenshotTranslationError.captureFailed }
                    let visibleFrame = candidate.frame.intersection(screenFrame)
                    let localRect = visibleFrame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
                    let desktop = FrozenScreenshotFrame(screenFrame: screenFrame, image: backgroundImage)
                    guard let crop = desktop.croppedImage(in: localRect) else { throw ScreenshotTranslationError.captureFailed }
                    resolvedCandidates[index] = FrozenWindowCandidate(id: candidate.id, frame: visibleFrame, ownerPID: candidate.ownerPID)
                    images.append(crop)
                }
                guard self.captureGeneration == token, !Task.isCancelled else { return }
                guard let context = FrozenMultiWindowComposition.selectionContext(candidates: resolvedCandidates, images: images, screenFrame: screenFrame, backgroundImage: backgroundImage),
                      let image = context.croppedImage(in: context.localSelection) else { throw ScreenshotTranslationError.captureFailed }
                self.lastCaptureRect = nil; self.lastCaptureScreenFrame = nil
                self.finish(.success(image), token: token, editorContext: context)
            } catch {
                guard self.captureGeneration == token, !Task.isCancelled else { return }
                self.finish(.failure(.captureFailed), token: token)
            }
        }
    }

    /// Valid only while delivering a successful capture. Direct captures have no visible selector to transfer.
    func takeEditorPanel() -> ScreenshotEditorOverlayPanel? {
        defer { pendingEditorPanel = nil }
        return pendingEditorPanel
    }

    private func deliver(_ image: NSImage, editorContext: FrozenSelectionContext?, to callback: Completion?) {
        let previousContext = lastSelectionContext
        lastSelectionContext = editorContext
        defer { lastSelectionContext = previousContext }
        callback?(.success(image))
    }

    private func finish(_ result: Result<NSImage, ScreenshotTranslationError>, token: UUID,
                        editorContext: FrozenSelectionContext? = nil) {
        guard captureGeneration == token else { return }
        captureGeneration = nil
        freezeTask?.cancel(); freezeTask = nil
        windowCaptureTask?.cancel(); windowCaptureTask = nil
        let callback = completion
        completion = nil
        let oldPanels = panels
        oldPanels.forEach { $0.frozenSelectionView?.cancelSmartSelection() }
        panels.removeAll()
        if cursorIsPushed { NSCursor.pop(); cursorIsPushed = false }
        switch result {
        case .success(let image):
            let reusable = editorContext.flatMap { context in
                oldPanels.first { $0.frame == context.screenFrame }
            }
            let previousPanel = pendingEditorPanel
            pendingEditorPanel = reusable
            deliver(image, editorContext: editorContext, to: callback)
            let adopted = pendingEditorPanel == nil ? reusable : nil
            pendingEditorPanel = previousPanel
            for panel in oldPanels where panel !== adopted {
                panel.frozenBackdrop?.releaseFrame()
                panel.contentView = nil
                panel.close()
            }
        case .failure:
            // Error callbacks may present a modal alert; dismiss the topmost selection window first.
            for panel in oldPanels {
                panel.frozenBackdrop?.releaseFrame()
                panel.contentView = nil
                panel.close()
            }
            callback?(result)
        }
    }
}

final class FrozenSelectionView: ThemedDrawingView {
    private let complete: (CGRect?, FrozenWindowCandidate?) -> Void
    private let fullScreen: () -> Void
    private let previousArea: () -> Void
    private let toggleWindow: (FrozenWindowCandidate) -> Void
    private let finishWindows: () -> Void
    private let writeColor: (String) -> Bool
    var selectedWindows: [FrozenWindowCandidate] = [] { didSet { updateSelectionAppearance() } }
    private var commandHeld = false
    private var pointer: CGPoint?
    private let guides: FrozenCaptureGuidesView
    private let screenFrame: CGRect
    private let candidates: [FrozenWindowCandidate]
    private var hovered: FrozenWindowCandidate?
    let smartSelectionEnabled: Bool
    private let smartSelector: any FrozenSmartSelecting
    private let smartGeometry: FrozenSmartGeometry
    private var smartCache = FrozenSmartSelectionCache()
    private let capturePreferences:ScreenshotCapturePreferences
    private let purpose: FrozenCapturePurpose
    private let usesTextSelectionGuides: Bool
    private var manualHierarchyPoint:CGPoint?
    private var smartTarget: FrozenSmartRegion?
    private var lastSmartPoint: CGPoint?
    private var lastSmartWindow: FrozenWindowCandidate?
    private var smartRect: CGRect? {
        smartTarget.map { $0.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds) }
    }
    private var smartQueryTask: Task<Void, Never>?
    private var smartRefreshTask: Task<Void, Never>?
    private var smartSelectionActive = true
    private var anchor: CGPoint?
    private var dragged = false
    private var awaitingWindowCapture = false
    private static let dragThreshold: CGFloat = 4
    private(set) var selection = CGRect.zero
    private var tracking: NSTrackingArea?
    private let outputCornerRadius: CGFloat
    private let sourceImage: CGImage
    private let magnifier = FrozenMagnifierView()

    init(frame: CGRect, image: CGImage, screenFrame: CGRect, candidates: [FrozenWindowCandidate], smartSelectionEnabled: Bool = true,
         smartSelector: any FrozenSmartSelecting = SystemFrozenSmartSelection(),
         primaryScreenTop: CGFloat? = nil, outputCornerRadius: CGFloat = 0,capturePreferences:ScreenshotCapturePreferences = ScreenshotCapturePreferences(), purpose: FrozenCapturePurpose = .screenshot,
         usesTextSelectionGuides: Bool = false,
         fullScreen: @escaping () -> Void, previousArea: @escaping () -> Void,
         toggleWindow: @escaping (FrozenWindowCandidate) -> Void = { _ in }, finishWindows: @escaping () -> Void = {},
         writeColor: @escaping (String) -> Bool = { value in
             NSPasteboard.general.clearForOwnWrite()
             return NSPasteboard.general.setString(value, forType: .string)
         },
         complete: @escaping (CGRect?, FrozenWindowCandidate?) -> Void) {
        self.capturePreferences=capturePreferences
        self.purpose = purpose
        self.usesTextSelectionGuides = usesTextSelectionGuides || purpose.isTextSelection
        self.smartSelectionEnabled = smartSelectionEnabled; self.smartSelector = smartSelector
        self.smartGeometry = FrozenSmartGeometry(screenFrame: screenFrame,
            pixelSize: CGSize(width: image.width, height: image.height),
            primaryScreenTop: primaryScreenTop ?? NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY)
        self.guides = FrozenCaptureGuidesView(frame: CGRect(origin: .zero, size: frame.size))
        self.toggleWindow = toggleWindow; self.finishWindows = finishWindows
        self.writeColor = writeColor
        self.sourceImage = image
        self.outputCornerRadius = outputCornerRadius
        self.screenFrame = screenFrame; self.candidates = candidates
        self.complete = complete
        self.fullScreen = fullScreen; self.previousArea = previousArea
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        guides.showsCrosshair = !self.usesTextSelectionGuides && purpose != .record && capturePreferences.crosshair
        refreshInterfaceLanguage()
        addSubview(guides)
        addSubview(magnifier)
    }

    func refreshInterfaceLanguage() {
        guides.shortcuts = FrozenCaptureGuidesView.shortcuts
        guides.hintTitle = L10n.text("screenshotShortcuts")
        magnifier.setAccessibilityLabel(L10n.text("pixelMagnifier"))
        if usesTextSelectionGuides { guides.shortcuts = [("R", L10n.text("capture.previousArea"))]; guides.hintTitle = L10n.text("selectionShortcuts") }
        else if purpose == .scroll { guides.shortcuts = [("R", L10n.text("capture.previousArea")), ("F", L10n.text("selectFullScreen")), ("⇧", L10n.text("holdToCaptureASquareArea"))]; guides.hintTitle = L10n.text("scrollingScreenshotArea") }
        else if purpose == .record { guides.shortcuts = [("R", L10n.text("capture.previousArea")), ("F", L10n.text("selectFullScreen")), ("⇧", L10n.text("holdToCaptureASquareArea"))]; guides.hintTitle = L10n.text("screenRecording.selectionTitle") }
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseMoved(with event: NSEvent) {
        guard anchor == nil else { return }
        takeKeyboardFocus(modifiers: event.modifierFlags)
        refreshHover(at: convert(event.locationInWindow, from: nil))
    }
    /// Keyboard commands act on the display under the pointer, so focus moves with it across displays.
    /// A held Command key comes along, so releasing it on this display still finishes the window selection.
    private func takeKeyboardFocus(modifiers: NSEvent.ModifierFlags) {
        guard let window, !window.isKeyWindow else { return }
        commandHeld = purpose == .screenshot && modifiers.contains(.command)
        window.makeKey()
        window.makeFirstResponder(self)
    }
    func refreshHover(at point: CGPoint) {
        guard !awaitingWindowCapture else { return }
        pointer = point; guides.updatePointer(point)
        let global = smartGeometry.point(CGPoint(x: point.x + screenFrame.minX, y: point.y + screenFrame.minY))
        let candidate = candidates.first { $0.frame.contains(global) }
        let changedWindow = hovered?.id != candidate?.id
        if let manual=manualHierarchyPoint,changedWindow || hypot(manual.x-global.x,manual.y-global.y)>FrozenSmartRegion.manualSelectionResetDistance {manualHierarchyPoint=nil;smartTarget=nil;lastSmartPoint=nil}
        if changedWindow { lastSmartPoint = nil }
        if changedWindow || smartTarget?.frame.contains(global) == false { smartTarget = nil }
        hovered = candidate
        if !smartSelectionEnabled || commandHeld || changedWindow || candidate?.ownerPID == nil { selection = hoverFallbackRect }
        else if let smartRect { selection = smartRect }
        // Keep the current highlight within the same window and swap atomically on the next hit to avoid flashing back to the whole window.
        updateMagnifier(at:point)
        updateSelectionAppearance()
        requestSmartSelection()
    }
    private var windowRect: CGRect {
        hovered?.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds) ?? .zero
    }
    /// The desktop is not a normal window: fall back to the current screen when no window is hit, and exclude the desktop as a target in multi-window mode.
    private var hoverFallbackRect: CGRect {
        if hovered != nil { return windowRect }
        return !commandHeld && pointer.map(bounds.contains) == true ? bounds : .zero
    }
    private func requestSmartSelection() {
        guard manualHierarchyPoint == nil,smartSelectionActive, smartSelectionEnabled, !commandHeld, anchor == nil,
              let point = pointer, let candidate = hovered, candidate.ownerPID != nil else { return }
        let global = smartGeometry.point(CGPoint(x: point.x + screenFrame.minX, y: point.y + screenFrame.minY))
        if let target = smartCache.element(at: global, in: candidate) {
            smartTarget = target
            selection = smartRect ?? windowRect
            updateSelectionAppearance()
            if target.isTerminal { return }
        }
        guard smartQueryTask == nil else { return }
        if lastSmartPoint == global, lastSmartWindow == candidate { return }
        lastSmartPoint = global; lastSmartWindow = candidate
        let selector = smartSelector, geometry = smartGeometry
        smartQueryTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await selector.regions(at: global, in: candidate, geometry: geometry)
            guard !Task.isCancelled, let self, self.smartSelectionActive else { return }
            self.smartQueryTask = nil
            if self.manualHierarchyPoint == nil,self.anchor == nil, !self.commandHeld, self.hovered == candidate, let currentPoint = self.pointer {
                let currentGlobal = geometry.point(CGPoint(x: currentPoint.x + self.screenFrame.minX, y: currentPoint.y + self.screenFrame.minY))
                let previousTarget = self.smartTarget
                let target = self.smartCache.target(at: currentGlobal, in: candidate, result: result, retaining: previousTarget)
                if let target, target.frame.contains(currentGlobal) {
                    self.smartTarget = target
                }
                self.selection = self.smartRect ?? self.windowRect
                self.updateSelectionAppearance()
                if currentGlobal != global { self.requestSmartSelection() }
                else if result.isWarmingUp { self.refreshSmartSelectionAfterWarmup() }
            } else if self.hovered != candidate, let pointer = self.pointer, self.bounds.contains(pointer) {
                self.requestSmartSelection()
            }
        }
    }
    /// Asks about a still pointer again while the target app publishes its tree, so page content appears without moving the mouse.
    private func refreshSmartSelectionAfterWarmup() {
        smartRefreshTask?.cancel()
        smartRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: FrozenSmartAccessibilitySession.warmupInterval) } catch { return }
            guard let self, self.smartSelectionActive else { return }
            self.lastSmartPoint = nil
            self.requestSmartSelection()
        }
    }
    private func updateMagnifier(at point: CGPoint, avoiding selection: CGRect = .zero) {
        if purpose == .record || purpose.isTextSelection {
            magnifier.isHidden = true
            return
        }
        magnifier.update(image: sourceImage, point: point, screenSize: bounds.size, avoiding: selection)
        if usesTextSelectionGuides || !capturePreferences.magnifier { magnifier.isHidden = true }
    }
    override func scrollWheel(with event:NSEvent) {
        guard !awaitingWindowCapture,smartSelectionEnabled,!commandHeld,anchor==nil,let point=pointer,let window=hovered,event.deltaY != 0 else{return}
        let global=smartGeometry.point(CGPoint(x:point.x+screenFrame.minX,y:point.y+screenFrame.minY))
        let chain=smartCache.hierarchy(at:global,in:window)
        guard chain.count>1 else{return}
        let current=chain.firstIndex{$0.frame == smartTarget?.frame} ?? chain.count-1
        let next=min(chain.count-1,max(0,current+(event.deltaY>0 ? 1:-1)))
        smartQueryTask?.cancel();smartQueryTask=nil;manualHierarchyPoint=global
        smartTarget=chain[next];selection=smartRect ?? windowRect;updateSelectionAppearance()
    }
    func cancelSmartSelection() {
        smartSelectionActive = false
        smartRefreshTask?.cancel(); smartRefreshTask = nil
        smartQueryTask?.cancel(); smartQueryTask = nil
        smartSelector.finishSession()
    }
    func beginWindowCapture() {
        awaitingWindowCapture = true
        cancelSmartSelection()
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        guard !awaitingWindowCapture, anchor == nil else { return }
        hovered = nil; smartTarget = nil; manualHierarchyPoint=nil;lastSmartPoint = nil; pointer = nil; selection = .zero
        magnifier.pointerExited()
        guides.updatePointer(nil); updateSelectionAppearance()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        updateSelectionAppearance()
    }

    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        updateSelectionAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionAppearance()
    }

    private func updateSelectionAppearance() {
        guard let backdrop = superview as? FrozenScreenshotBackdrop else { return }
        let selected = selectedWindows.map {
            $0.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds)
        }.filter { !$0.isEmpty }
        var revealed = selected
        if !selection.isEmpty { revealed.append(selection) }
        // Dragged regions show the configured radius; whole-window selection keeps its rectangle.
        let pixels = ScreenshotGeometry.displayRect(for: selection, screenSize: screenFrame.size,
            displaySpaceSize: CGSize(width: sourceImage.width, height: sourceImage.height)).size
        let showingElement = hovered != nil && !selection.isEmpty && selection != windowRect
        let radii = dragged || showingElement && !commandHeld
            ? ScreenshotSelectionSizing.cornerRadii(outputCornerRadius, logicalSize: selection.size, pixelSize: pixels) : .zero
        backdrop.reveal(revealed, cornerRadii: radii)
        let border = selection.isEmpty ? nil
            : RoundedRectPath.make(selection, cornerRadii: radii)
        let details = CGMutablePath()
        details.addRects(selected)
        let isRecord = purpose == .record
        if !isRecord, radii == .zero, selection.width > Design.ScreenshotCapture.cornerMinimumSize,
           selection.height > Design.ScreenshotCapture.cornerMinimumSize {
            let outside = Design.ScreenshotCapture.cornerOutside
            let inside = Design.ScreenshotCapture.cornerInside
            let left = selection.minX, right = selection.maxX, bottom = selection.minY, top = selection.maxY
            for points in [
                [CGPoint(x: left + inside, y: bottom - outside), CGPoint(x: left - outside, y: bottom - outside), CGPoint(x: left - outside, y: bottom + inside)],
                [CGPoint(x: left + inside, y: top + outside), CGPoint(x: left - outside, y: top + outside), CGPoint(x: left - outside, y: top - inside)],
                [CGPoint(x: right - inside, y: top + outside), CGPoint(x: right + outside, y: top + outside), CGPoint(x: right + outside, y: top - inside)],
                [CGPoint(x: right - inside, y: bottom - outside), CGPoint(x: right + outside, y: bottom - outside), CGPoint(x: right + outside, y: bottom + inside)]
            ] { details.addLines(between: points) }
        }
        let strokeColor = theme.captureAccent.cgColor
        let dashPattern = isRecord ? Design.ScreenRecording.selectionDashPattern : nil
        backdrop.drawSelection(border: border, details: details, color: strokeColor, dashPattern: dashPattern)
    }
    override func mouseDown(with event: NSEvent) {
        guard !awaitingWindowCapture else { return }
        commandHeld = purpose == .screenshot && event.modifierFlags.contains(.command)
        mouseMoved(with: event)
        // The stale rect kept while awaiting recognition is for visual continuity only and must not be used as the capture result for the new location.
        if !commandHeld, smartRect == nil { selection = hoverFallbackRect }
        anchor = convert(event.locationInWindow, from: nil)
        dragged = false
        updateSelectionAppearance()
    }
    override func mouseDragged(with event: NSEvent) {
        guard !awaitingWindowCapture, let anchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard dragged || hypot(point.x - anchor.x, point.y - anchor.y) > Self.dragThreshold else { return }
        dragged = true
        smartTarget = nil
        hovered = nil
        pointer = point; guides.updatePointer(point)
        updateDraggedSelection(from: anchor, to: point, modifiers: event.modifierFlags)
    }
    private func updateDraggedSelection(from anchor: CGPoint, to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        selection = FrozenSquareSelection.rect(from: anchor, to: point, within: bounds,
            square: !purpose.isTextSelection && modifiers.contains(.shift))
        guides.draggedSelection = selection
        updateMagnifier(at: point, avoiding: selection)
        updateSelectionAppearance()
    }
    override func mouseUp(with event: NSEvent) {
        guard !awaitingWindowCapture else { return }
        if !dragged, commandHeld {
            if let hovered { toggleWindow(hovered) }
            anchor = nil
            return
        }
        cancelSmartSelection()
        if purpose != .screenshot {
            complete(selection.width > 0 && selection.height > 0 ? selection : nil, nil)
            return
        }
        if !dragged,smartTarget?.role == "AXWindow",let hovered {complete(nil,hovered)}
        else if !dragged, smartRect != nil { complete(selection, nil) }
        else if !dragged, let hovered { complete(nil, hovered) }
        else { complete(selection.width > 0 && selection.height > 0 ? selection : nil, nil) }
    }
    override func flagsChanged(with event: NSEvent) {
        guard !awaitingWindowCapture else { return }
        let held = purpose == .screenshot && event.modifierFlags.contains(.command)
        let released = commandHeld && !held
        commandHeld = held
        lastSmartPoint = nil
        if released { finishWindows() }
        if anchor == nil, let pointer { refreshHover(at: pointer) }
        else if let pointer, let anchor, dragged {
            updateDraggedSelection(from: anchor, to: pointer, modifiers: event.modifierFlags)
        }
    }
    override func rightMouseDown(with event: NSEvent) { cancelSmartSelection(); complete(nil, nil) }
    private func copyColor(_ value: String?) {
        guard let value else { return }
        if writeColor(value) { complete(nil, nil) }
    }
    override func keyDown(with event: NSEvent) {
        let command = FrozenSelectionCommand(keyCode: event.keyCode)
        if awaitingWindowCapture, command != .cancel { return }
        if let command, !purpose.permits(command) { return }
        switch command {
        case .cancel: complete(nil, nil)
        case .fullScreen: fullScreen()
        case .previousArea: previousArea()
        case .copyColor: copyColor(magnifier.hexColor)
        case nil: super.keyDown(with: event)
        }
    }
}
