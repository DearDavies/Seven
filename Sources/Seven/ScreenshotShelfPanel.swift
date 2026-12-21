import AppKit
import Combine
import QuartzCore

@MainActor
final class ScreenshotShelfPanel: NSPanel, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSDraggingSource {
    enum Action: Int, CaseIterable {
        case copy, pin, edit, recognize, delete, translate, reveal, share
        var key: String {
            switch self {
            case .copy: "copy"
            case .pin: "screenshotShelf.pin"
            case .edit: "edit"
            case .recognize: "screenshotShelf.recognize"
            case .delete: "delete"
            case .translate: "imageTranslation.action"
            case .reveal: "screenshotShelf.reveal"
            case .share: "screenshotShelf.share"
            }
        }

        /// Card menu items; edit, pin and delete live only on the card's hover buttons.
        static let menuActions: [Action] = [.copy, .recognize, .translate, .share, .reveal]
        /// A recording's menu leaves out the picture-only actions.
        static let recordingMenuActions: [Action] = [.copy, .share, .reveal]
        /// The clothesline has no hover buttons, so its menu holds everything, in groups.
        static let clotheslineMenuActions: [[Action]] = [[.copy, .edit, .pin], [.recognize, .translate, .share, .reveal], [.delete]]
        static let clotheslineRecordingMenuActions: [[Action]] = [[.copy, .share, .reveal], [.delete]]
    }

    private let store: ScreenshotShelfStore
    private let copyImage: (NSImage) -> Bool
    private let copyFiles: ([ScreenshotShelfStore.Entry]) -> Bool
    private let pinImage: (NSImage) -> Void
    private let editImage: (NSImage) -> Void
    private let recognizeImage: (NSImage) -> Void
    private let translateImage: (NSImage) -> Void
    private let revealFile: (URL) -> Void
    private let didDismiss: () -> Void
    private let didFinishDismiss: () -> Void
    private let surface = ScreenshotShelfSurface()
    /// Clips the bar so it slides out from, and back into, the edge it is attached to.
    private let drawer = NSView()
    private let collection = NSCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    let style: ScreenshotShelfStyle
    /// Takes the place of the bar and its card row when the shelf is shown as a clothesline.
    private let clothesline: ScreenshotClotheslineView?
    private var emptyLabel: NSTextField { clothesline?.emptyLabel ?? surface.emptyLabel }
    private var countLabel: NSTextField { clothesline?.countLabel ?? surface.countLabel }
    private var keepOpenButton: AnimatedSymbolButton { clothesline?.keepOpenButton ?? surface.keepOpenButton }
    private var clearButton: SymbolButton { clothesline?.clearButton ?? surface.clearButton }
    /// The clothesline's keyboard focus; the card row keeps its own in the collection view.
    private var clotheslineFocus: UUID?

    private var entries: [ScreenshotShelfStore.Entry] = []
    private var observation: AnyCancellable?
    private var limitObservation: AnyCancellable?
    private weak var previousKeyWindow: NSWindow?
    private var edge: ScreenshotShelfPosition = .top
    private var showsKeyboardFocus = false
    private var targetFrame = CGRect.zero
    private var safeFrame = CGRect.zero
    private var anchorScreen: NSScreen?
    private var edgeEntryPoint: CGPoint?
    private var armed = false
    /// Opened from a side edge while it hangs at the top, so the pointer still has a way to go.
    private var awaitsPointer = false
    private var leftAt: ContinuousClock.Instant?
    private var hoverTimer: Timer?
    private var localClick: Any?
    private var globalClick: Any?
    private var menuDepth = 0
    private var showingConfirmation = false
    private var activeDrags: [ScreenshotShelfDragExport] = []
    /// Multi-selection in the order the cards were picked; drags deliver them in this order.
    private(set) var selection: [UUID] = []
    private var selectionAnchor: UUID?
    /// Keeps the shelf open across copies, drags and pins until the user turns it off or presses Esc.
    private var hoverResume: Task<Void, Never>?
    private var hoverSuspended = false
    private(set) var keepsOpen = false {
        didSet {
            guard keepsOpen != oldValue else { return }
            let animated = isPresented && animationsEnabled
            if let clothesline { clothesline.setKeepOpen(keepsOpen, animated: animated) }
            else { surface.setKeepOpen(keepsOpen, animated: animated) }
        }
    }
    private var feedback: Task<Void, Never>?
    private var copiedIDs: Set<UUID> = []
    private var preview: ScreenshotShelfPreview?
    private var sharing: ScreenshotShelfShareSession?
    /// Where the pointer rested when an arrow key last moved the focus; until it moves, the keyboard's card is meant.
    private var pointerAtLastArrow: CGPoint?
    private var presentationID = UUID()
    /// Window room kept on the edge side while the bar moves; see `applyFrame(room:)`.
    private var travelRoom: CGFloat = 0
    /// Set from an animated close until its fade ends; an opening in between turns the bar around.
    private var isClosing = false
    /// False from the moment a close begins, while the bar may still be fading out.
    private(set) var isPresented = false
    private var blocksPointerDismissal: Bool {
        keepsOpen || menuDepth > 0 || showingConfirmation || !activeDrags.isEmpty || attachedSheet != nil || sharing != nil || slidingID != nil
            || clothesline?.isTagPressed == true || clothesline?.isCardSliding == true
    }

    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var animationsEnabled = true
    /// Played once per deletion that removed anything, however many cards it took.
    var playDeletionSound: () -> Void = {}
    /// Where the clothesline's tag hangs, kept by the owner between openings.
    var clotheslineTagPosition: CGFloat? {
        get { clothesline?.tagPosition }
        set { clothesline?.tagPosition = newValue }
    }
    var didMoveClotheslineTag: (CGFloat?) -> Void = { _ in }
    /// The order entries were put in by hand, shared by both styles and kept by the owner between openings.
    var order: [UUID] = []
    var didReorder: ([UUID]) -> Void = { _ in }
    private var slidingID: UUID?

    init(store: ScreenshotShelfStore, style: ScreenshotShelfStyle = .cards, copyImage: ((NSImage) -> Bool)? = nil,
         copyFiles: (([ScreenshotShelfStore.Entry]) -> Bool)? = nil,
         pinImage: @escaping (NSImage) -> Void, editImage: @escaping (NSImage) -> Void = { _ in },
         recognizeImage: @escaping (NSImage) -> Void = { _ in }, translateImage: @escaping (NSImage) -> Void = { _ in },
         revealFile: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         didDismiss: @escaping () -> Void,
         didFinishDismiss: @escaping () -> Void = {}) {
        self.store = store
        self.style = style
        clothesline = style == .clothesline ? ScreenshotClotheslineView() : nil
        self.copyImage = copyImage ?? { ScreenshotPasteboard.copy($0) }
        self.copyFiles = copyFiles ?? { [store] in Self.copyToPasteboard($0, from: store) }
        self.pinImage = pinImage
        self.editImage = editImage
        self.recognizeImage = recognizeImage
        self.translateImage = translateImage
        self.revealFile = revealFile
        self.didDismiss = didDismiss
        self.didFinishDismiss = didFinishDismiss
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovable = false
        hasShadow = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        delegate = self
        configureContent()
    }

    override var canBecomeKey: Bool { true }

    /// The panel places itself; while it keeps travel room under the menu bar, the system must not push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func show(on screen: NSScreen, position: ScreenshotShelfPosition, fromEdge: Bool = false) {
        guard !isPresented else { return }
        let animate = animationsEnabled && !Design.Motion.reduced
        // A bar still fading out on the same edge of the same display turns around from where it is instead of
        // starting over.
        let resumes = animate && isClosing && isVisible && (clothesline != nil || edge == position.panelEdge) && anchorScreen?.frame == screen.frame
        // Reopened while still key from its last opening, the shelf keeps the window it returns focus to.
        let keyWindow = NSApp.keyWindow
        let start = drawer.layer?.presentation()
        // The line slides out whole from under the menu bar, so it does not fade in as the bar does.
        let startOpacity = resumes ? start?.opacity ?? 0 : style == .clothesline ? 1 : 0
        if isVisible, !resumes { orderOut(nil) }
        isClosing = false
        isPresented = true
        presentationID = UUID()
        ignoresMouseEvents = false
        edge = clothesline == nil ? position.panelEdge : .top
        surface.isVertical = edge.isVertical
        layout.scrollDirection = edge.isVertical ? .vertical : .horizontal
        showsKeyboardFocus = false
        keepsOpen = false
        selection = []
        selectionAnchor = nil
        anchorScreen = screen
        awaitsPointer = fromEdge && clothesline != nil && position.isVertical
        edgeEntryPoint = fromEdge && !awaitsPointer ? pointerLocation() : nil
        armed = fromEdge && !awaitsPointer
        pointerAtLastArrow = nil
        leftAt = nil
        if keyWindow !== self { previousKeyWindow = keyWindow }
        entries = arranged(store.entries)
        updateCount()
        updatePlacement(count: store.entries.count)
        if let clothesline {
            clothesline.animates = animate
            applyFrame(room: 0)
            clotheslineFocus = entries.first?.id
            // Turning around mid-close keeps the cards as they hang; otherwise they swing as the line comes down.
            clothesline.setCopied([])
            clothesline.show(entries, opening: !resumes)
        }
        observeEntries()
        // Published before the store's own value changes, so the new limit comes from the event.
        limitObservation = store.$limits.dropFirst().sink { [weak self] limits in
            guard let self else { return }
            updateCount(limit: limits.count)
        }
        let startTransform = resumes ? start?.sublayerTransform ?? travelTransform(showTravel) : travelTransform(showTravel)
        alphaValue = 1
        applyFrame(room: animate ? showTravel : 0)
        if animate, let layer = drawer.layer {
            // Start state before ordering front, so no frame shows the bar at rest first.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = startOpacity
            layer.sublayerTransform = startTransform
            CATransaction.commit()
        } else {
            restDrawer()
        }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(clothesline ?? collection)
        if animate { animateIn(fromOpacity: startOpacity, transform: startTransform) }
        startPointerTracking()
        updateClotheslinePointer()
    }

    func dismiss(restoreFocus: Bool = true, animated: Bool = false) {
        guard isPresented else {
            if isVisible, !animated { isClosing = false; orderOut(nil); alphaValue = 1; restDrawer() }
            return
        }
        isPresented = false
        presentationID = UUID()
        let id = presentationID
        let windowToRestore = isKeyWindow && restoreFocus ? previousKeyWindow : nil
        stopPointerTracking()
        feedback?.cancel()
        feedback = nil
        copiedIDs = []
        closePreview()
        sharing?.cancel()
        hoverResume?.cancel()
        hoverResume = nil
        hoverSuspended = false
        keepsOpen = false
        selection = []
        selectionAnchor = nil
        observation = nil
        limitObservation = nil
        if let attachedSheet { endSheet(attachedSheet, returnCode: .cancel) }
        ignoresMouseEvents = true
        let finish: () -> Void = { [weak self, weak windowToRestore] in
            guard let self, self.presentationID == id else { return }
            let restore = self.isKeyWindow
            self.previousKeyWindow = nil
            self.isClosing = false
            self.orderOut(nil)
            self.alphaValue = 1
            self.restDrawer()
            self.reload([])
            self.clothesline?.tearDown()
            if restore, windowToRestore?.isVisible == true { windowToRestore?.makeKey() }
            self.didFinishDismiss()
        }
        if animated, animationsEnabled, !Design.Motion.reduced, isVisible {
            animateOut(completion: finish)
        } else {
            finish()
        }
        didDismiss()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !blocksPointerDismissal { dismiss(restoreFocus: false, animated: true) }
    }

    func refreshLanguage() {
        title = L10n.text("screenshotShelf.title")
        emptyLabel.stringValue = L10n.text("screenshotShelf.empty")
        collection.setAccessibilityLabel(title)
        clothesline?.refreshLanguage(title: title)
        keepOpenButton.updateLocalizedLabel(L10n.text("screenshotShelf.keepOpen"))
        keepOpenButton.setAccessibilityValue(L10n.text(keepsOpen ? "pinned" : "unpinned"))
        updateCount()
        if isPresented {
            updatePlacement(count: entries.count)
            applyFrame(room: travelRoom)
        }
        reload(entries)
    }

    override func sendEvent(_ event: NSEvent) {
        if !showingConfirmation, attachedSheet == nil {
            if event.type == .keyDown, routeKey(event) { return }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                showKeyboardFocus(false)
                // A gap on the line that the pointer reached before the window let go of it is still outside the shelf.
                if clothesline != nil, !clotheslineContains(convertPoint(toScreen: event.locationInWindow)) {
                    handleOutsideClick()
                    return
                }
            }
            if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                let menu = contextMenu(for: entryID(atWindowPoint: event.locationInWindow))
                trackContextMenu { NSMenu.popUpContextMenu(menu, with: event, for: clothesline ?? surface) }
                return
            }
        }
        super.sendEvent(event)
    }

    private func entryID(atWindowPoint point: CGPoint) -> UUID? {
        if let clothesline { return clothesline.entryID(at: clothesline.convert(point, from: nil)) }
        return collection.indexPathForItem(at: collection.convert(point, from: nil)).flatMap { entry(at: $0.item)?.id }
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if !event.isARepeat { copyFromKeyboard() }
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            if !event.isARepeat { undoDeletion() }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if preview != nil { closePreview() } else if selection.isEmpty { dismiss(animated: true) } else { clearSelection() }
        case 49 where !(firstResponder is NSButton): if !event.isARepeat { togglePreview() }
        case 36, 76: if !event.isARepeat { copyFromKeyboard() }
        case 51, 117: if !event.isARepeat { deleteFromKeyboard() }
        case 123 where !edge.isVertical, 126 where edge.isVertical: moveFocus(by: -1)
        case 124 where !edge.isVertical, 125 where edge.isVertical: moveFocus(by: 1)
        default: return false
        }
        return true
    }

    private func configureContent() {
        drawer.wantsLayer = true
        drawer.layer?.masksToBounds = true
        if let clothesline { configureClothesline(clothesline); return }
        surface.autoresizingMask = [.width, .height]
        drawer.addSubview(surface)
        contentView = drawer
        ThemeManager.shared.register(surface)
        layout.itemSize = Design.ScreenshotShelf.cardSize
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = Design.ScreenshotShelf.cardSpacing
        let room = Design.ScreenshotShelf.ringRoom
        layout.sectionInset = NSEdgeInsets(top: room, left: room, bottom: room, right: room)
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        collection.dataSource = self
        collection.delegate = self
        collection.register(ScreenshotShelfCard.self, forItemWithIdentifier: ScreenshotShelfCard.identifier)
        surface.scroll.documentView = collection
        surface.onScroll = { [weak self] in self?.suspendHover() }
        surface.keepOpenButton.target = self
        surface.keepOpenButton.action = #selector(toggleKeepOpen)
        surface.clearButton.target = self
        surface.clearButton.action = #selector(deleteFromBar)
        refreshLanguage()
    }

    private func configureClothesline(_ clothesline: ScreenshotClotheslineView) {
        clothesline.autoresizingMask = [.width, .height]
        drawer.addSubview(clothesline)
        contentView = drawer
        clothesline.thumbnail = { [store] in NSImage(contentsOf: store.thumbnailURL(for: $0)) }
        clothesline.restoreThumbnail = { [store] in await store.restoreThumbnail(for: $0).flatMap { NSImage(contentsOf: $0) } }
        clothesline.pixelDimensions = { [store] in store.pixelDimensions(for: $0) }
        clothesline.onClick = { [weak self] id, modifiers in self?.handleClick(on: id, modifiers: modifiers) }
        clothesline.onAction = { [weak self] action, id in self?.perform(action, for: id) }
        clothesline.onReorder = { [weak self] order in
            guard let self else { return }
            self.order = order
            entries = arranged(entries)
            didReorder(order)
        }
        clothesline.onTagMove = { [weak self] in self?.didMoveClotheslineTag($0) }
        clothesline.onDrag = { [weak self] id, peg, event in
            let frame = peg.pictureFrame.offsetBy(dx: peg.pulled.dx, dy: peg.pulled.dy)
            self?.startDrag(id, from: peg, frame: frame, image: peg.image, event: event)
        }
        keepOpenButton.target = self
        keepOpenButton.action = #selector(toggleKeepOpen)
        clearButton.target = self
        clearButton.action = #selector(deleteFromBar)
        refreshLanguage()
    }

    private func updatePlacement(count: Int) {
        guard let screen = anchorScreen else { return }
        if clothesline != nil {
            // The line spans the desktop; only its band counts as the shelf, not the room cards fall through below it.
            let width = screen.visibleFrame.width
            targetFrame = ScreenshotShelfGeometry.panelFrame(for: .top, screen: screen.frame, visible: screen.visibleFrame,
                safeTop: screen.safeAreaInsets.top, size: CGSize(width: width, height: ScreenshotClotheslineView.bandHeight(width: width)))
            targetFrame.origin.x = screen.visibleFrame.minX
            safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: .top,
                                                               entryPoint: edgeEntryPoint)
            return
        }
        let gutter = Design.ScreenshotShelf.shadowGutter
        let facing: CGFloat = switch edge {
        case .left: gutter.left
        case .right: gutter.right
        case .top, .manual: gutter.top
        }
        let gap = max(0, Design.ScreenshotShelf.edgeGap - facing)
        var limit = Design.ScreenshotShelf.visibleCards
        if edge.isVertical {
            let room = ScreenshotShelfGeometry.sideColumnRoom(screen: screen.frame, visible: screen.visibleFrame,
                                                              safeTop: screen.safeAreaInsets.top, edgeGap: gap)
            limit = min(limit, surface.cardsFitting(columnLength: room))
        }
        let size = surface.windowSize(cardCount: count, limit: limit)
        targetFrame = ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                          safeTop: screen.safeAreaInsets.top, size: size, edgeGap: gap)
        safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: edge,
                                                           entryPoint: edgeEntryPoint)
    }

    // MARK: Opening and closing motion

    private var showTravel: CGFloat { clothesline == nil ? Design.ScreenshotShelf.showTravel : targetFrame.height }
    private var hideTravel: CGFloat { clothesline == nil ? Design.ScreenshotShelf.hideTravel : targetFrame.height }

    /// Moves the bar `distance` points toward the screen edge it belongs to (layer space, y up).
    private func travelTransform(_ distance: CGFloat) -> CATransform3D {
        switch edge {
        case .left: CATransform3DMakeTranslation(-distance, 0, 0)
        case .right: CATransform3DMakeTranslation(distance, 0, 0)
        case .top, .manual: CATransform3DMakeTranslation(0, distance, 0)
        }
    }

    /// Sizes the window to the target frame plus `room` on the edge side, keeping the bar where the target frame puts it,
    /// so a bar moving toward its edge is never cut off by the window frame. At rest the room is zero.
    private func applyFrame(room: CGFloat) {
        if let clothesline {
            // The line comes out from under the menu bar and is cut off there, so it needs no room above it.
            let height = min(ScreenshotClotheslineView.windowHeight(width: targetFrame.width),
                             targetFrame.maxY - (anchorScreen?.frame.minY ?? targetFrame.minY))
            let frame = CGRect(x: targetFrame.minX, y: targetFrame.maxY - height, width: targetFrame.width, height: height)
            setFrame(frame, display: isVisible)
            clothesline.frame = CGRect(origin: .zero, size: frame.size)
            return
        }
        travelRoom = room
        let travel = ScreenshotShelfGeometry.travelFrame(panel: targetFrame, edge: edge, room: room,
                                                         screen: anchorScreen?.frame ?? targetFrame)
        setFrame(travel.frame, display: isVisible)
        surface.frame = travel.bar
    }

    /// Ends any motion and shows the bar at full opacity in place.
    private func restDrawer() {
        guard let layer = drawer.layer else { return }
        layer.removeAnimation(forKey: Self.slideKey)
        layer.removeAnimation(forKey: Self.fadeKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
    }

    /// Brings the bar in a short way from its edge on a bounce-free spring while it fades in. The motion runs on the
    /// layer, so it stays smooth while the card row lays out; the window gives back its travel room once it settles.
    private func animateIn(fromOpacity opacity: Float, transform: CATransform3D) {
        guard let layer = drawer.layer else { return }
        let id = presentationID
        let spring = CASpringAnimation(
            perceptualDuration: clothesline == nil ? Design.ScreenshotShelf.showDuration : Design.ScreenshotShelf.Clothesline.showDuration,
            bounce: 0)
        spring.keyPath = "sublayerTransform"
        spring.duration = spring.settlingDuration
        spring.fromValue = NSValue(caTransform3D: transform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = 1
        fade.duration = Design.ScreenshotShelf.showFadeDuration * Double(1 - opacity)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isPresented, self.presentationID == id else { return }
                self.applyFrame(room: 0)
            }
        }
        layer.removeAnimation(forKey: Self.slideKey)
        layer.removeAnimation(forKey: Self.fadeKey)
        layer.opacity = 1
        layer.sublayerTransform = CATransform3DIdentity
        layer.add(spring, forKey: Self.slideKey)
        layer.add(fade, forKey: Self.fadeKey)
        CATransaction.commit()
    }

    /// Retreats a little toward the edge while fading out, from wherever an opening left the bar.
    private func animateOut(completion: @escaping () -> Void) {
        guard let layer = drawer.layer else { completion(); return }
        isClosing = true
        let shelf = Design.ScreenshotShelf.self
        applyFrame(room: max(travelRoom, hideTravel))
        let current = layer.presentation()
        let slide = CABasicAnimation(keyPath: "sublayerTransform")
        slide.fromValue = NSValue(caTransform3D: current?.sublayerTransform ?? layer.sublayerTransform)
        slide.toValue = NSValue(caTransform3D: travelTransform(hideTravel))
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = current?.opacity ?? layer.opacity
        fade.toValue = 0
        for animation in [slide, fade] {
            animation.duration = clothesline == nil ? shelf.hideDuration : shelf.Clothesline.hideDuration
            animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        layer.removeAnimation(forKey: Self.slideKey)
        layer.removeAnimation(forKey: Self.fadeKey)
        layer.opacity = 0
        layer.sublayerTransform = travelTransform(hideTravel)
        layer.add(slide, forKey: Self.slideKey)
        layer.add(fade, forKey: Self.fadeKey)
        CATransaction.commit()
    }

    private static let slideKey = "slide"
    private static let fadeKey = "fade"

    private func startPointerTracking() {
        let interval = clothesline == nil ? 0.05 : Design.ScreenshotShelf.Clothesline.pointerInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateClotheslinePointer()
                self?.updatePointerDismissal()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClick = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
            if let self, event.window !== self, self.preview == nil || event.window !== self.preview { self.handleOutsideClick() }
            return event
        }
        globalClick = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] _ in self?.handleOutsideClick() }
    }

    private func stopPointerTracking() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        if let localClick { NSEvent.removeMonitor(localClick) }
        if let globalClick { NSEvent.removeMonitor(globalClick) }
        localClick = nil
        globalClick = nil
    }

    /// Lets clicks through wherever nothing hangs, and lights up the card under the pointer. The line is a transparent
    /// window across the whole screen, so it takes the mouse only over a card or the tag.
    func updateClotheslinePointer() {
        guard isPresented, let clothesline else { return }
        guard activeDrags.isEmpty else { ignoresMouseEvents = true; return }
        guard menuDepth == 0, !showingConfirmation, attachedSheet == nil, sharing == nil else { ignoresMouseEvents = false; return }
        let point = clothesline.convert(convertPoint(fromScreen: pointerLocation()), from: nil)
        clothesline.trackPointer(clothesline.isInteractive(at: point) ? point : nil)
        let takesMouse = clothesline.isInteractive(at: point) || clothesline.holdsPointer
        if ignoresMouseEvents == takesMouse { ignoresMouseEvents = !takesMouse }
    }

    private func clotheslineContains(_ screenPoint: CGPoint) -> Bool {
        guard let clothesline else { return false }
        return clothesline.isInteractive(at: clothesline.convert(convertPoint(fromScreen: screenPoint), from: nil))
    }

    func updatePointerDismissal(at now: ContinuousClock.Instant = .now) {
        guard isPresented else { return }
        let pointer = pointerLocation()
        if targetFrame.contains(pointer) {
            armed = true
            awaitsPointer = false
        }
        guard armed || awaitsPointer, !blocksPointerDismissal, preview == nil, feedback == nil, !safeFrame.contains(pointer) else { leftAt = nil; return }
        let since = leftAt ?? now
        leftAt = since
        if since.duration(to: now) >= (awaitsPointer ? Design.ScreenshotShelf.arrivalDelay : Design.ScreenshotShelf.leaveDelay) { dismiss(animated: true) }
    }

    func handleOutsideClick() {
        let inside = clothesline == nil ? targetFrame.contains(pointerLocation()) : clotheslineContains(pointerLocation())
        if !blocksPointerDismissal, !inside { dismiss(restoreFocus: false, animated: true) }
    }

    private var focusedIndex: Int? {
        guard clothesline == nil else { return clotheslineFocus.flatMap { id in entries.firstIndex { $0.id == id } } }
        return collection.selectionIndexPaths.first?.item
    }
    private var focusedID: UUID? { focusedIndex.flatMap { entry(at: $0)?.id } }

    private func entry(at index: Int) -> ScreenshotShelfStore.Entry? {
        entries.indices.contains(index) ? entries[index] : nil
    }

    private func arranged(_ entries: [ScreenshotShelfStore.Entry]) -> [ScreenshotShelfStore.Entry] {
        Self.arrange(entries, by: order)
    }

    /// Puts entries, given newest first, in the order cards were left in by hand. Any that order does not know go in front
    /// of the first older one, so new ones start at the front and one brought back by undo lands near its age.
    static func arrange(_ entries: [ScreenshotShelfStore.Entry], by order: [UUID]) -> [ScreenshotShelfStore.Entry] {
        let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var result = entries.filter { places[$0.id] != nil }.sorted { places[$0.id, default: 0] < places[$1.id, default: 0] }
        for entry in entries.reversed() where places[entry.id] == nil {
            result.insert(entry, at: result.firstIndex { $0.date <= entry.date } ?? result.count)
        }
        return result
    }

    private func reload(_ newEntries: [ScreenshotShelfStore.Entry]) {
        let id = focusedID
        let previousIndex = focusedIndex
        let countChanged = entries.count != newEntries.count
        entries = arranged(newEntries)
        let present = Set(newEntries.map(\.id))
        selection.removeAll { !present.contains($0) }
        if let anchor = selectionAnchor, !present.contains(anchor) { selectionAnchor = nil }
        updateCount()
        if isPresented, countChanged {
            let previousFrame = targetFrame
            updatePlacement(count: entries.count)
            if isVisible, previousFrame != targetFrame { applyFrame(room: travelRoom) }
        }
        if let clothesline {
            clothesline.show(entries)
            clothesline.setSelection(selection)
            if entries.isEmpty { clotheslineFocus = nil }
            else { focus(entries.firstIndex { $0.id == id } ?? min(previousIndex ?? 0, entries.count - 1), scrollIntoView: false) }
            refreshPreview()
            return
        }
        collection.reloadData()
        if entries.isEmpty {
            collection.selectionIndexPaths = []
        } else {
            let index = entries.firstIndex { $0.id == id } ?? min(previousIndex ?? 0, entries.count - 1)
            focus(index, scrollIntoView: id == nil)
        }
        emptyLabel.isHidden = !entries.isEmpty
        surface.needsLayout = true
        refreshPreview()
    }

    /// Screenshots against their retention limit; recordings, limited by size instead, are not counted here.
    /// Digits alone read the same in every language; the tooltip and VoiceOver say what they mean.
    /// Counts the panel's own copy of the entries: the store publishes before its values change.
    private func updateCount(limit: Int? = nil) {
        let limit = limit ?? store.limits.count
        let count = entries.lazy.filter { !$0.isRecording }.count
        countLabel.stringValue = "\(count)/\(limit)"
        let spoken = L10n.format("screenshotShelf.countOfLimit", Int64(count), Int64(limit))
        countLabel.toolTip = spoken
        countLabel.setAccessibilityLabel(spoken)
        countLabel.isHidden = count == 0
        clearButton.isEnabled = !entries.isEmpty
        updateTrashLabel()
    }

    private func focus(_ index: Int, scrollIntoView: Bool) {
        if let clothesline {
            clotheslineFocus = entry(at: index)?.id
            clothesline.setFocus(showsKeyboardFocus ? clotheslineFocus : nil, reveal: scrollIntoView)
            return
        }
        let path = IndexPath(item: index, section: 0)
        collection.selectionIndexPaths = [path]
        if scrollIntoView {
            collection.scrollToItems(at: [path], scrollPosition: edge.isVertical ? .nearestVerticalEdge : .nearestHorizontalEdge)
        }
    }

    private func moveFocus(by offset: Int) {
        guard !entries.isEmpty else { return }
        showKeyboardFocus(true)
        focus(max(0, min(entries.count - 1, (focusedIndex ?? 0) + offset)), scrollIntoView: true)
        pointerAtLastArrow = pointerLocation()
        if preview != nil, let focusedID { showPreview(focusedID) }
    }

    private func showKeyboardFocus(_ visible: Bool) {
        guard showsKeyboardFocus != visible else { return }
        showsKeyboardFocus = visible
        clothesline?.setFocus(visible ? clotheslineFocus : nil, reveal: false)
        for case let card as ScreenshotShelfCard in collection.visibleItems() {
            card.showsKeyboardFocus = visible
        }
    }

    func trackContextMenu(_ track: () -> Void) {
        menuDepth += 1
        leftAt = nil
        defer { menuDepth -= 1 }
        track()
    }

    func contextMenu(for id: UUID?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let id, selection.count > 1, selection.contains(id) {
            let share = NSMenuItem(title: L10n.format("screenshotShelf.shareSelected", Int64(selection.count)),
                                   action: #selector(shareSelection(_:)), keyEquivalent: "")
            share.representedObject = id
            share.target = self
            menu.addItem(share)
            menu.addItem(.separator())
            let item = NSMenuItem(title: L10n.format("screenshotShelf.deleteSelected", Int64(selection.count)),
                                  action: #selector(confirmDeleteSelection), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        } else if let id {
            let entry = entries.first { $0.id == id }
            let isRecording = entry?.isRecording == true
            guard let entry, clothesline != nil else {
                addActions(isRecording ? Action.recordingMenuActions : Action.menuActions, for: id, to: menu)
                return menu
            }
            let caption = ScreenshotShelfCard.caption(mediaTag: nil, duration: ScreenshotShelfCard.duration(for: entry.kind),
                                                      pixels: store.pixelDimensions(for: id), date: entry.date)
            let details = NSMenuItem(title: [caption.age, caption.size].compactMap { $0 }.joined(separator: " · "), action: nil, keyEquivalent: "")
            details.isEnabled = false
            menu.addItem(details)
            for group in isRecording ? Action.clotheslineRecordingMenuActions : Action.clotheslineMenuActions {
                menu.addItem(.separator())
                addActions(group, for: id, to: menu)
            }
        } else {
            menu.addItem(clearItem())
        }
        return menu
    }

    private func addActions(_ actions: [Action], for id: UUID, to menu: NSMenu) {
        for action in actions {
            let item = NSMenuItem(title: L10n.text(action.key), action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.tag = action.rawValue
            item.representedObject = id
            item.target = self
            menu.addItem(item)
        }
    }

    private func clearItem() -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text("screenshotShelf.clearContext"), action: #selector(confirmClear), keyEquivalent: "")
        item.target = self
        item.isEnabled = !entries.isEmpty
        return item
    }

    @objc func toggleKeepOpen() {
        keepsOpen.toggle()
        leftAt = nil
    }

    @objc private func runMenuAction(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let action = Action(rawValue: item.tag) else { return }
        perform(action, for: id)
    }

    private func perform(_ action: Action, for id: UUID) {
        guard isPresented, feedback == nil else { return }
        if action == .delete {
            if store.remove([id]) > 0 { playDeletionSound() } else { presentDeleteFailure() }
            return
        }
        if action == .share { share([id], from: id); return }
        if action == .reveal {
            guard let file = store.revealableFile(for: id) else { NSSound.beep(); return }
            dismiss()
            revealFile(file)
            return
        }
        if let entry = entries.first(where: { $0.id == id }), entry.isRecording {
            guard action == .copy, copyFiles([entry]) else { NSSound.beep(); return }
            showCopyFeedback(for: [id])
            return
        }
        guard let image = store.image(for: id) else { NSSound.beep(); return }
        switch action {
        case .copy:
            guard copyImage(image) else { NSSound.beep(); return }
            showCopyFeedback(for: [id])
        case .pin:
            if !keepsOpen { dismiss(animated: true) }
            pinImage(image)
        case .edit: dismiss(); editImage(image)
        case .recognize: dismiss(); recognizeImage(image)
        case .translate: dismiss(); translateImage(image)
        case .delete, .reveal, .share: break
        }
    }

    /// The selection as files, in the order the cards were picked; otherwise the card in focus.
    private func copyFromKeyboard() {
        guard selection.count > 1 else {
            if let id = selection.first ?? focusedID { perform(.copy, for: id) }
            return
        }
        guard isPresented, feedback == nil else { return }
        let ids = selection
        guard copyFiles(ids.compactMap { id in entries.first { $0.id == id } }) else { NSSound.beep(); return }
        showCopyFeedback(for: ids)
    }

    private func showCopyFeedback(for ids: [UUID]) {
        copiedIDs = Set(ids)
        clothesline?.setCopied(copiedIDs)
        markCopied(copiedIDs, true)
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: Design.ScreenshotShelf.feedbackDelay) } catch { return }
            self?.finishCopyFeedback()
        }
    }

    @objc private func shareSelection(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { share(selection, from: id) }
    }

    /// Opens the system's Share menu under a card. The shelf stays until something is chosen there.
    private func share(_ ids: [UUID], from id: UUID) {
        guard sharing == nil, let exports = try? store.makeExports(for: ids), !exports.isEmpty else { NSSound.beep(); return }
        closePreview()
        let session = ScreenshotShelfShareSession(exports: exports) { [weak self] chosen in
            guard let self else { return }
            sharing = nil
            leftAt = nil
            guard isPresented else { return }
            if chosen, !keepsOpen { dismiss(restoreFocus: false, animated: true) } else { makeKey() }
        }
        sharing = session
        // The menu that asked for this must close first.
        DispatchQueue.main.async { [weak self] in
            guard let self, sharing === session, isPresented, let card = cardView(for: id) ?? contentView else {
                session.cancel()
                return
            }
            session.show(from: card)
        }
    }

    private func cardView(for id: UUID) -> NSView? {
        if let clothesline { return clothesline.pegs[id] }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return (collection.item(at: IndexPath(item: index, section: 0)) as? ScreenshotShelfCard)?.tile
    }

    private func markCopied(_ ids: Set<UUID>, _ copied: Bool) {
        for (index, entry) in entries.enumerated() where ids.contains(entry.id) {
            (collection.item(at: IndexPath(item: index, section: 0)) as? ScreenshotShelfCard)?.tile?.showCopied(copied)
        }
    }

    /// Copies entries as file URLs to their own staged copies, kept for a day so a paste after the cards are gone still works.
    static func copyToPasteboard(_ entries: [ScreenshotShelfStore.Entry], from store: ScreenshotShelfStore,
                                 pasteboard: NSPasteboard = .general) -> Bool {
        guard let exports = try? store.makeExports(for: entries.map(\.id)) else { return false }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(exports.map { $0.pasteboardWriter() }) else {
            exports.forEach { $0.cancel() }
            return false
        }
        exports.forEach { $0.retainForReceiver() }
        return true
    }

    private func finishCopyFeedback() {
        feedback = nil
        // A menu, confirmation or drag the user started meanwhile keeps the shelf open.
        guard keepsOpen || blocksPointerDismissal else { dismiss(animated: true); return }
        let ids = copiedIDs
        copiedIDs = []
        clothesline?.setCopied([])
        markCopied(ids, false)
        if ids.count > 1 { clearSelection() }
    }

    // MARK: Preview

    var previewedID: UUID? { preview?.entryID }

    /// Shows the card the user means: the one under the pointer, unless an arrow key has moved the focus since the pointer did.
    private func togglePreview() {
        guard preview == nil else { closePreview(); return }
        guard isPresented, feedback == nil, activeDrags.isEmpty else { return }
        let pointer = pointerLocation()
        let pointed = pointer == pointerAtLastArrow || !targetFrame.contains(pointer) ? nil
            : entryID(atWindowPoint: convertPoint(fromScreen: pointer))
        guard let id = pointed ?? focusedID else { return }
        showPreview(id)
    }

    private func showPreview(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), let screen = anchorScreen else { return }
        // Arrow keys go on from the card shown.
        focus(index, scrollIntoView: false)
        let shown = preview ?? ScreenshotShelfPreview(level: level, behavior: collectionBehavior)
        preview = shown
        shown.onClick = { [weak self] in self?.closePreview() }
        let entry = entries[index]
        let label = ScreenshotShelfCard.caption(mediaTag: ScreenshotShelfCard.mediaTag(for: entry.kind),
                                                duration: ScreenshotShelfCard.duration(for: entry.kind),
                                                pixels: store.pixelDimensions(for: id), date: entry.date).spoken
        let margin = Design.ScreenshotShelf.Preview.margin
        let area = ScreenshotShelfGeometry.previewArea(beside: targetFrame, edge: edge, visible: screen.visibleFrame)
        shown.show(entry, thumbnail: thumbnail(for: id), label: label, in: area.insetBy(dx: margin, dy: margin),
                   scale: screen.backingScaleFactor)
    }

    private func closePreview() {
        preview?.hide()
        preview = nil
    }

    /// Follows the focus when the card shown was deleted.
    private func refreshPreview() {
        guard let id = preview?.entryID, !entries.contains(where: { $0.id == id }) else { return }
        if isPresented, let focusedID { showPreview(focusedID) } else { closePreview() }
    }

    // MARK: Hover while scrolling

    /// Cards sliding under a still pointer would light up one after another; hold hover until the row settles.
    private func suspendHover() {
        hoverSuspended = true
        for tile in visibleTiles { tile.hoverSuppressed = true }
        hoverResume?.cancel()
        hoverResume = Task { [weak self] in
            do { try await Task.sleep(for: Design.ScreenshotShelf.hoverResumeDelay) } catch { return }
            self?.resumeHover()
        }
    }

    private func resumeHover() {
        hoverResume = nil
        hoverSuspended = false
        let pointer = mouseLocationOutsideOfEventStream
        for tile in visibleTiles {
            tile.hoverSuppressed = false
            tile.updateHover(pointerInWindow: pointer)
        }
    }

    private var visibleTiles: [ScreenshotShelfTile] {
        collection.visibleItems().compactMap { ($0 as? ScreenshotShelfCard)?.tile }
    }

    // MARK: Multi-selection

    /// Plain clicks copy one card and drop the selection; ⌘ toggles a card, ⇧ extends from the last picked card.
    func handleClick(on id: UUID, modifiers: NSEvent.ModifierFlags) {
        guard isPresented, feedback == nil else { return }
        showKeyboardFocus(false)
        if modifiers.contains(.command) {
            if let index = selection.firstIndex(of: id) { selection.remove(at: index) } else { selection.append(id) }
            selectionAnchor = id
        } else if modifiers.contains(.shift), let anchor = selectionAnchor,
                  let from = entries.firstIndex(where: { $0.id == anchor }), let to = entries.firstIndex(where: { $0.id == id }) {
            let range = from <= to ? Array(entries[from...to]) : Array(entries[to...from].reversed())
            for entry in range where !selection.contains(entry.id) { selection.append(entry.id) }
        } else if modifiers.contains(.shift) {
            if !selection.contains(id) { selection.append(id) }
            selectionAnchor = id
        } else {
            clearSelection()
            perform(.copy, for: id)
            return
        }
        refreshSelectionBadges()
    }

    func clearSelection() {
        guard !selection.isEmpty else { return }
        selection = []
        selectionAnchor = nil
        refreshSelectionBadges()
    }

    private func refreshSelectionBadges() {
        clothesline?.setSelection(selection)
        for case let card as ScreenshotShelfCard in collection.visibleItems() {
            guard let path = collection.indexPath(for: card), let entry = entry(at: path.item) else { continue }
            card.tile?.selectionOrder = selection.firstIndex(of: entry.id).map { $0 + 1 }
            card.tile?.selectionActive = !selection.isEmpty
        }
        updateTrashLabel()
    }

    /// The bar's trash names what it will remove: the selected cards, or the whole shelf.
    private func updateTrashLabel() {
        clearButton.updateLocalizedLabel(selection.isEmpty ? L10n.text("screenshotShelf.clearContext")
            : L10n.format("screenshotShelf.deleteSelected", Int64(selection.count)))
    }

    /// With cards selected the bar's trash deletes them, as the Delete key does; otherwise it offers to clear the shelf.
    @objc private func deleteFromBar() {
        if selection.isEmpty { confirmClear() } else { deleteFromKeyboard() }
    }

    private func deleteFromKeyboard() {
        if selection.count > 1 { confirmDeleteSelection() }
        else if let id = selection.first ?? focusedID { perform(.delete, for: id) }
    }

    @objc private func confirmDeleteSelection() {
        let ids = selection
        guard ids.count > 1, !showingConfirmation else { return }
        showingConfirmation = true
        let alert = NSAlert()
        alert.messageText = L10n.format("screenshotShelf.confirmDeleteSelected", Int64(ids.count))
        alert.addButton(withTitle: L10n.text("delete")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            self.showingConfirmation = false
            guard response == .alertFirstButtonReturn else { return }
            self.deleteEntries(ids)
        }
    }

    /// Deletes each record and reports one failure for the batch.
    func deleteEntries(_ ids: [UUID]) {
        let deleted = store.remove(ids)
        clearSelection()
        if deleted > 0 { playDeletionSound() }
        if deleted < ids.count { presentDeleteFailure() }
    }

    /// Brings back what was deleted last, one deletion at a time, and shows where it went.
    private func undoDeletion() {
        guard isPresented, feedback == nil else { return }
        let restored = Set(store.undoRemoval())
        guard let index = entries.firstIndex(where: { restored.contains($0.id) }) else { NSSound.beep(); return }
        showKeyboardFocus(true)
        focus(index, scrollIntoView: true)
        pointerAtLastArrow = pointerLocation()
    }

    @objc private func confirmClear() {
        guard !entries.isEmpty, !showingConfirmation else { return }
        showingConfirmation = true
        let alert = NSAlert()
        alert.messageText = L10n.text("screenshotShelf.confirmClear")
        alert.informativeText = ScreenshotShelfSettings.clearSummary(store)
        alert.addButton(withTitle: L10n.text("screenshotShelf.clear")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            self.showingConfirmation = false
            guard response == .alertFirstButtonReturn else { return }
            // An emptied shelf has nothing left to show, so it closes instead of showing the empty state. The cards stay
            // on screen while it leaves: following each deletion would shrink the bar to its empty frame mid-exit.
            self.observation = nil
            if self.store.clear() {
                self.playDeletionSound()
                self.leaveAfterClearing()
            } else {
                self.observeEntries()
                self.reload(self.store.entries)
                self.presentDeleteFailure()
            }
        }
    }

    private func leaveAfterClearing() {
        guard let clothesline, clothesline.animates else { dismiss(animated: true); return }
        // On the line the cards drop off first; the line leaves once the last one is gone.
        let wait = ScreenshotClotheslineView.fallTime(count: clothesline.pegs.count)
        entries = []
        clotheslineFocus = nil
        selection = []
        updateCount()
        clothesline.show([], showsEmptyMessage: false)
        let id = presentationID
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.presentationID == id else { return }
            self.dismiss(animated: true)
        }
    }

    private func observeEntries() {
        observation = store.$entries.sink { [weak self] in self?.reload($0) }
    }

    private func presentDeleteFailure() {
        showingConfirmation = true
        let alert = NSAlert()
        alert.messageText = L10n.text("screenshotShelf.deleteFailed")
        alert.addButton(withTitle: L10n.text("ok"))
        alert.beginSheetModal(for: self) { [weak self] _ in self?.showingConfirmation = false }
    }

    /// Cards a drag starting on `id` carries: the whole selection in picked order when `id` is part of it.
    func dragIDs(startingAt id: UUID) -> [UUID] {
        selection.count > 1 && selection.contains(id) ? selection : [id]
    }

    func beginDragExports(for ids: [UUID],
                          temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> [ScreenshotShelfDragExport] {
        guard isPresented, feedback == nil, activeDrags.isEmpty, !ids.isEmpty else { return [] }
        let exports = try store.makeExports(for: ids, temporaryDirectory: temporaryDirectory)
        activeDrags = exports
        leftAt = nil
        return exports
    }

    func beginDragExport(for id: UUID,
                         temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> ScreenshotShelfDragExport? {
        try beginDragExports(for: [id], temporaryDirectory: temporaryDirectory).first
    }

    // MARK: Sliding cards along the row

    private func slideCard(_ id: UUID, tile: ScreenshotShelfTile, event: NSEvent) {
        guard isPresented, feedback == nil, activeDrags.isEmpty, slidingID == nil else { return }
        closePreview()
        suspendHover()
        let focused = focusedID, image = tile.image
        let slide = ScreenshotShelfCardSlide(tile: tile, grab: surface.convert(event.locationInWindow, from: nil),
                                             surface: surface, collection: collection)
        slidingID = id
        tile.isPlaceholder = true
        let ending = slide.track(from: event, isValid: { [weak self] in
            self?.isPresented == true && self?.entries.contains { $0.id == id } == true
        }, move: { [weak self] in self?.moveCard(id, to: $0) })
        slidingID = nil
        leftAt = nil
        let place = cardView(for: id) as? ScreenshotShelfTile
        switch ending {
        case .placed:
            commitOrder()
            slide.finish(over: place, animated: animationsEnabled && !Design.Motion.reduced) { place?.isPlaceholder = false }
        case .tornOff(let event):
            let frame = slide.picture.frame
            slide.finish(over: nil, animated: false) {}
            place?.isPlaceholder = false
            entries = arranged(entries)
            collection.reloadData()
            startDrag(id, from: surface, frame: frame, image: image, event: event)
        case .interrupted:
            slide.finish(over: nil, animated: false) {}
            place?.isPlaceholder = false
        }
        if isPresented, let index = entries.firstIndex(where: { $0.id == focused }) { focus(index, scrollIntoView: false) }
    }

    /// Moves a card within the row for now; `commitOrder` makes it last.
    func moveCard(_ id: UUID, to index: Int) {
        let index = max(0, min(entries.count - 1, index))
        guard let current = entries.firstIndex(where: { $0.id == id }), current != index else { return }
        entries.insert(entries.remove(at: current), at: index)
        let from = IndexPath(item: current, section: 0), to = IndexPath(item: index, section: 0)
        guard animationsEnabled, !Design.Motion.reduced else { collection.moveItem(at: from, to: to); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.fast
            collection.animator().moveItem(at: from, to: to)
        }
    }

    func commitOrder() {
        let current = entries.map(\.id)
        guard current != arranged(store.entries).map(\.id) else { return }
        order = current
        didReorder(current)
    }

    private func startDrag(_ id: UUID, from view: NSView, frame: CGRect, image: NSImage?, event: NSEvent) {
        let ids = dragIDs(startingAt: id)
        do {
            let exports = try beginDragExports(for: ids)
            guard !exports.isEmpty else { return }
            closePreview()
            let offset = Design.Space.xs
            let images = dragImages(for: ids, grabbed: id, grabbedImage: image)
            let items = exports.enumerated().map { index, export in
                let item = NSDraggingItem(pasteboardWriter: export.pasteboardWriter())
                let frame = frame.offsetBy(dx: CGFloat(index) * offset, dy: CGFloat(index) * offset)
                item.setDraggingFrame(frame, contents: images[index])
                return item
            }
            view.beginDraggingSession(with: items, event: event, source: self)
            clothesline?.hold(ids)
            // The apps below the line must receive the drop.
            if clothesline != nil { ignoresMouseEvents = true }
        } catch { NSSound.beep() }
    }

    /// The picture each dragged file shows: the grabbed card's own for its file, saved thumbnails for the rest.
    func dragImages(for ids: [UUID], grabbed id: UUID, grabbedImage: NSImage?) -> [NSImage?] {
        ids.map { $0 == id ? grabbedImage : thumbnail(for: $0) }
    }

    private func thumbnail(for id: UUID) -> NSImage? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        return NSImage(contentsOf: store.thumbnailURL(for: entry))
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endDrag(accepted: !operation.isEmpty)
    }

    func endDrag(accepted: Bool) {
        let exports = activeDrags
        activeDrags = []
        leftAt = nil
        clothesline?.returnHeld(clipping: !accepted)
        if accepted {
            exports.forEach { $0.retainForReceiver() }
            clearSelection()
            if !keepsOpen { dismiss(animated: true) }
        } else {
            exports.forEach { $0.cancel() }
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ScreenshotShelfCard.identifier, for: indexPath)
        if let card = item as? ScreenshotShelfCard, let entry = entry(at: indexPath.item) {
            card.showsKeyboardFocus = showsKeyboardFocus
            card.configure(url: store.thumbnailURL(for: entry), entry: entry, copied: copiedIDs.contains(entry.id),
                           selectionOrder: selection.firstIndex(of: entry.id).map { $0 + 1 })
            card.tile?.onClick = { [weak self] modifiers in self?.handleClick(on: entry.id, modifiers: modifiers) }
            card.tile?.onEdit = { [weak self] in self?.perform(.edit, for: entry.id) }
            card.tile?.onPin = { [weak self] in self?.perform(.pin, for: entry.id) }
            card.tile?.onDelete = { [weak self] in self?.perform(.delete, for: entry.id) }
            card.tile?.onDrag = { [weak self] tile, event in self?.startDrag(entry.id, from: tile, frame: tile.bounds, image: tile.image, event: event) }
            card.tile?.slidesVertically = edge.isVertical
            card.tile?.isPlaceholder = slidingID == entry.id
            card.tile?.onSlide = { [weak self] tile, event in self?.slideCard(entry.id, tile: tile, event: event) }
            card.tile?.onToggleSelection = { [weak self] in self?.handleClick(on: entry.id, modifiers: .command) }
            card.tile?.selectionActive = !selection.isEmpty
            card.tile?.hoverSuppressed = hoverSuspended
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        guard let card = item as? ScreenshotShelfCard, let entry = entry(at: indexPath.item) else { return }
        if !card.loadThumbnail() {
            Task { [weak card, store] in
                if let restored = await store.restoreThumbnail(for: entry) { card?.loadRestoredThumbnail(restored) }
            }
        }
        card.showDimensions(store.pixelDimensions(for: entry.id), date: entry.date)
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        if let tile = (item as? ScreenshotShelfCard)?.tile {
            tile.image = nil
            tile.reset()
        }
    }
}
