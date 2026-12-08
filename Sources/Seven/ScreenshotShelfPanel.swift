import AppKit
import Combine
import QuartzCore

@MainActor
final class ScreenshotShelfPanel: NSPanel, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSDraggingSource {
    enum Action: Int, CaseIterable {
        case copy, pin, edit, recognize, delete, translate, reveal
        var key: String {
            switch self {
            case .copy: "copy"
            case .pin: "screenshotShelf.pin"
            case .edit: "edit"
            case .recognize: "screenshotShelf.recognize"
            case .delete: "delete"
            case .translate: "imageTranslation.action"
            case .reveal: "screenshotShelf.reveal"
            }
        }

        /// Card menu items; edit, pin and delete live only on the card's hover buttons.
        static let menuActions: [Action] = [.copy, .recognize, .translate, .reveal]
    }

    private let store: ScreenshotShelfStore
    private let copyImage: (NSImage) -> Bool
    private let pinImage: (NSImage) -> Void
    private let editImage: (NSImage) -> Void
    private let recognizeImage: (NSImage) -> Void
    private let translateImage: (NSImage) -> Void
    private let revealFile: (URL) -> Void
    private let didDismiss: () -> Void
    private let surface = ScreenshotShelfSurface()
    /// Clips the bar so it slides out from, and back into, the edge it is attached to.
    private let drawer = NSView()
    private let collection = NSCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private var emptyLabel: NSTextField { surface.emptyLabel }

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
        didSet { if keepsOpen != oldValue { surface.setKeepOpen(keepsOpen, animated: isPresented && animationsEnabled) } }
    }
    private var feedback: Task<Void, Never>?
    private var copiedID: UUID?
    private var presentationID = UUID()
    private var isPresented = false
    private var blocksPointerDismissal: Bool {
        keepsOpen || menuDepth > 0 || showingConfirmation || !activeDrags.isEmpty || attachedSheet != nil
    }

    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var animationsEnabled = true

    init(store: ScreenshotShelfStore, copyImage: ((NSImage) -> Bool)? = nil,
         pinImage: @escaping (NSImage) -> Void, editImage: @escaping (NSImage) -> Void = { _ in },
         recognizeImage: @escaping (NSImage) -> Void = { _ in }, translateImage: @escaping (NSImage) -> Void = { _ in },
         revealFile: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         didDismiss: @escaping () -> Void) {
        self.store = store
        self.copyImage = copyImage ?? { ScreenshotPasteboard.copy($0) }
        self.pinImage = pinImage
        self.editImage = editImage
        self.recognizeImage = recognizeImage
        self.translateImage = translateImage
        self.revealFile = revealFile
        self.didDismiss = didDismiss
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

    func show(on screen: NSScreen, position: ScreenshotShelfPosition, fromEdge: Bool = false) {
        guard !isPresented else { return }
        if isVisible { orderOut(nil) }
        isPresented = true
        presentationID = UUID()
        ignoresMouseEvents = false
        edge = position.panelEdge
        surface.isVertical = edge.isVertical
        layout.scrollDirection = edge.isVertical ? .vertical : .horizontal
        showsKeyboardFocus = false
        keepsOpen = false
        selection = []
        selectionAnchor = nil
        anchorScreen = screen
        edgeEntryPoint = fromEdge ? pointerLocation() : nil
        armed = fromEdge
        leftAt = nil
        previousKeyWindow = NSApp.keyWindow
        updateCount(store.entries.count)
        updatePlacement(count: store.entries.count)
        observation = store.$entries.sink { [weak self] in self?.reload($0) }
        // Published before the store's own value changes, so the new limit comes from the event.
        limitObservation = store.$limits.dropFirst().sink { [weak self] limits in
            guard let self else { return }
            updateCount(entries.count, limit: limits.count)
        }
        let animate = animationsEnabled && !Design.Motion.reduced
        setFrame(targetFrame, display: false)
        // A zero-length group replaces any fade still running from the previous close.
        NSAnimationContext.runAnimationGroup { $0.duration = 0; animator().alphaValue = 1 }
        placeDrawer(shown: !animate)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(collection)
        if animate { slideDrawerOut() }
        startPointerTracking()
    }

    func dismiss(restoreFocus: Bool = true, animated: Bool = false) {
        guard isPresented else {
            if isVisible, !animated { orderOut(nil); alphaValue = 1; placeDrawer(shown: true) }
            return
        }
        isPresented = false
        presentationID = UUID()
        let id = presentationID
        let windowToRestore = isKeyWindow && restoreFocus ? previousKeyWindow : nil
        previousKeyWindow = nil
        stopPointerTracking()
        feedback?.cancel()
        feedback = nil
        copiedID = nil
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
            self.orderOut(nil)
            self.alphaValue = 1
            self.placeDrawer(shown: true)
            self.reload([])
            if restore, windowToRestore?.isVisible == true { windowToRestore?.makeKey() }
        }
        if animated, animationsEnabled, !Design.Motion.reduced {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.ScreenshotShelf.hideDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated { finish() }
            }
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
        surface.keepOpenButton.updateLocalizedLabel(L10n.text("screenshotShelf.keepOpen"))
        surface.keepOpenButton.setAccessibilityValue(L10n.text(keepsOpen ? "pinned" : "unpinned"))
        updateCount(entries.count)
        if isPresented {
            updatePlacement(count: entries.count)
            setFrame(targetFrame, display: true)
        }
        reload(entries)
    }

    override func sendEvent(_ event: NSEvent) {
        if !showingConfirmation, attachedSheet == nil {
            if event.type == .keyDown, routeKey(event) { return }
            if event.type == .leftMouseDown || event.type == .rightMouseDown { showKeyboardFocus(false) }
            if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                let point = collection.convert(event.locationInWindow, from: nil)
                let id = collection.indexPathForItem(at: point).flatMap { entry(at: $0.item)?.id }
                let menu = contextMenu(for: id)
                trackContextMenu { NSMenu.popUpContextMenu(menu, with: event, for: surface) }
                return
            }
        }
        super.sendEvent(event)
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if !event.isARepeat, let focusedID { perform(.copy, for: focusedID) }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if selection.isEmpty { dismiss(animated: true) } else { clearSelection() }
        case 36, 76: if !event.isARepeat, let focusedID { perform(.copy, for: focusedID) }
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

    private func updatePlacement(count: Int) {
        guard let screen = anchorScreen else { return }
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

    /// Offset that hides the bar just past the window edge facing the screen edge (layer space, y up).
    private func drawerOffset(shown: Bool) -> CGVector {
        guard !shown else { return .zero }
        return switch edge {
        case .left: CGVector(dx: -drawer.bounds.width, dy: 0)
        case .right: CGVector(dx: drawer.bounds.width, dy: 0)
        case .top, .manual: CGVector(dx: 0, dy: drawer.bounds.height)
        }
    }

    /// Puts the bar in place, or fully tucked into its edge, without animating.
    private func placeDrawer(shown: Bool) {
        surface.frame = drawer.bounds
        guard let layer = drawer.layer else { return }
        layer.removeAnimation(forKey: Self.slideKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let offset = drawerOffset(shown: shown)
        layer.sublayerTransform = CATransform3DMakeTranslation(offset.dx, offset.dy, 0)
        CATransaction.commit()
    }

    /// Pulls the bar out of its edge on a bounce-free spring. Closing fades in place instead of retracting,
    /// because the bar floats clear of the menu bar and Dock, so there is no visible edge to slide back into.
    /// The motion runs on the layer, so it stays smooth while the card row lays out.
    private func slideDrawerOut() {
        guard let layer = drawer.layer else { return }
        let start = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
        let spring = CASpringAnimation(perceptualDuration: Design.ScreenshotShelf.showDuration, bounce: 0)
        spring.keyPath = "sublayerTransform"
        spring.duration = spring.settlingDuration
        spring.fromValue = NSValue(caTransform3D: start)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = CATransform3DIdentity
        layer.add(spring, forKey: Self.slideKey)
        CATransaction.commit()
    }

    private static let slideKey = "slide"

    private func startPointerTracking() {
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePointerDismissal() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClick = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
            if let self, event.window !== self { self.handleOutsideClick() }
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

    func updatePointerDismissal(at now: ContinuousClock.Instant = .now) {
        guard isPresented else { return }
        let pointer = pointerLocation()
        if targetFrame.contains(pointer) { armed = true }
        guard armed, !blocksPointerDismissal, feedback == nil, !safeFrame.contains(pointer) else { leftAt = nil; return }
        let since = leftAt ?? now
        leftAt = since
        if since.duration(to: now) >= Design.ScreenshotShelf.leaveDelay { dismiss(animated: true) }
    }

    func handleOutsideClick() {
        if !blocksPointerDismissal, !targetFrame.contains(pointerLocation()) { dismiss(restoreFocus: false, animated: true) }
    }

    private var focusedIndex: Int? { collection.selectionIndexPaths.first?.item }
    private var focusedID: UUID? { focusedIndex.flatMap { entry(at: $0)?.id } }

    private func entry(at index: Int) -> ScreenshotShelfStore.Entry? {
        entries.indices.contains(index) ? entries[index] : nil
    }

    private func reload(_ newEntries: [ScreenshotShelfStore.Entry]) {
        let id = focusedID
        let previousIndex = focusedIndex
        let countChanged = entries.count != newEntries.count
        entries = newEntries
        let present = Set(newEntries.map(\.id))
        selection.removeAll { !present.contains($0) }
        if let anchor = selectionAnchor, !present.contains(anchor) { selectionAnchor = nil }
        updateCount(entries.count)
        if isPresented, countChanged {
            let previousFrame = targetFrame
            updatePlacement(count: entries.count)
            if isVisible, previousFrame != targetFrame { setFrame(targetFrame, display: true) }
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
    }

    /// The bar's total against the retention limit, which also decides whether Clear is available.
    /// Digits alone read the same in every language; the tooltip and VoiceOver say what they mean.
    private func updateCount(_ count: Int, limit: Int? = nil) {
        let limit = limit ?? store.limits.count
        surface.countLabel.stringValue = "\(count)/\(limit)"
        let spoken = L10n.format("screenshotShelf.countOfLimit", Int64(count), Int64(limit))
        surface.countLabel.toolTip = spoken
        surface.countLabel.setAccessibilityLabel(spoken)
        surface.countLabel.isHidden = count == 0
        surface.clearButton.isEnabled = count > 0
        updateTrashLabel()
    }

    private func focus(_ index: Int, scrollIntoView: Bool) {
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
    }

    private func showKeyboardFocus(_ visible: Bool) {
        guard showsKeyboardFocus != visible else { return }
        showsKeyboardFocus = visible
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
            let item = NSMenuItem(title: L10n.format("screenshotShelf.deleteSelected", Int64(selection.count)),
                                  action: #selector(confirmDeleteSelection), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        } else if let id {
            for action in Action.menuActions {
                let item = NSMenuItem(title: L10n.text(action.key), action: #selector(runMenuAction(_:)), keyEquivalent: "")
                item.tag = action.rawValue
                item.representedObject = id
                item.target = self
                menu.addItem(item)
            }
        } else {
            menu.addItem(clearItem())
        }
        return menu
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
            if !store.delete(id) { presentDeleteFailure() }
            return
        }
        if action == .reveal {
            guard let file = store.revealableFile(for: id) else { NSSound.beep(); return }
            dismiss()
            revealFile(file)
            return
        }
        guard let image = store.image(for: id) else { NSSound.beep(); return }
        switch action {
        case .copy:
            guard copyImage(image) else { NSSound.beep(); return }
            copiedID = id
            if let index = entries.firstIndex(where: { $0.id == id }) {
                (collection.item(at: IndexPath(item: index, section: 0)) as? ScreenshotShelfCard)?.tile?.showCopied(true)
            }
            feedback = Task { [weak self] in
                do { try await Task.sleep(for: Design.ScreenshotShelf.feedbackDelay) } catch { return }
                self?.finishCopyFeedback()
            }
        case .pin:
            if !keepsOpen { dismiss(animated: true) }
            pinImage(image)
        case .edit: dismiss(); editImage(image)
        case .recognize: dismiss(); recognizeImage(image)
        case .translate: dismiss(); translateImage(image)
        case .delete, .reveal: break
        }
    }

    private func finishCopyFeedback() {
        feedback = nil
        guard keepsOpen else { dismiss(animated: true); return }
        let id = copiedID
        copiedID = nil
        if let index = entries.firstIndex(where: { $0.id == id }) {
            (collection.item(at: IndexPath(item: index, section: 0)) as? ScreenshotShelfCard)?.tile?.showCopied(false)
        }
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
        for case let card as ScreenshotShelfCard in collection.visibleItems() {
            guard let path = collection.indexPath(for: card), let entry = entry(at: path.item) else { continue }
            card.tile?.selectionOrder = selection.firstIndex(of: entry.id).map { $0 + 1 }
            card.tile?.selectionActive = !selection.isEmpty
        }
        updateTrashLabel()
    }

    /// The bar's trash names what it will remove: the selected cards, or the whole shelf.
    private func updateTrashLabel() {
        surface.clearButton.updateLocalizedLabel(selection.isEmpty ? L10n.text("screenshotShelf.clearContext")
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
        var failed = false
        for id in ids where !store.delete(id) { failed = true }
        clearSelection()
        if failed { presentDeleteFailure() }
    }

    @objc private func confirmClear() {
        guard !entries.isEmpty, !showingConfirmation else { return }
        showingConfirmation = true
        let alert = NSAlert()
        alert.messageText = L10n.text("screenshotShelf.confirmClear")
        alert.addButton(withTitle: L10n.text("screenshotShelf.clear")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            self.showingConfirmation = false
            if response == .alertFirstButtonReturn, !self.store.clear() { self.presentDeleteFailure() }
        }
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
        var exports: [ScreenshotShelfDragExport] = []
        do {
            for id in ids { exports.append(try store.makeDragExport(for: id, temporaryDirectory: temporaryDirectory)) }
        } catch {
            exports.forEach { $0.cancel() }
            throw error
        }
        activeDrags = exports
        leftAt = nil
        return exports
    }

    func beginDragExport(for id: UUID,
                         temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> ScreenshotShelfDragExport? {
        try beginDragExports(for: [id], temporaryDirectory: temporaryDirectory).first
    }

    private func startDrag(_ id: UUID, from tile: ScreenshotShelfTile, event: NSEvent) {
        let ids = dragIDs(startingAt: id)
        do {
            let exports = try beginDragExports(for: ids)
            guard !exports.isEmpty else { return }
            let offset = Design.Space.xs
            let items = exports.enumerated().map { index, export in
                let item = NSDraggingItem(pasteboardWriter: export.pasteboardWriter())
                let frame = tile.bounds.offsetBy(dx: CGFloat(index) * offset, dy: CGFloat(index) * offset)
                let image = index == 0 ? tile.image : thumbnail(for: ids[index])
                item.setDraggingFrame(frame, contents: image)
                return item
            }
            tile.beginDraggingSession(with: items, event: event, source: self)
        } catch { NSSound.beep() }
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
            card.configure(url: store.thumbnailURL(for: entry), entry: entry, copied: copiedID == entry.id,
                           selectionOrder: selection.firstIndex(of: entry.id).map { $0 + 1 })
            card.tile?.onClick = { [weak self] modifiers in self?.handleClick(on: entry.id, modifiers: modifiers) }
            card.tile?.onEdit = { [weak self] in self?.perform(.edit, for: entry.id) }
            card.tile?.onPin = { [weak self] in self?.perform(.pin, for: entry.id) }
            card.tile?.onDelete = { [weak self] in self?.perform(.delete, for: entry.id) }
            card.tile?.onDrag = { [weak self] tile, event in self?.startDrag(entry.id, from: tile, event: event) }
            card.tile?.onToggleSelection = { [weak self] in self?.handleClick(on: entry.id, modifiers: .command) }
            card.tile?.selectionActive = !selection.isEmpty
            card.tile?.hoverSuppressed = hoverSuspended
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        guard let card = item as? ScreenshotShelfCard, let entry = entry(at: indexPath.item) else { return }
        card.loadThumbnail()
        card.showDimensions(store.pixelDimensions(for: entry.id), date: entry.date)
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        if let tile = (item as? ScreenshotShelfCard)?.tile {
            tile.image = nil
            tile.reset()
        }
    }
}
