import AppKit
import Combine

@MainActor
final class ScreenshotShelfPanel: NSPanel, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let store: ScreenshotShelfStore
    private let copyImage: (NSImage) -> Bool
    private let pinImage: (NSImage) -> Void
    private let didDismiss: () -> Void
    private let collection = NSCollectionView()
    private let scroll = NSScrollView()
    private let layout = NSCollectionViewFlowLayout()
    private let titleLabel = NSTextField(labelWithString: L10n.text("screenshotShelf.title"))
    private let emptyLabel = NSTextField(labelWithString: L10n.text("screenshotShelf.empty"))
    private let pin = NSButton()
    private let clear = NSButton()
    private var entries: [ScreenshotShelfStore.Entry] = []
    private var observation: AnyCancellable?
    private weak var previousKeyWindow: NSWindow?
    private var showingConfirmation = false
    private var edge: ScreenshotShelfPosition = .top

    init(store: ScreenshotShelfStore, copyImage: ((NSImage) -> Bool)? = nil,
         pinImage: @escaping (NSImage) -> Void, didDismiss: @escaping () -> Void) {
        self.store = store
        self.copyImage = copyImage ?? { ScreenshotPasteboard.copy($0) }
        self.pinImage = pinImage
        self.didDismiss = didDismiss
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovable = false
        hasShadow = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        delegate = self
        configureContent()
    }

    override var canBecomeKey: Bool { true }

    func show(on screen: NSScreen, position: ScreenshotShelfPosition) {
        guard !isVisible else { return }
        edge = position.panelEdge
        previousKeyWindow = NSApp.keyWindow
        let horizontal = edge == .top
        layout.scrollDirection = horizontal ? .horizontal : .vertical
        layout.itemSize = NSSize(width: horizontal ? 108 : 112, height: 76)
        scroll.hasHorizontalScroller = horizontal
        scroll.hasVerticalScroller = !horizontal
        let dimension = CGFloat(max(1, min(store.entries.count, horizontal ? 7 : 6)))
        let size = horizontal ? CGSize(width: max(290, dimension * 116 + 24), height: 150)
            : CGSize(width: 166, height: dimension * 84 + 92)
        setFrame(ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                    safeTop: screen.safeAreaInsets.top, size: size), display: false)
        observation = store.$entries.sink { [weak self] entries in self?.reload(entries) }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(collection)
    }

    func dismiss(restoreFocus: Bool = true) {
        guard isVisible else { return }
        let windowToRestore = isKeyWindow && restoreFocus ? previousKeyWindow : nil
        observation = nil
        previousKeyWindow = nil
        if let attachedSheet { endSheet(attachedSheet, returnCode: .cancel) }
        orderOut(nil)
        reload([])
        if windowToRestore?.isVisible == true { windowToRestore?.makeKey() }
        didDismiss()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !showingConfirmation { dismiss(restoreFocus: false) }
    }

    func refreshLanguage() {
        title = L10n.text("screenshotShelf.title")
        titleLabel.stringValue = title
        emptyLabel.stringValue = L10n.text("screenshotShelf.empty")
        pin.title = L10n.text("screenshotShelf.pin")
        clear.title = L10n.text("screenshotShelf.clear")
        collection.setAccessibilityLabel(title)
        reload(entries)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !showingConfirmation, routeKey(event) { return }
        super.sendEvent(event)
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if !event.isARepeat { copySelection() }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 53: dismiss()
        case 36, 76: if !event.isARepeat { copySelection() }
        case 51, 117: if !event.isARepeat { deleteSelection() }
        case 123 where edge == .top, 126 where edge != .top: moveSelection(by: -1)
        case 124 where edge == .top, 125 where edge != .top: moveSelection(by: 1)
        default: return false
        }
        return true
    }

    private func configureContent() {
        let material = NSVisualEffectView()
        material.material = .popover
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 12
        material.layer?.masksToBounds = true
        contentView = material

        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        collection.dataSource = self
        collection.delegate = self
        collection.register(ScreenshotShelfCard.self, forItemWithIdentifier: ScreenshotShelfCard.identifier)
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        pin.target = self
        pin.action = #selector(pinSelection)
        clear.target = self
        clear.action = #selector(confirmClear)

        let actions = NSStackView(views: [pin, clear])
        actions.spacing = 8
        let stack = NSStackView(views: [titleLabel, scroll, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(stack)
        material.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: material.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: material.bottomAnchor, constant: -6),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor)
        ])
        refreshLanguage()
    }

    private var selectedIndex: Int? { collection.selectionIndexPaths.first?.item }
    private var selectedID: UUID? {
        guard let selectedIndex, entries.indices.contains(selectedIndex) else { return nil }
        return entries[selectedIndex].id
    }

    private func reload(_ newEntries: [ScreenshotShelfStore.Entry]) {
        let id = selectedID
        let previousIndex = selectedIndex
        entries = newEntries
        collection.reloadData()
        if !entries.isEmpty {
            let index = entries.firstIndex { $0.id == id } ?? min(previousIndex ?? 0, entries.count - 1)
            select(index, scrollIntoView: id == nil)
        }
        emptyLabel.isHidden = !entries.isEmpty
        updateActions()
    }

    private func select(_ index: Int, scrollIntoView: Bool) {
        let path = IndexPath(item: index, section: 0)
        collection.selectionIndexPaths = [path]
        if scrollIntoView { collection.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge.union(.nearestVerticalEdge)) }
        updateActions()
    }

    private func moveSelection(by offset: Int) {
        guard !entries.isEmpty else { return }
        select(max(0, min(entries.count - 1, (selectedIndex ?? 0) + offset)), scrollIntoView: true)
    }

    private func updateActions() {
        pin.isEnabled = selectedID != nil
        clear.isEnabled = !entries.isEmpty
    }

    private func copySelection() {
        guard let selectedID, let image = store.image(for: selectedID), copyImage(image) else {
            NSSound.beep()
            return
        }
    }

    @objc private func pinSelection() {
        guard let selectedID, let image = store.image(for: selectedID) else { NSSound.beep(); return }
        dismiss()
        pinImage(image)
    }

    private func deleteSelection() {
        guard let selectedID else { return }
        if !store.delete(selectedID) { presentDeleteFailure() }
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

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ScreenshotShelfCard.identifier, for: indexPath)
        if let card = item as? ScreenshotShelfCard, entries.indices.contains(indexPath.item) {
            let entry = entries[indexPath.item]
            card.setImageURL(store.thumbnailURL(for: entry), label: entry.date.formatted(date: .abbreviated, time: .standard))
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { updateActions() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { updateActions() }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        (item as? ScreenshotShelfCard)?.loadThumbnail()
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        item.imageView?.image = nil
    }
}
