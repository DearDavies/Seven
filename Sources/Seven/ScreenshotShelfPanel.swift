import AppKit
import Combine
import QuartzCore

@MainActor
final class ScreenshotShelfPanel: NSPanel, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSDraggingSource {
    enum Action: Int, CaseIterable {
        case copy, pin, edit, recognize, save, delete
        var key: String {
            switch self {
            case .copy: "copy"
            case .pin: "screenshotShelf.pin"
            case .edit: "edit"
            case .recognize: "screenshotShelf.recognize"
            case .save: "screenshotShelf.saveAs"
            case .delete: "delete"
            }
        }
    }

    private let store: ScreenshotShelfStore
    private let copyImage: (NSImage) -> Bool
    private let pinImage: (NSImage) -> Void
    private let editImage: (NSImage) -> Void
    private let recognizeImage: (NSImage) -> Void
    private let didDismiss: () -> Void
    private let surface = ScreenshotShelfSurface()
    private let collection = NSCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private var emptyLabel: NSTextField { surface.emptyLabel }

    private var entries: [ScreenshotShelfStore.Entry] = []
    private var observation: AnyCancellable?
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
    private(set) var keepsOpen = false
    private var feedback: Task<Void, Never>?
    private var copiedID: UUID?
    private var tooltip: Task<Void, Never>?
    private var tooltipWindow: NSPanel?
    private weak var hoveredTile: ScreenshotShelfTile?
    private var presentationID = UUID()
    private var isPresented = false
    private var blocksPointerDismissal: Bool {
        keepsOpen || menuDepth > 0 || showingConfirmation || !activeDrags.isEmpty || attachedSheet != nil
    }

    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var animationsEnabled = true

    init(store: ScreenshotShelfStore, copyImage: ((NSImage) -> Bool)? = nil,
         pinImage: @escaping (NSImage) -> Void, editImage: @escaping (NSImage) -> Void = { _ in },
         recognizeImage: @escaping (NSImage) -> Void = { _ in }, didDismiss: @escaping () -> Void) {
        self.store = store
        self.copyImage = copyImage ?? { ScreenshotPasteboard.copy($0) }
        self.pinImage = pinImage
        self.editImage = editImage
        self.recognizeImage = recognizeImage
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
        showsKeyboardFocus = false
        keepsOpen = false
        selection = []
        selectionAnchor = nil
        anchorScreen = screen
        edgeEntryPoint = fromEdge ? pointerLocation() : nil
        armed = fromEdge
        leftAt = nil
        previousKeyWindow = NSApp.keyWindow
        updatePlacement(count: store.entries.count)
        observation = store.$entries.sink { [weak self] in self?.reload($0) }
        let animate = animationsEnabled && !Design.Motion.reduced
        setFrame(animate ? tuckedFrame : targetFrame, display: false)
        alphaValue = animate ? 0 : 1
        makeKeyAndOrderFront(nil)
        makeFirstResponder(collection)
        if animate { animateFrame(targetFrame, alpha: 1, duration: Design.ScreenshotShelf.showDuration) }
        startPointerTracking()
    }

    func dismiss(restoreFocus: Bool = true, animated: Bool = false) {
        guard isPresented else {
            if isVisible, !animated { orderOut(nil); alphaValue = 1 }
            return
        }
        isPresented = false
        presentationID = UUID()
        let id = presentationID
        let windowToRestore = isKeyWindow && restoreFocus ? previousKeyWindow : nil
        previousKeyWindow = nil
        stopPointerTracking()
        hideTooltip()
        feedback?.cancel()
        feedback = nil
        copiedID = nil
        keepsOpen = false
        selection = []
        selectionAnchor = nil
        observation = nil
        if let attachedSheet { endSheet(attachedSheet, returnCode: .cancel) }
        ignoresMouseEvents = true
        let finish: () -> Void = { [weak self, weak windowToRestore] in
            guard let self, self.presentationID == id else { return }
            let restore = self.isKeyWindow
            self.orderOut(nil)
            self.alphaValue = 1
            self.reload([])
            if restore, windowToRestore?.isVisible == true { windowToRestore?.makeKey() }
        }
        if animated, animationsEnabled, !Design.Motion.reduced {
            animateFrame(tuckedFrame, alpha: 0, duration: Design.ScreenshotShelf.hideDuration, completed: finish)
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
        let more = L10n.text("screenshotShelf.more")
        surface.moreButton.toolTip = more
        surface.moreButton.setAccessibilityLabel(more)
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
        case 123: moveFocus(by: -1)
        case 124: moveFocus(by: 1)
        default: return false
        }
        return true
    }

    private func configureContent() {
        contentView = surface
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
        surface.moreButton.target = self
        surface.moreButton.action = #selector(showMoreMenu(_:))
        refreshLanguage()
    }

    private func updatePlacement(count: Int) {
        guard let screen = anchorScreen else { return }
        let size = ScreenshotShelfSurface.windowSize(cardCount: count, emptyWidth: ceil(emptyLabel.intrinsicContentSize.width))
        let gutter = Design.ScreenshotShelf.shadowGutter
        let gap = max(0, Design.ScreenshotShelf.edgeGap - (edge == .bottom ? gutter.bottom : gutter.top))
        let dockTop = edge == .bottom ? ScreenshotShelfEdgeWatcher.bottomDockTop(on: screen) : nil
        targetFrame = ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                          safeTop: screen.safeAreaInsets.top, size: size,
                                                          edgeGap: gap, dockTop: dockTop)
        safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: edge,
                                                           entryPoint: edgeEntryPoint)
    }

    private var tuckedFrame: CGRect {
        let offset = Design.ScreenshotShelf.slideOffset
        return targetFrame.offsetBy(dx: 0, dy: edge == .bottom ? -offset : offset)
    }

    private func animateFrame(_ frame: CGRect, alpha: CGFloat, duration: TimeInterval, completed: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: alpha > 0 ? .easeOut : .easeIn)
            animator().setFrame(frame, display: true)
            animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completed?() }
        }
    }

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
        hideTooltip()
        entries = newEntries
        let present = Set(newEntries.map(\.id))
        selection.removeAll { !present.contains($0) }
        if let anchor = selectionAnchor, !present.contains(anchor) { selectionAnchor = nil }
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
    }

    private func focus(_ index: Int, scrollIntoView: Bool) {
        let path = IndexPath(item: index, section: 0)
        collection.selectionIndexPaths = [path]
        if scrollIntoView {
            collection.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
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
        hideTooltip()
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
            for action in Action.allCases {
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

    /// The More button's menu: keep the shelf open, and clear everything.
    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let keep = NSMenuItem(title: L10n.text("screenshotShelf.keepOpen"), action: #selector(toggleKeepOpen), keyEquivalent: "")
        keep.target = self
        keep.state = keepsOpen ? .on : .off
        menu.addItem(keep)
        menu.addItem(.separator())
        menu.addItem(clearItem())
        return menu
    }

    private func clearItem() -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text("screenshotShelf.clearContext"), action: #selector(confirmClear), keyEquivalent: "")
        item.target = self
        item.isEnabled = !entries.isEmpty
        return item
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        let menu = moreMenu()
        trackContextMenu { menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + Design.Space.xs), in: sender) }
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
        hideTooltip()
        if action == .delete {
            if !store.delete(id) { presentDeleteFailure() }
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
        case .save:
            ScreenshotSaving.save(image, parent: self, preferences: ScreenshotSavePreferences(defaults: .standard, alwaysAsk: true)) {}
        case .delete: break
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
        }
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
        hideTooltip()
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

    private func showTooltip(for entry: ScreenshotShelfStore.Entry, tile: ScreenshotShelfTile) {
        hideTooltip()
        hoveredTile = tile
        guard !blocksPointerDismissal, feedback == nil else { return }
        tooltip = Task { [weak self, weak tile] in
            do { try await Task.sleep(for: Design.ScreenshotShelf.tooltipDelay) } catch { return }
            guard let self, let tile, self.isPresented, !self.blocksPointerDismissal, self.feedback == nil, self.hoveredTile === tile,
                  tile.window === self, self.frame.contains(self.pointerLocation()) else { return }
            self.presentTooltip(entry, tile: tile)
        }
    }

    private func presentTooltip(_ entry: ScreenshotShelfStore.Entry, tile: ScreenshotShelfTile) {
        let date = entry.date.formatted(.relative(presentation: .numeric).locale(L10n.locale))
        let dimensions = store.pixelDimensions(for: entry.id)
        let description = dimensions.map { "\(date) · \(Int($0.width))×\(Int($0.height))" } ?? date
        let label = NSTextField(labelWithString: description)
        let palette = ThemeManager.shared.palette
        label.font = Design.Text.note.nsFont
        label.textColor = palette.inkSecondary
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 2 * Design.Space.s, height: label.frame.height + 2 * Design.Space.xs)
        let card = convertToScreen(tile.convert(tile.bounds, to: nil))
        let below = frame.minY - size.height - Design.Space.xs
        let above = frame.maxY + Design.Space.xs
        var point = CGPoint(x: card.midX - size.width / 2, y: edge == .bottom ? above : below)
        let area = anchorScreen?.visibleFrame ?? frame
        point.x = min(max(point.x, area.minX), max(area.minX, area.maxX - size.width))
        point.y = min(max(point.y, area.minY), max(area.minY, area.maxY - size.height))
        let hint = NSPanel(contentRect: CGRect(origin: point, size: size), styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        let box = NSView(frame: CGRect(origin: .zero, size: size))
        box.wantsLayer = true
        box.layer?.cornerRadius = Design.Space.xs
        effectiveAppearance.performAsCurrentDrawingAppearance { box.layer?.backgroundColor = palette.surfaceRaised.cgColor }
        label.frame.origin = CGPoint(x: Design.Space.s, y: Design.Space.xs)
        box.addSubview(label)
        hint.isOpaque = false
        hint.backgroundColor = .clear
        hint.ignoresMouseEvents = true
        hint.contentView = box
        addChildWindow(hint, ordered: .above)
        tooltipWindow = hint
    }

    private func hideTooltip() {
        tooltip?.cancel()
        tooltip = nil
        hoveredTile = nil
        if let tooltipWindow {
            removeChildWindow(tooltipWindow)
            tooltipWindow.orderOut(nil)
            self.tooltipWindow = nil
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
            card.tile?.onHover = { [weak self] tile, inside in
                if inside { self?.showTooltip(for: entry, tile: tile) }
                else if self?.hoveredTile === tile { self?.hideTooltip() }
            }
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
