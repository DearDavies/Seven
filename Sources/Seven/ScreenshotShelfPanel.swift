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
    private let scroll = NSScrollView()
    private let layout = NSCollectionViewFlowLayout()
    private var scrollTop: NSLayoutConstraint?
    private var scrollBottom: NSLayoutConstraint?
    private let emptyLabel = NSTextField(labelWithString: L10n.text("screenshotShelf.empty"))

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
    private var activeDrag: ScreenshotShelfDragExport?
    private var feedback: Task<Void, Never>?
    private var copiedID: UUID?
    private var tooltip: Task<Void, Never>?
    private var tooltipWindow: NSPanel?
    private weak var hoveredTile: ScreenshotShelfTile?
    private var presentationID = UUID()
    private var isPresented = false
    private var blocksPointerDismissal: Bool {
        menuDepth > 0 || showingConfirmation || activeDrag != nil || attachedSheet != nil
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
        surface.edge = edge
        anchorScreen = screen
        edgeEntryPoint = fromEdge ? pointerLocation() : nil
        armed = fromEdge
        leftAt = nil
        previousKeyWindow = NSApp.keyWindow
        let gutters = ScreenshotShelfSurface.insets(for: edge)
        scrollTop?.constant = gutters.top
        scrollBottom?.constant = -gutters.bottom
        updatePlacement(count: store.entries.count)
        observation = store.$entries.sink { [weak self] in self?.reload($0) }
        let animate = animationsEnabled && !Design.Motion.reduced
        setFrame(animate ? tuckedFrame : targetFrame, display: false)
        alphaValue = animate ? 0 : 1
        makeKeyAndOrderFront(nil)
        makeFirstResponder(collection)
        if animate { animateFrame(targetFrame, alpha: 1) }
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
            animateFrame(tuckedFrame, alpha: 0, completed: finish)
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
        case 53: dismiss(animated: true)
        case 36, 76: if !event.isARepeat, let focusedID { perform(.copy, for: focusedID) }
        case 51, 117: if !event.isARepeat, let focusedID { perform(.delete, for: focusedID) }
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
        layout.minimumLineSpacing = Design.Space.s
        let inset = Design.ScreenshotShelf.inset
        layout.sectionInset = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        collection.dataSource = self
        collection.delegate = self
        collection.register(ScreenshotShelfCard.self, forItemWithIdentifier: ScreenshotShelfCard.identifier)
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.alignment = .center
        emptyLabel.font = Design.Text.body.nsFont
        emptyLabel.textColor = ThemeManager.shared.palette.inkSecondary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(scroll)
        surface.addSubview(emptyLabel)
        let shadow = Design.ScreenshotShelf.shadowInset
        let top = scroll.topAnchor.constraint(equalTo: surface.topAnchor)
        let bottom = scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        scrollTop = top
        scrollBottom = bottom
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: shadow),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -shadow),
            top, bottom,
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -2 * inset)
        ])
        surface.emptyLabel = emptyLabel
        refreshLanguage()
    }

    private func updatePlacement(count: Int) {
        guard let screen = anchorScreen else { return }
        let visibleCount = CGFloat(max(1, min(count, 7)))
        let card = Design.ScreenshotShelf.cardSize
        let inset = Design.ScreenshotShelf.inset * 2
        let gutters = ScreenshotShelfSurface.insets(for: edge)
        let spacing = (visibleCount - 1) * Design.Space.s
        let rowWidth = count == 0 ? max(card.width, emptyLabel.intrinsicContentSize.width) : visibleCount * card.width + spacing
        let size = CGSize(width: rowWidth + inset + gutters.left + gutters.right,
                          height: card.height + inset + gutters.top + gutters.bottom)
        let dockTop = edge == .bottom ? ScreenshotShelfEdgeWatcher.bottomDockTop(on: screen) : nil
        targetFrame = ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                          safeTop: screen.safeAreaInsets.top, size: size,
                                                          edgeGap: Design.ScreenshotShelf.edgeGap, dockTop: dockTop)
        safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: edge,
                                                           entryPoint: edgeEntryPoint)
    }

    private var tuckedFrame: CGRect {
        let offset = Design.ScreenshotShelf.slideOffset
        return targetFrame.offsetBy(dx: 0, dy: edge == .bottom ? -offset : offset)
    }

    private func animateFrame(_ frame: CGRect, alpha: CGFloat, completed: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.ScreenshotShelf.slideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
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
        if let id {
            for action in Action.allCases {
                let item = NSMenuItem(title: L10n.text(action.key), action: #selector(runMenuAction(_:)), keyEquivalent: "")
                item.tag = action.rawValue
                item.representedObject = id
                item.target = self
                menu.addItem(item)
            }
        } else {
            let item = NSMenuItem(title: L10n.text("screenshotShelf.clearContext"), action: #selector(confirmClear), keyEquivalent: "")
            item.target = self
            item.isEnabled = !entries.isEmpty
            menu.autoenablesItems = false
            menu.addItem(item)
        }
        return menu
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
                self?.dismiss(animated: true)
            }
        case .pin: dismiss(animated: true); pinImage(image)
        case .edit: dismiss(); editImage(image)
        case .recognize: dismiss(); recognizeImage(image)
        case .save:
            ScreenshotSaving.save(image, parent: self, preferences: ScreenshotSavePreferences(defaults: .standard, alwaysAsk: true)) {}
        case .delete: break
        }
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

    func beginDragExport(for id: UUID,
                         temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> ScreenshotShelfDragExport? {
        guard isPresented, feedback == nil, activeDrag == nil else { return nil }
        let export = try store.makeDragExport(for: id, temporaryDirectory: temporaryDirectory)
        hideTooltip()
        activeDrag = export
        leftAt = nil
        return export
    }

    private func startDrag(_ id: UUID, from tile: ScreenshotShelfTile, event: NSEvent) {
        do {
            guard let export = try beginDragExport(for: id) else { return }
            let item = NSDraggingItem(pasteboardWriter: export.pasteboardWriter())
            item.setDraggingFrame(tile.bounds, contents: tile.thumbnail.image)
            tile.beginDraggingSession(with: [item], event: event, source: self)
        } catch { NSSound.beep() }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endDrag(accepted: !operation.isEmpty)
    }

    func endDrag(accepted: Bool) {
        let export = activeDrag
        activeDrag = nil
        leftAt = nil
        if accepted {
            export?.retainForReceiver()
            dismiss(animated: true)
        } else {
            export?.cancel()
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
            card.configure(url: store.thumbnailURL(for: entry), date: entry.date, copied: copiedID == entry.id)
            card.tile?.onCopy = { [weak self] in self?.perform(.copy, for: entry.id) }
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
        item.imageView?.image = nil
        if let tile = (item as? ScreenshotShelfCard)?.tile { tile.reset() }
    }
}
