import AppKit
import Combine
import Quartz
import QuartzCore

@MainActor
final class ScreenshotShelfPanel: NSPanel, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSDraggingSource,
    NSSearchFieldDelegate {
    enum Action: Int, CaseIterable {
        // Menu items carry these as tags, so none is 0, the tag of separators and the details line.
        case copy = 1, pin, edit, recognize, delete, translate, reveal, share, open, move, preview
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
            case .open: "screenshotShelf.open"
            case .move: "screenshotShelf.group.move"
            case .preview: "screenshotShelf.preview"
            }
        }

        /// One menu for both styles, in groups split by separators: using the entry, what Seven does with it, sorting it on
        /// the shelf, handing it to the system, and deleting it. Groups with nothing for the entry are left out.
        /// `sorts` is false where the shelf shows no groups to sort into.
        static func menu(for entry: ScreenshotShelfStore.Entry, sorts: Bool = true) -> [[Action]] {
            let seven: [Action] = entry.isImage ? [.edit, .pin, .recognize, .translate] : entry.kind == .text ? [.translate, .pin] : []
            return [[.copy] + (entry.kind == .text ? [] : [.open]), seven, sorts ? [.move] : [],
                    [.preview, .share] + (entry.isText ? [] : [.reveal]), [.delete]].filter { !$0.isEmpty }
        }
    }

    /// A group's name being typed: a new group, which then takes `entries`, or the one being renamed.
    private struct Naming {
        var group: UUID?
        var entries: [UUID] = []
    }

    private struct GroupMove {
        let entries: [UUID]
        let group: UUID?
    }

    private struct ResizeSession {
        enum Mode {
            case count(startFrame: CGRect, startCount: Int, minCards: Int, maxCards: Int, minLength: CGFloat, maxLength: CGFloat)
            case cardScale(startCardSize: CGSize, startFrame: CGRect, minWidth: CGFloat, maxWidth: CGFloat)
        }

        let edge: ScreenshotShelfGeometry.ResizeEdge
        let startPoint: CGPoint
        let mode: Mode
        let isHardware: Bool
        var didDrag = false
    }

    private let store: ScreenshotShelfStore
    private let copyImage: (NSImage) -> Bool
    private let copyFiles: ([ScreenshotShelfStore.Entry]) -> Bool
    private let pinImage: (NSImage) -> Void
    private let editImage: (NSImage) -> Void
    private let recognizeImage: (NSImage) -> Void
    private let translateImage: (NSImage) -> Void
    private let revealFile: ([URL]) -> Void
    private let translateText: (String) -> Void
    private let openFiles: ([URL]) -> Void
    private let openSettings: () -> Void
    private let editSmartList: (UUID?) -> Void
    private let openLink: (URL) -> Void
    private let didDismiss: () -> Void
    private let didFinishDismiss: () -> Void
    private let surface = ScreenshotShelfSurface()
    /// Clips the bar so it slides out from, and back into, the edge it is attached to.
    private let drawer = NSView()
    private let collection = NSCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    let style: ScreenshotShelfStyle
    let bar: ScreenshotShelfBar
    /// Compact mode hides groups and search in both styles (the clothesline swaps the floating bar for its hanging tag).
    private var hasFullBar: Bool { bar == .full }
    private var showsFloatingBar: Bool { clothesline != nil && hasFullBar }
    private let clothesline: ScreenshotClotheslineView?
    private var emptyLabel: NSTextField { surface.emptyLabel }
    private var activeCountLabel: NSTextField { clothesline?.countLabel ?? surface.countLabel }
    private var activeKeepOpenButton: AnimatedSymbolButton { clothesline?.keepOpenButton ?? surface.keepOpenButton }
    private var activeClearButton: SymbolButton { clothesline?.clearButton ?? surface.clearButton }
    /// The clothesline's keyboard focus; the card row keeps its own in the collection view.
    private var clotheslineFocus: UUID?

    /// What the current filter shows, in the order it hangs.
    private var entries: [ScreenshotShelfStore.Entry] = []
    /// Everything on the shelf. The bar's size follows this, so switching groups does not resize it.
    private var totalCount = 0
    private(set) var filter = ScreenshotShelfFilter.all
    private var groups: [ScreenshotShelfGroup] = []
    private var naming: Naming?
    /// What the user is looking for in the current view; empty shows everything. Cleared whenever the shelf closes.
    private(set) var query = ""
    private var searchField: ScreenshotShelfSearchField?
    private var observation: AnyCancellable?
    private var groupObservation: AnyCancellable?
    /// Since when the pointer has asked for the tray to open or close.
    private weak var previousKeyWindow: NSWindow?
    /// The app that had the keyboard before the shelf took it; nil when the system did not say.
    private(set) var keyboardSource: pid_t?
    var keyboardOwner: () -> pid_t? = { nil }
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// False while Seven comes forward only to pass the keyboard on to another app.
    var mayTakeKeyboard: () -> Bool = { true }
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
            if let clothesline, clothesline.showsTag {
                clothesline.setKeepOpen(keepsOpen, animated: animated)
            } else {
                surface.setKeepOpen(keepsOpen, animated: animated)
            }
        }
    }
    private var feedback: Task<Void, Never>?
    /// While the shelf gives up the keyboard for a paste, which is not the user leaving it, or a click must not take it back.
    private var yieldsKeyboard = false
    private var copiedIDs: Set<UUID> = []
    let quickLook = ScreenshotShelfQuickLook()
    /// The entry the system's Quick Look panel shows; nil while it is closed.
    private(set) var previewedID: UUID?
    /// The app in front when the preview opened; another one coming forward means the user left.
    private var previewFront: NSRunningApplication?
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
    /// Keeps the floating clothesline toolbar receiving mouse events while a press started inside it is held.
    private var holdsToolbarPointer = false
    private var toolbarPressWasHardware = false
    private var resizeSession: ResizeSession?
    private var blocksPointerDismissal: Bool {
        keepsOpen || menuDepth > 0 || showingConfirmation || !activeDrags.isEmpty || attachedSheet != nil || sharing != nil || slidingID != nil || naming != nil
            || resizeSession != nil || holdsToolbarPointer || clothesline?.isTagPressed == true || clothesline?.isCardSliding == true || searchField?.isEditing == true
    }

    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// Where ⌘V takes contents from.
    var clipboard: NSPasteboard = .general
    var animationsEnabled = true
    /// Whether a plain click also pastes what it copied; asked at each click, so a change in Settings applies to an open shelf.
    var pastesOnClick: () -> Bool = { false }
    /// Pastes what was just copied, once the shelf has let go of the keyboard: into the given window of Seven's own, or
    /// wherever the keyboard goes. The rect is the card's place on screen.
    var pasteCopied: (NSWindow?, CGRect) -> Void = { _, _ in }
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
    /// Preferred visible card count per orientation (`isVertical`), kept by the owner between openings; nil uses the default.
    var visibleCardsLimit: (Bool) -> Int? = { _ in nil }
    var didChangeVisibleCardsLimit: (Bool, Int?) -> Void = { _, _ in }
    /// Preferred card width per orientation (`isVertical`), kept by the owner between openings; nil uses the default.
    var cardWidthLimit: (Bool) -> CGFloat? = { _ in nil }
    var didChangeCardWidthLimit: (Bool, CGFloat?) -> Void = { _, _ in }
    private var slidingID: UUID?

    init(store: ScreenshotShelfStore, style: ScreenshotShelfStyle = .cards, bar: ScreenshotShelfBar = .full, copyImage: ((NSImage) -> Bool)? = nil,
         copyFiles: (([ScreenshotShelfStore.Entry]) -> Bool)? = nil,
         pinImage: @escaping (NSImage) -> Void, editImage: @escaping (NSImage) -> Void = { _ in },
         recognizeImage: @escaping (NSImage) -> Void = { _ in }, translateImage: @escaping (NSImage) -> Void = { _ in },
         translateText: @escaping (String) -> Void = { _ in },
         revealFile: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
         openFiles: @escaping ([URL]) -> Void = { $0.forEach { NSWorkspace.shared.open($0) } },
         openLink: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         openSettings: @escaping () -> Void = {},
         editSmartList: @escaping (UUID?) -> Void = { _ in },
         didDismiss: @escaping () -> Void,
         didFinishDismiss: @escaping () -> Void = {}) {
        self.store = store
        self.style = style
        self.bar = bar
        clothesline = style == .clothesline ? ScreenshotClotheslineView(showsTag: bar == .compact) : nil
        self.copyImage = copyImage ?? { ScreenshotPasteboard.copy($0) }
        self.copyFiles = copyFiles ?? { [store] in Self.copyToPasteboard($0, from: store) }
        self.pinImage = pinImage
        self.editImage = editImage
        self.recognizeImage = recognizeImage
        self.translateImage = translateImage
        self.revealFile = revealFile
        self.translateText = translateText
        self.openFiles = openFiles
        self.openLink = openLink
        self.openSettings = openSettings
        self.editSmartList = editSmartList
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
        acceptsMouseMovedEvents = clothesline == nil
        delegate = self
        configureContent()
    }

    override var canBecomeKey: Bool { !yieldsKeyboard && mayTakeKeyboard() }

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
        surface.edge = edge
        layout.scrollDirection = edge.isVertical ? .vertical : .horizontal
        showsKeyboardFocus = false
        keepsOpen = false
        holdsToolbarPointer = false
        toolbarPressWasHardware = false
        cancelResize()
        selection = []
        selectionAnchor = nil
        anchorScreen = screen
        awaitsPointer = fromEdge && clothesline != nil && position.isVertical
        edgeEntryPoint = fromEdge && !awaitsPointer ? pointerLocation() : nil
        armed = fromEdge && !awaitsPointer
        pointerAtLastArrow = nil
        leftAt = nil
        if keyWindow !== self { noteKeyboard(in: keyWindow) }
        // Always opens on everything, whatever was shown last.
        filter = .all
        groups = store.groups
        totalCount = store.entries.count
        entries = visible(store.entries)
        refreshGroups()
        updateCount()
        if clothesline == nil { applyCardSize(resolvedCardSize(on: screen)) }
        updatePlacement()
        if let clothesline {
            clothesline.animates = animate
            applyFrame(room: 0)
            clotheslineFocus = entries.first?.id
            // Turning around mid-close keeps the cards as they hang; otherwise they swing as the line comes down.
            clothesline.setCopied([])
            clothesline.show(entries, opening: !resumes)
        }
        observeEntries()
        // Published before the store's own value changes, so the groups come from the event.
        groupObservation = store.$groups.dropFirst().sink { [weak self] in self?.groupsChanged($0) }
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

    private func noteKeyboard(in window: NSWindow?) {
        previousKeyWindow = window
        keyboardSource = window == nil ? keyboardOwner() : ProcessInfo.processInfo.processIdentifier
    }

    func dismiss(restoreFocus: Bool = true, animated: Bool = false) {
        guard isPresented else {
            if isVisible, !animated { isClosing = false; orderOut(nil); alphaValue = 1; restDrawer() }
            return
        }
        isPresented = false
        presentationID = UUID()
        endNaming()
        endSearch(reloading: false)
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
        holdsToolbarPointer = false
        toolbarPressWasHardware = false
        cancelResize()
        selection = []
        selectionAnchor = nil
        observation = nil
        groupObservation = nil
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
        commitNaming()
        // Ordering the Quick Look panel in drops the keyboard while another app stays in front; the shelf takes it back. A click
        // anywhere else is caught as one outside the shelf, and switching apps brings another one forward.
        if previewedID != nil, isPresented, NSWorkspace.shared.frontmostApplication == previewFront {
            DispatchQueue.main.async { [weak self] in
                guard let self, previewedID != nil, isPresented, !isKeyWindow else { return }
                makeKey()
            }
            return
        }
        if !yieldsKeyboard, !blocksPointerDismissal, !isOnPreview { dismiss(restoreFocus: false, animated: true) }
        // Runs once the next window has the keyboard; none of Seven's does when another app took it.
        DispatchQueue.main.async { [weak self] in
            guard let self, isPresented, !isKeyWindow else { return }
            previousKeyWindow = NSApp.keyWindow
        }
    }

    /// A click in the Quick Look panel stays with the preview, so it does not mean the user has left the shelf.
    private var isOnPreview: Bool {
        guard previewedID != nil, let panel = ScreenshotShelfQuickLook.openPanel else { return false }
        return panel.frame.contains(pointerLocation())
    }

    func refreshLanguage() {
        title = L10n.text("screenshotShelf.title")
        refreshGroups()
        collection.setAccessibilityLabel(title)
        clothesline?.refreshLanguage(title: title)
        activeKeepOpenButton.updateLocalizedLabel(L10n.text("screenshotShelf.keepOpen"))
        activeKeepOpenButton.setAccessibilityValue(L10n.text(keepsOpen ? "pinned" : "unpinned"))
        updateCount()
        if isPresented {
            updatePlacement()
            applyFrame(room: travelRoom)
            reload(store.entries)
        } else {
            reload([])
        }
    }

    override func sendEvent(_ event: NSEvent) {
        var startedToolbarPress = false
        defer {
            // Native controls such as NSTextView and NSButton finish their tracking loop before sendEvent returns.
            if startedToolbarPress, toolbarPressWasHardware, (NSEvent.pressedMouseButtons & 1) == 0 {
                holdsToolbarPointer = false
                toolbarPressWasHardware = false
            }
        }
        if resizeSession != nil {
            if event.type == .leftMouseDragged {
                updateResize(toScreenPoint: screenPoint(for: event))
                return
            }
            if event.type == .leftMouseUp {
                endResize()
                return
            }
        }
        if !showingConfirmation, attachedSheet == nil {
            if event.type == .mouseMoved, clothesline == nil {
                surface.updatePointerCursor(atWindowPoint: event.locationInWindow)
            }
            if event.type == .keyDown, routeKey(event) { return }
            if event.type == .leftMouseUp {
                holdsToolbarPointer = false
                toolbarPressWasHardware = false
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                // The user may have moved to another window since a kept-open shelf last had the keyboard.
                if !isKeyWindow, feedback == nil { noteKeyboard(in: NSApp.keyWindow) }
                showKeyboardFocus(false)
                // A gap on the line that the pointer reached before the window let go of it is still outside the shelf.
                if !contains(convertPoint(toScreen: event.locationInWindow)) {
                    handleOutsideClick()
                    return
                }
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
                   showsFloatingBar, onToolbar(event.locationInWindow) {
                    holdsToolbarPointer = true
                    toolbarPressWasHardware = event.timestamp != 0
                    startedToolbarPress = true
                }
                if naming != nil {
                    let hit = contentView?.hitTest(event.locationInWindow)
                    if hit is ScreenshotShelfNameField || hit is NSTextView { super.sendEvent(event); return }
                    commitNaming()
                }
                // The cards and the bar take no keyboard focus, so a click on them would leave it in the field.
                if let searchField, searchField.isEditing,
                   contentView?.hitTest(event.locationInWindow)?.isDescendant(of: searchField) != true {
                    makeFirstResponder(clothesline ?? collection)
                }
                if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
                   clothesline == nil, naming == nil, feedback == nil, activeDrags.isEmpty, slidingID == nil,
                   let target = resizeTarget(atWindowPoint: event.locationInWindow) {
                    beginResize(target: target, atScreenPoint: screenPoint(for: event),
                                isHardware: event.timestamp != 0)
                    return
                }
            }
            if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                let point = event.locationInWindow
                let menu: NSMenu
                if hasFullBar, surface.trayRect.contains(surface.convert(point, from: nil)) {
                    guard case .group(let id) = surface.tray.tab(atWindowPoint: point)?.filter else { return }
                    menu = groupMenu(for: id)
                } else {
                    menu = contextMenu(for: entryID(atWindowPoint: point))
                }
                trackContextMenu { NSMenu.popUpContextMenu(menu, with: event, for: clothesline ?? surface) }
                return
            }
        }
        // Cards ignore clicks while the checkmark shows, so one then must not take the keyboard from where a paste went.
        if event.type == .leftMouseDown, feedback != nil, !isKeyWindow, entryID(atWindowPoint: event.locationInWindow) != nil {
            yieldsKeyboard = true
            defer { yieldsKeyboard = false }
            super.sendEvent(event)
            return
        }
        super.sendEvent(event)
    }

    func entryID(atWindowPoint point: CGPoint) -> UUID? {
        if let clothesline { return clothesline.entryID(at: clothesline.convert(point, from: nil)) }
        // A card scrolled partly out of view still runs on under the bar's controls; only the visible part counts.
        guard surface.scroll.frame.contains(surface.convert(point, from: nil)) else { return nil }
        return collection.indexPathForItem(at: collection.convert(point, from: nil)).flatMap { entry(at: $0.item)?.id }
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        guard naming == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Typing in the search field stays there; the field handles Return and Esc.
        if searchField?.isEditing == true { return false }
        if searchField != nil, modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            beginSearch()
            return true
        }
        // Typing anywhere else starts a search, and the key goes on to the field so an input method can take it.
        if searchField != nil, modifiers.isEmpty || modifiers == .shift, Self.startsSearch(event) {
            beginSearch()
            return false
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if !event.isARepeat { copyFromKeyboard() }
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            if !event.isARepeat { undoDeletion() }
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            if !event.isARepeat { paste() }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if previewedID != nil { closePreview() } else if selection.isEmpty { dismiss(animated: true) } else { clearSelection() }
        case 49 where !(firstResponder is NSButton): if !event.isARepeat { togglePreview() }
        case 36, 76: if !event.isARepeat { copyFromKeyboard() }
        case 51, 117: if !event.isARepeat { deleteFromKeyboard() }
        case 123 where !edge.isVertical, 126 where edge.isVertical: moveFocus(by: -1)
        case 124 where !edge.isVertical, 125 where edge.isVertical: moveFocus(by: 1)
        default: return false
        }
        return true
    }

    /// A key that types a character: not Space, which previews, nor a control or function key.
    private static func startsSearch(_ event: NSEvent) -> Bool {
        guard let scalar = event.characters?.unicodeScalars.first, scalar != " " else { return false }
        return !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
    }

    private func configureContent() {
        drawer.wantsLayer = true
        drawer.layer?.masksToBounds = true
        if let clothesline {
            configureClothesline(clothesline)
            if showsFloatingBar {
                surface.floatsAboveLine = true
                drawer.addSubview(surface)
                ThemeManager.shared.register(surface)
                configureBar()
            }
        } else {
            surface.autoresizingMask = [.width, .height]
            configureCards()
            drawer.addSubview(surface)
            ThemeManager.shared.register(surface)
            configureBar()
        }
        contentView = drawer
        refreshLanguage()
    }

    private func configureCards() {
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
    }

    private func configureBar() {
        surface.keepOpenButton.target = self
        surface.keepOpenButton.action = #selector(toggleKeepOpen)
        surface.clearButton.target = self
        surface.clearButton.action = #selector(deleteFromBar)
        surface.settingsButton.target = self
        surface.settingsButton.action = #selector(showSettings)
        surface.tray.onPick = { [weak self] in self?.show($0) }
        surface.tray.onAdd = { [weak self] in self?.showNewListMenu(below: $0) }
        surface.tray.onName = { [weak self] in self?.finishNaming($0, isFinal: $1) ?? true }
        surface.tray.onPicker = { [weak self] in self?.showGroupPicker(below: $0) }
        surface.showsTray = hasFullBar
        if hasFullBar { makeSearchField() }
    }

    private func configureClothesline(_ clothesline: ScreenshotClotheslineView) {
        drawer.addSubview(clothesline)
        clothesline.thumbnail = { [store] in store.thumbnail(for: $0, paper: .hanging) }
        clothesline.coverSize = { [store] in store.thumbnailSize(for: $0) }
        clothesline.restoreThumbnail = { [store] entry in
            guard await store.restoreThumbnail(for: entry) != nil else { return nil }
            return store.thumbnail(for: entry, paper: .hanging)
        }
        clothesline.pixelDimensions = { [store] in store.pixelDimensions(for: $0) }
        clothesline.onClick = { [weak self] id, modifiers in self?.handleClick(on: id, modifiers: modifiers) }
        clothesline.onAction = { [weak self] action, id in self?.perform(action, for: id) }
        clothesline.onReorder = { [weak self] order in
            guard let self else { return }
            keepOrder(ofVisible: order)
            entries = arranged(entries)
        }
        clothesline.onTagMove = { [weak self] in self?.didMoveClotheslineTag($0) }
        clothesline.onDrag = { [weak self] id, peg, event in
            let frame = peg.pictureFrame.offsetBy(dx: peg.pulled.dx, dy: peg.pulled.dy)
            self?.startDrag(id, from: peg, frame: frame, image: peg.image, event: event)
        }
        if clothesline.showsTag {
            clothesline.keepOpenButton?.target = self
            clothesline.keepOpenButton?.action = #selector(toggleKeepOpen)
            clothesline.clearButton?.target = self
            clothesline.clearButton?.action = #selector(deleteFromBar)
            clothesline.settingsButton?.target = self
            clothesline.settingsButton?.action = #selector(showSettings)
        }
    }

    private var edgeGap: CGFloat {
        let gutter = Design.ScreenshotShelf.shadowGutter
        let facing: CGFloat = switch edge {
        case .left: gutter.left
        case .right: gutter.right
        case .top, .manual: gutter.top
        }
        return max(0, Design.ScreenshotShelf.edgeGap - facing)
    }

    private func maximumFittingCards(on screen: NSScreen) -> Int {
        if edge.isVertical {
            let room = ScreenshotShelfGeometry.sideColumnRoom(screen: screen.frame, visible: screen.visibleFrame,
                                                              safeTop: screen.safeAreaInsets.top, edgeGap: edgeGap)
            return surface.cardsFitting(columnLength: room)
        }
        return surface.cardsFitting(rowLength: screen.visibleFrame.width)
    }

    private func minimumCards(on screen: NSScreen, maxFitting: Int) -> Int {
        guard !edge.isVertical, hasFullBar else { return 1 }
        return min(maxFitting, surface.cardsCovering(rowLength: Design.ScreenshotShelf.minimumFullRowWidth))
    }

    private func panelSize(forLimit limit: Int, fixedToLimit: Bool) -> CGSize {
        let count = totalCount == 0 ? 0 : (fixedToLimit ? max(totalCount, limit) : totalCount)
        var size = surface.windowSize(cardCount: count, limit: limit)
        if !edge.isVertical {
            // A short row still leaves its groups room, up to the length of a full one.
            let longest = surface.windowSize(cardCount: limit, limit: limit).width
            size.width = max(size.width, min(ceil(surface.fullLineLength), longest))
        }
        return size
    }

    private func panelLength(forLimit limit: Int, fixedToLimit: Bool) -> CGFloat {
        let size = panelSize(forLimit: limit, fixedToLimit: fixedToLimit)
        return edge.isVertical ? size.height : size.width
    }

    private func resizeBounds(on screen: NSScreen) -> (minCards: Int, maxCards: Int, minLength: CGFloat, maxLength: CGFloat)? {
        guard clothesline == nil, totalCount > 0 else { return nil }
        let maxFitting = maximumFittingCards(on: screen)
        let minCards = minimumCards(on: screen, maxFitting: maxFitting)
        let maxCards = maxFitting
        guard minCards < maxCards else { return nil }
        let minLength = panelLength(forLimit: minCards, fixedToLimit: true)
        let maxLength = panelLength(forLimit: maxCards, fixedToLimit: true)
        guard maxLength > minLength + 1 else { return nil }
        return (minCards, maxCards, minLength, maxLength)
    }

    private func maximumCardWidth(on screen: NSScreen) -> CGFloat {
        let shelf = Design.ScreenshotShelf.self
        let gutter = shelf.shadowGutter
        let ratio = shelf.cardSize.width / shelf.cardSize.height
        let screenCap: CGFloat
        if edge.isVertical {
            let maxWidth = screen.visibleFrame.width - 2 * edgeGap - gutter.left - gutter.right - 2 * shelf.barInset
            let columnRoom = ScreenshotShelfGeometry.sideColumnRoom(screen: screen.frame, visible: screen.visibleFrame,
                                                                    safeTop: screen.safeAreaInsets.top, edgeGap: edgeGap)
            let verticalFixed = gutter.top + gutter.bottom + (hasFullBar ? ScreenshotShelfSurface.lineHeight : shelf.barInset)
                + ScreenshotShelfSurface.lineHeight
            let maxHeight = columnRoom - verticalFixed
            screenCap = min(maxWidth, maxHeight * ratio)
        } else {
            let rowRoom = ScreenshotShelfGeometry.sideColumnRoom(screen: screen.frame, visible: screen.visibleFrame,
                                                                 safeTop: screen.safeAreaInsets.top, edgeGap: edgeGap)
            let verticalFixed = gutter.top + gutter.bottom
                + (hasFullBar ? shelf.barInset + ScreenshotShelfSurface.lineHeight : 2 * shelf.barInset)
            let maxHeight = rowRoom - verticalFixed
            let maxWidth = screen.visibleFrame.width - gutter.left - gutter.right - 2 * shelf.barInset
            screenCap = min(maxWidth, maxHeight * ratio)
        }
        return max(shelf.minimumCardWidth, min(shelf.maximumCardWidth, screenCap))
    }

    private func resolvedCardSize(on screen: NSScreen) -> CGSize {
        let preferred = cardWidthLimit(edge.isVertical) ?? Design.ScreenshotShelf.cardSize.width
        return ScreenshotShelfGeometry.cardSize(forWidth: preferred, maxWidth: maximumCardWidth(on: screen))
    }

    private func applyCardSize(_ newSize: CGSize) {
        guard clothesline == nil else { return }
        if surface.cardSize != newSize { surface.cardSize = newSize }
        if layout.itemSize != newSize {
            layout.itemSize = newSize
            layout.invalidateLayout()
        }
    }

    private func updatePlacement(updatingResizeFlags: Bool = true) {
        guard let screen = anchorScreen else { return }
        if clothesline != nil {
            // The line spans the desktop; only its band counts as the shelf, not the room cards fall through below it.
            let width = screen.visibleFrame.width
            targetFrame = ScreenshotShelfGeometry.panelFrame(for: .top, screen: screen.frame, visible: screen.visibleFrame,
                safeTop: screen.safeAreaInsets.top,
                size: CGSize(width: width, height: ScreenshotClotheslineView.bandHeight(width: width, showsToolbar: showsFloatingBar)))
            targetFrame.origin.x = screen.visibleFrame.minX
            safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: .top,
                                                               entryPoint: edgeEntryPoint)
            return
        }
        let maxFitting = maximumFittingCards(on: screen)
        let customLimit = visibleCardsLimit(edge.isVertical)
        let preferred = customLimit ?? Design.ScreenshotShelf.visibleCards
        let floorCards = minimumCards(on: screen, maxFitting: maxFitting)
        let limit = max(floorCards, min(preferred, maxFitting))
        let size = panelSize(forLimit: limit, fixedToLimit: customLimit != nil)
        targetFrame = ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                          safeTop: screen.safeAreaInsets.top, size: size, edgeGap: edgeGap)
        safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: edge,
                                                           entryPoint: edgeEntryPoint)
        if updatingResizeFlags {
            surface.allowsCountResizing = resizeBounds(on: screen) != nil
            surface.allowsCardResizing = totalCount > 0
        }
    }

    // MARK: Edge resizing

    private func screenPoint(for event: NSEvent) -> CGPoint {
        event.timestamp != 0 ? pointerLocation() : convertPoint(toScreen: event.locationInWindow)
    }

    func resizeTarget(atWindowPoint point: CGPoint) -> ScreenshotShelfGeometry.ResizeTarget? {
        guard clothesline == nil, surface.allowsCountResizing || surface.allowsCardResizing else { return nil }
        return surface.resizeTarget(at: surface.convert(point, from: nil))
    }

    func resizeEdge(atWindowPoint point: CGPoint) -> ScreenshotShelfGeometry.ResizeEdge? {
        resizeTarget(atWindowPoint: point)?.edge
    }

    func beginResize(target: ScreenshotShelfGeometry.ResizeTarget, atScreenPoint point: CGPoint, isHardware: Bool = false) {
        guard isPresented, clothesline == nil, let screen = anchorScreen else { return }
        let mode: ResizeSession.Mode
        switch target.kind {
        case .count:
            guard let bounds = resizeBounds(on: screen) else { return }
            let startLength = edge.isVertical ? targetFrame.height : targetFrame.width
            let startCount = (bounds.minCards...bounds.maxCards).min { first, second in
                abs(panelLength(forLimit: first, fixedToLimit: true) - startLength)
                    < abs(panelLength(forLimit: second, fixedToLimit: true) - startLength)
            } ?? bounds.minCards
            mode = .count(
                startFrame: targetFrame,
                startCount: startCount,
                minCards: bounds.minCards,
                maxCards: bounds.maxCards,
                minLength: min(bounds.minLength, startLength),
                maxLength: max(bounds.maxLength, startLength)
            )
        case .cardScale:
            guard totalCount > 0 else { return }
            mode = .cardScale(
                startCardSize: surface.cardSize,
                startFrame: targetFrame,
                minWidth: Design.ScreenshotShelf.minimumCardWidth,
                maxWidth: maximumCardWidth(on: screen)
            )
        }
        if travelRoom != 0 {
            restDrawer()
            applyFrame(room: 0)
        }
        closePreview()
        hoverResume?.cancel()
        hoverResume = nil
        hoverSuspended = true
        for tile in visibleTiles { tile.hoverSuppressed = true }
        resizeSession = ResizeSession(edge: target.edge, startPoint: point, mode: mode, isHardware: isHardware)
        surface.activeResizeEdge = target.edge
        surface.resizeCursor(for: target.edge).set()
        leftAt = nil
    }

    func updateResize(toScreenPoint point: CGPoint) {
        guard var session = resizeSession, let screen = anchorScreen else { return }
        surface.resizeCursor(for: session.edge).set()
        switch session.mode {
        case .count(let startFrame, _, _, _, let minLength, let maxLength):
            let startLength = edge.isVertical ? startFrame.height : startFrame.width
            let newLength = ScreenshotShelfGeometry.resizedLength(
                startLength: startLength,
                edge: session.edge,
                startPoint: session.startPoint,
                currentPoint: point,
                minLength: minLength,
                maxLength: maxLength
            )
            if abs(newLength - startLength) >= 0.5 {
                session.didDrag = true
            }
            resizeSession = session
            let size = edge.isVertical
                ? CGSize(width: startFrame.width, height: newLength.rounded())
                : CGSize(width: newLength.rounded(), height: startFrame.height)
            targetFrame = ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                              safeTop: screen.safeAreaInsets.top, size: size, edgeGap: edgeGap)
            safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: edge,
                                                               entryPoint: edgeEntryPoint)
            applyFrame(room: 0)
        case .cardScale(let startCardSize, let startFrame, let minWidth, let maxWidth):
            let newCardSize = ScreenshotShelfGeometry.scaledCardSize(
                startSize: startCardSize,
                edge: session.edge,
                startPoint: session.startPoint,
                currentPoint: point,
                minWidth: minWidth,
                maxWidth: maxWidth
            )
            if newCardSize != startCardSize {
                session.didDrag = true
            }
            resizeSession = session
            guard newCardSize != surface.cardSize else { return }
            let growing = newCardSize.width > surface.cardSize.width || newCardSize.height > surface.cardSize.height
            surface.cardSize = newCardSize
            if !growing { applyCardSize(newCardSize) }
            // Keep the orthogonal axis steady while dragging so cards do not jump horizontally or teleport on screen-edge wrap.
            let single = surface.windowSize(cardCount: 1, limit: 1)
            let dragSize: CGSize
            if edge.isVertical {
                let room = ScreenshotShelfGeometry.sideColumnRoom(screen: screen.frame, visible: screen.visibleFrame,
                                                                  safeTop: screen.safeAreaInsets.top, edgeGap: edgeGap)
                dragSize = CGSize(width: single.width, height: min(room, max(startFrame.height, single.height)))
            } else {
                dragSize = CGSize(width: min(screen.visibleFrame.width, max(startFrame.width, single.width)),
                                  height: single.height)
            }
            targetFrame = ScreenshotShelfGeometry.panelFrame(for: edge, screen: screen.frame, visible: screen.visibleFrame,
                                                              safeTop: screen.safeAreaInsets.top, size: dragSize, edgeGap: edgeGap)
            safeFrame = ScreenshotShelfGeometry.safeHoverFrame(panel: targetFrame, screen: screen.frame, edge: edge,
                                                               entryPoint: edgeEntryPoint)
            applyFrame(room: 0, display: false)
            if growing {
                surface.layoutSubtreeIfNeeded()
                applyCardSize(newCardSize)
            }
            refreshTextCardThumbnails()
            if isVisible { displayIfNeeded() }
        }
    }

    func endResize() {
        guard let session = resizeSession else { return }
        resizeSession = nil
        surface.activeResizeEdge = nil
        leftAt = nil
        if session.didDrag {
            switch session.mode {
            case .count(_, let startCount, let minCards, let maxCards, _, _):
                let currentLength = edge.isVertical ? targetFrame.height : targetFrame.width
                let snapped = (minCards...maxCards).min { first, second in
                    abs(panelLength(forLimit: first, fixedToLimit: true) - currentLength)
                        < abs(panelLength(forLimit: second, fixedToLimit: true) - currentLength)
                } ?? minCards
                if snapped != startCount {
                    let stored: Int? = snapped == Design.ScreenshotShelf.visibleCards && totalCount >= Design.ScreenshotShelf.visibleCards
                        ? nil : snapped
                    didChangeVisibleCardsLimit(edge.isVertical, stored)
                }
            case .cardScale(let startCardSize, _, _, _):
                if surface.cardSize != startCardSize {
                    let stored: CGFloat? = abs(surface.cardSize.width - Design.ScreenshotShelf.cardSize.width) < 0.5
                        ? nil : surface.cardSize.width
                    didChangeCardWidthLimit(edge.isVertical, stored)
                }
                refreshTextCardThumbnails()
            }
        }
        // Reconcile placement even if nothing was dragged, in case entries or groups changed while the edge was held.
        animateToUpdatedPlacement()
        resumeHover()
        surface.updatePointerCursor(atWindowPoint: convertPoint(fromScreen: pointerLocation()))
    }

    private var hasCustomSize: Bool {
        if let width = cardWidthLimit(edge.isVertical),
           abs(width - Design.ScreenshotShelf.cardSize.width) >= 0.5 {
            return true
        }
        if let count = visibleCardsLimit(edge.isVertical) {
            return count != Design.ScreenshotShelf.visibleCards || totalCount < Design.ScreenshotShelf.visibleCards
        }
        return false
    }

    /// Restores both the default card count and card size for the current orientation from the context menu.
    @objc func resetSize() {
        guard isPresented, clothesline == nil, hasCustomSize else { return }
        if travelRoom != 0 {
            restDrawer()
            applyFrame(room: 0)
        }
        didChangeVisibleCardsLimit(edge.isVertical, nil)
        didChangeCardWidthLimit(edge.isVertical, nil)
        applyCardSize(Design.ScreenshotShelf.cardSize)
        animateToUpdatedPlacement()
        refreshTextCardThumbnails()
    }

    /// Re-renders visible text and link cards at the current card size so wrapping fits the new well cleanly.
    private func refreshTextCardThumbnails() {
        guard clothesline == nil else { return }
        let paper = ScreenshotShelfPaper.Layout.card(surface.cardSize)
        for case let card as ScreenshotShelfCard in collection.visibleItems() {
            guard let path = collection.indexPath(for: card), let entry = entry(at: path.item), entry.isText else { continue }
            card.tile?.image = store.thumbnail(for: entry, paper: paper)
        }
    }

    private func animateToUpdatedPlacement() {
        let previous = targetFrame
        updatePlacement()
        guard targetFrame != previous else { return }
        let animate = isVisible && animationsEnabled && !Design.Motion.reduced
        guard animate else {
            applyFrame(room: 0)
            return
        }
        travelRoom = 0
        let destination = ScreenshotShelfGeometry.travelFrame(panel: targetFrame, edge: edge, room: 0,
                                                              screen: anchorScreen?.frame ?? targetFrame)
        let id = presentationID
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.standard
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(destination.frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isPresented, self.presentationID == id, self.resizeSession == nil else { return }
                self.surface.frame = destination.bar
                self.layout.invalidateLayout()
                self.surface.updateScrollAffordances()
            }
        }
    }

    private func cancelResize() {
        guard resizeSession != nil || surface.isResizing else {
            surface.clearResizeCursor()
            return
        }
        resizeSession = nil
        surface.clearResizeCursor()
        if hoverSuspended { resumeHover() }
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
    private func applyFrame(room: CGFloat, display: Bool? = nil) {
        let shouldDisplay = display ?? isVisible
        if let clothesline {
            // The line comes out from under the menu bar and is cut off there, so it needs no room above it.
            let height = min(ScreenshotClotheslineView.windowHeight(width: targetFrame.width, showsToolbar: showsFloatingBar),
                             targetFrame.maxY - (anchorScreen?.frame.minY ?? targetFrame.minY))
            let frame = CGRect(x: targetFrame.minX, y: targetFrame.maxY - height, width: targetFrame.width, height: height)
            setFrame(frame, display: shouldDisplay)
            clothesline.frame = CGRect(origin: .zero, size: frame.size)
            if showsFloatingBar { layoutFloatingBar() } else { clothesline.toolbarRect = .zero }
            return
        }
        travelRoom = room
        let travel = ScreenshotShelfGeometry.travelFrame(panel: targetFrame, edge: edge, room: room,
                                                         screen: anchorScreen?.frame ?? targetFrame)
        setFrame(travel.frame, display: shouldDisplay)
        surface.frame = travel.bar
    }

    /// Keep the search field and tabs at the same height while the filtered line changes below them.
    private func layoutFloatingBar() {
        guard showsFloatingBar, let clothesline, clothesline.bounds.width > 0 else { return }
        let shelf = Design.ScreenshotShelf.self
        let limit = min(clothesline.bounds.width, surface.windowSize(cardCount: shelf.visibleCards).width)
        let width = min(limit, ceil(surface.fullLineLength) + Design.Space.l)
        let height = ScreenshotShelfSurface.floatingHeight
        let top = Design.Space.xl - shelf.shadowGutter.top
        let frame = CGRect(x: floor((clothesline.bounds.width - width) / 2), y: clothesline.bounds.height - top - height,
                           width: width, height: height)
        guard surface.frame != frame else { return }
        surface.frame = frame
        clothesline.toolbarRect = surface.convert(surface.barRect, to: clothesline)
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
                self?.updatePassThrough()
                self?.updatePointerDismissal()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClick = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
            if let self, event.window !== self, !(event.window is QLPreviewPanel) { self.handleOutsideClick() }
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
    /// window across the whole screen, so it takes the mouse only over a card or the toolbar.
    func updateClotheslinePointer() {
        guard isPresented, let clothesline else { return }
        if holdsToolbarPointer, toolbarPressWasHardware, (NSEvent.pressedMouseButtons & 1) == 0 {
            holdsToolbarPointer = false
            toolbarPressWasHardware = false
        }
        guard activeDrags.isEmpty else { ignoresMouseEvents = true; return }
        guard menuDepth == 0, !showingConfirmation, attachedSheet == nil, sharing == nil else { ignoresMouseEvents = false; return }
        let point = convertPoint(fromScreen: pointerLocation())
        let local = clothesline.convert(point, from: nil)
        let onLine = clothesline.isInteractive(at: local)
        clothesline.trackPointer(onLine ? local : nil)
        let takesMouse = onLine || clothesline.holdsPointer || holdsToolbarPointer || onToolbar(point)
        if ignoresMouseEvents == takesMouse { ignoresMouseEvents = !takesMouse }
    }

    private func onToolbar(_ windowPoint: CGPoint) -> Bool {
        showsFloatingBar && surface.barRect.contains(surface.convert(windowPoint, from: nil))
    }

    /// Whether `screenPoint` is on the shelf itself, not on the empty parts of its window.
    private func contains(_ screenPoint: CGPoint) -> Bool {
        guard let clothesline else {
            return targetFrame.contains(screenPoint)
        }
        let point = convertPoint(fromScreen: screenPoint)
        return onToolbar(point) || clothesline.isInteractive(at: clothesline.convert(point, from: nil))
    }

    /// Lets clicks through the empty parts of the window around the bar.
    func updatePassThrough() {
        guard isPresented, clothesline == nil else { return }
        if let session = resizeSession, session.isHardware, (NSEvent.pressedMouseButtons & 1) == 0 {
            endResize()
        }
        let pointer = pointerLocation()
        if !surface.isResizing, !contains(pointer) {
            surface.clearResizeCursor()
        }
        let passesThrough = !contains(pointer) && frame.contains(pointer) && !blocksPointerDismissal
        if ignoresMouseEvents != passesThrough { ignoresMouseEvents = passesThrough }
    }

    func updatePointerDismissal(at now: ContinuousClock.Instant = .now) {
        guard isPresented else { return }
        let pointer = pointerLocation()
        let isInside = targetFrame.contains(pointer) || clothesline == nil && contains(pointer)
        if isInside {
            armed = true
            awaitsPointer = false
        }
        guard armed || awaitsPointer, !blocksPointerDismissal, previewedID == nil, feedback == nil, !isInside, !safeFrame.contains(pointer) else { leftAt = nil; return }
        let since = leftAt ?? now
        leftAt = since
        if since.duration(to: now) >= (awaitsPointer ? Design.ScreenshotShelf.arrivalDelay : Design.ScreenshotShelf.leaveDelay) { dismiss(animated: true) }
    }

    func handleOutsideClick() {
        // Picking a candidate in the input method's window belongs to the name being typed.
        if naming != nil, (firstResponder as? NSTextView)?.hasMarkedText() == true { return }
        if isOnPreview { return }
        let inside = contains(pointerLocation())
        if !inside { commitNaming() }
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

    private func reload(_ newEntries: [ScreenshotShelfStore.Entry], switching: Bool = false) {
        let id = focusedID
        let previousIndex = focusedIndex
        let countChanged = totalCount != newEntries.count
        totalCount = newEntries.count
        let shown = Set(entries.map(\.id))
        entries = visible(newEntries)
        let present = Set(entries.map(\.id))
        // Cards that left for another group were not deleted, so they must not drop off the line.
        let movedAway = newEntries.contains { shown.contains($0.id) && !present.contains($0.id) }
        selection.removeAll { !present.contains($0) }
        if let anchor = selectionAnchor, !present.contains(anchor) { selectionAnchor = nil }
        updateCount()
        if isPresented, countChanged, resizeSession == nil {
            let previousFrame = targetFrame
            updatePlacement()
            if isVisible, previousFrame != targetFrame { applyFrame(room: travelRoom) }
        }
        if let clothesline {
            clothesline.show(entries, switching: switching, leavesWithoutFall: movedAway)
            clothesline.setSelection(selection)
            if entries.isEmpty { clotheslineFocus = nil }
            else { focus(entries.firstIndex { $0.id == id } ?? min(previousIndex ?? 0, entries.count - 1), scrollIntoView: false) }
            refreshPreview()
            return
        }
        collection.reloadData()
        if entries.isEmpty {
            collection.selectionIndexPaths = []
            refreshEmptyMessage()
        } else {
            let index = entries.firstIndex { $0.id == id } ?? min(previousIndex ?? 0, entries.count - 1)
            focus(index, scrollIntoView: id == nil || switching)
        }
        emptyLabel.isHidden = !entries.isEmpty
        surface.needsLayout = true
        refreshPreview()
    }

    /// The tooltip and VoiceOver include the name of the current list.
    private func updateCount() {
        let count = entries.count
        let spoken = filter.title(in: groups) + " · " + L10n.format("screenshotShelf.itemCount", Int64(count))
        let formatted = L10n.format("screenshotShelf.entryCount", Int64(count))
        if clothesline == nil {
            surface.setCountText(formatted, compact: "\(count)")
        } else {
            activeCountLabel.stringValue = formatted
        }
        activeCountLabel.toolTip = spoken
        activeCountLabel.setAccessibilityLabel(spoken)
        activeCountLabel.isHidden = count == 0
        if showsFloatingBar { surface.reservedCountText = L10n.format("screenshotShelf.entryCount", Int64(totalCount)) }
        // A row's groups end where the count begins.
        if showsFloatingBar || clothesline == nil {
            surface.needsLayout = true
            layoutFloatingBar()
        }
        activeClearButton.isEnabled = !selection.isEmpty || canClear
        updateTrashLabel()
    }

    /// A search shows part of the view, so clearing, which takes all of it, waits until the search ends.
    private var canClear: Bool {
        let now = Date()
        return query.isEmpty && entries.contains { filter.clears($0, in: groups, now: now) }
    }

    // MARK: Groups

    var visibleIDs: [UUID] { entries.map(\.id) }

    private func visible(_ entries: [ScreenshotShelfStore.Entry]) -> [ScreenshotShelfStore.Entry] {
        let terms = ScreenshotShelfSearch.terms(query)
        let now = Date()
        return arranged(entries).filter { entry in
            filter.includes(entry, in: groups, now: now) && terms.map { ScreenshotShelfSearch.matches(entry, terms: $0) } ?? true
        }
    }

    // MARK: Searching

    @objc private func cancelSearch() { endSearch() }

    private func makeSearchField() {
        let field = ScreenshotShelfSearchField()
        field.delegate = self
        field.target = self
        field.action = #selector(searchChanged(_:))
        // Its clear button ends the search, as Esc does.
        field.cancelButton?.target = self
        field.cancelButton?.action = #selector(cancelSearch)
        searchField = field
        surface.searchField = field
    }

    /// Gives the search field the keyboard.
    func beginSearch() {
        guard isPresented, naming == nil, let searchField else { return }
        makeFirstResponder(searchField)
    }

    /// Looks for `text` in the current view, as typing it in the field does.
    func search(_ text: String) {
        guard query != text else { return }
        query = text
        clearSelection()
        reload(store.entries, switching: true)
    }

    @objc private func searchChanged(_ field: NSSearchField) { search(field.stringValue) }

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSSearchField, field === searchField { search(field.stringValue) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): endSearch()
        case #selector(NSResponder.insertNewline(_:)): break
        default: return false
        }
        return true
    }

    /// Clears the search and hands the keyboard back to the cards.
    func endSearch(reloading: Bool = true) {
        guard let field = searchField else { return }
        let wasEditing = field.isEditing
        field.stringValue = ""
        let hadQuery = !query.isEmpty
        query = ""
        if isPresented, wasEditing { makeFirstResponder(clothesline ?? collection) }
        if reloading, hadQuery, isPresented { reload(store.entries, switching: true) }
    }

    private func refreshEmptyMessage() {
        let empty = filter.smartRule(in: groups) != nil ? "screenshotShelf.smart.empty"
            : filter.isGroup ? "screenshotShelf.group.empty" : "screenshotShelf.empty"
        emptyLabel.stringValue = query.isEmpty ? L10n.text(empty) : L10n.format("screenshotShelf.search.empty", query)
    }

    /// Shows one group, starting from its first card.
    func show(_ filter: ScreenshotShelfFilter) {
        guard isPresented, filter != self.filter, hasFullBar else { return }
        // A search looks in one group, so another group starts without one.
        endSearch(reloading: false)
        self.filter = filter
        clearSelection()
        closePreview()
        clotheslineFocus = nil
        collection.selectionIndexPaths = []
        refreshGroups()
        reload(store.entries, switching: true)
        if clothesline == nil { collection.scroll(.zero) }
    }

    private func groupsChanged(_ groups: [ScreenshotShelfGroup]) {
        let rule = filter.smartRule(in: self.groups)
        self.groups = groups
        if case .group(let id) = filter, !groups.contains(where: { $0.id == id }) { show(.all) }
        // The smart list on show was given another rule.
        if isPresented, filter.smartRule(in: groups) != rule { reload(store.entries, switching: true) }
        refreshGroups()
        updateCount()
        guard isPresented, clothesline == nil, resizeSession == nil else { return }
        let previousFrame = targetFrame
        updatePlacement()
        if isVisible, previousFrame != targetFrame { applyFrame(room: travelRoom) }
    }

    private func refreshGroups() {
        refreshEmptyMessage()
        guard hasFullBar else { return }
        let filters = ScreenshotShelfFilter.builtIn + groups.map { .group($0.id) }
        surface.tray.show(filters.map { ($0, $0.title(in: groups)) }, selected: filter)
        surface.needsLayout = true
    }

    private func beginNaming(_ request: Naming) {
        guard isPresented, naming == nil else { return }
        naming = request
        let name = request.group.map { ScreenshotShelfFilter.group($0).title(in: groups) } ?? ""
        surface.tray.beginNaming(name, for: request.group.map { .group($0) })
        layoutFloatingBar()
        surface.needsLayout = true
    }

    /// Takes the name typed, or calls naming off when there is none. False keeps the field open: the name is taken.
    private func finishNaming(_ name: String?, isFinal: Bool) -> Bool {
        guard let naming else { return true }
        let name = name.flatMap(ScreenshotShelfGroup.cleaned)
        var made: UUID?
        if let name {
            let isTaken = ScreenshotShelfFilter.builtIn.contains { $0.title(in: []) == name }
            if let id = naming.group {
                guard !isTaken && store.renameGroup(id, to: name) || isFinal else { return false }
            } else {
                made = isTaken ? nil : store.addGroup(named: name)?.id
                guard made != nil || isFinal else { return false }
            }
        }
        endNaming()
        if let made {
            if !naming.entries.isEmpty, !store.move(naming.entries, to: made) { NSSound.beep() }
            show(.group(made))
        }
        return true
    }

    private func commitNaming() {
        guard naming != nil else { return }
        surface.tray.commitNaming()
    }

    private func endNaming() {
        guard naming != nil else { return }
        naming = nil
        leftAt = nil
        surface.tray.endNaming()
        layoutFloatingBar()
        surface.needsLayout = true
        makeFirstResponder(clothesline ?? collection)
    }

    /// Every group, the side bar's way to switch, with what can be done to the one shown.
    private func showGroupPicker(below button: NSView) {
        let menu = groupPicker()
        trackContextMenu { menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : 0), in: button) }
    }

    func groupPicker() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ filter: ScreenshotShelfFilter) {
            let item = menuItem(filter.title(in: groups), #selector(pickGroup(_:)), filter)
            item.state = filter == self.filter ? .on : .off
            menu.addItem(item)
        }
        ScreenshotShelfFilter.builtIn.forEach(add)
        if !groups.isEmpty { menu.addItem(.separator()) }
        groups.forEach { add(.group($0.id)) }
        menu.addItem(.separator())
        addNewListItems(to: menu)
        if case .group(let id) = filter { addGroupActions(for: id, to: menu) }
        return menu
    }

    /// The plus offers both kinds of list.
    private func showNewListMenu(below button: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addNewListItems(to: menu)
        trackContextMenu { menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : 0), in: button) }
    }

    private func addNewListItems(to menu: NSMenu) {
        menu.addItem(menuItem(L10n.text("screenshotShelf.group.new"), #selector(newGroup(_:)), [UUID]()))
        menu.addItem(menuItem(L10n.text("screenshotShelf.smart.new"), #selector(newSmartGroup(_:)), [UUID]()))
        guard !store.missingPresets.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(menuItem(L10n.text("screenshotShelf.group.restore"), #selector(restorePresets(_:)), [UUID]()))
    }

    @objc private func restorePresets(_ item: NSMenuItem) {
        if !store.restorePresets() { NSSound.beep() }
    }

    func groupMenu(for id: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addGroupActions(for: id, to: menu)
        return menu
    }

    private func addGroupActions(for id: UUID, to menu: NSMenu) {
        if groups.contains(where: { $0.id == id && $0.isSmart }) {
            menu.addItem(menuItem(L10n.text("screenshotShelf.smart.edit"), #selector(editSmartGroup(_:)), id))
        }
        menu.addItem(menuItem(L10n.text("screenshotShelf.group.rename"), #selector(renameGroup(_:)), id))
        menu.addItem(menuItem(L10n.text("screenshotShelf.group.delete"), #selector(confirmDeleteGroup(_:)), id))
    }

    private func menuItem(_ title: String, _ action: Selector, _ object: Any) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.representedObject = object
        item.target = self
        return item
    }

    /// The submenu that puts entries in a group, or takes them out of theirs.
    private func moveItem(for ids: [UUID]) -> NSMenuItem {
        let current = entries.filter { ids.contains($0.id) }.map(\.group)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let groups = groups.filter { !$0.isSmart }
        for group in groups {
            let item = menuItem(group.name, #selector(moveToGroup(_:)), GroupMove(entries: ids, group: group.id))
            item.state = !current.isEmpty && current.allSatisfy { $0 == group.id } ? .on : .off
            menu.addItem(item)
        }
        if !groups.isEmpty { menu.addItem(.separator()) }
        menu.addItem(menuItem(L10n.text("screenshotShelf.group.new"), #selector(newGroup(_:)), ids))
        if current.contains(where: { $0 != nil }) {
            menu.addItem(menuItem(L10n.text("screenshotShelf.group.moveOut"), #selector(moveToGroup(_:)), GroupMove(entries: ids, group: nil)))
        }
        let item = NSMenuItem(title: L10n.text("screenshotShelf.group.move"), action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @objc private func pickGroup(_ item: NSMenuItem) {
        if let filter = item.representedObject as? ScreenshotShelfFilter { show(filter) }
    }

    @objc private func newGroup(_ item: NSMenuItem) { beginNaming(Naming(entries: item.representedObject as? [UUID] ?? [])) }

    @objc private func newSmartGroup(_ item: NSMenuItem) { beginSmartEditing(nil) }

    @objc private func editSmartGroup(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { beginSmartEditing(id) }
    }

    /// Opens the rule of a smart list, or of a new one when `id` is nil, in a window of its own; the shelf closes meanwhile.
    func beginSmartEditing(_ id: UUID?) {
        guard isPresented, naming == nil, !showingConfirmation else { return }
        guard id == nil || groups.contains(where: { $0.id == id && $0.isSmart }) else { return }
        editSmartList(id)
    }

    @objc private func renameGroup(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { beginNaming(Naming(group: id)) }
    }

    @objc private func moveToGroup(_ item: NSMenuItem) {
        guard let move = item.representedObject as? GroupMove else { return }
        if !store.move(move.entries, to: move.group) { NSSound.beep() }
        clearSelection()
    }

    /// An empty group goes at once; otherwise the user says whether its contents go too.
    @objc private func confirmDeleteGroup(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, !showingConfirmation else { return }
        if groups.contains(where: { $0.id == id && $0.isSmart }) { confirmDeleteSmartGroup(id); return }
        let count = store.entries.count { $0.group == id }
        guard count > 0 else { deleteGroup(id, includingEntries: false); return }
        showingConfirmation = true
        let alert = NSAlert()
        alert.messageText = L10n.format("screenshotShelf.group.confirmDelete", ScreenshotShelfFilter.group(id).title(in: groups))
        alert.informativeText = L10n.format("screenshotShelf.groupContents", Int64(count))
        alert.addButton(withTitle: L10n.text("screenshotShelf.group.deleteOnly"))
        alert.addButton(withTitle: L10n.text("screenshotShelf.group.deleteContents")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            showingConfirmation = false
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return }
            deleteGroup(id, includingEntries: response == .alertSecondButtonReturn)
        }
    }

    /// A smart list holds nothing, so deleting it takes only its rule.
    private func confirmDeleteSmartGroup(_ id: UUID) {
        showingConfirmation = true
        let alert = NSAlert()
        alert.messageText = L10n.format("screenshotShelf.group.confirmDelete", ScreenshotShelfFilter.group(id).title(in: groups))
        alert.informativeText = L10n.text("screenshotShelf.smart.deleteKeepsContents")
        alert.addButton(withTitle: L10n.text("delete")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            showingConfirmation = false
            if response == .alertFirstButtonReturn { deleteGroup(id, includingEntries: false) }
        }
    }

    func deleteGroup(_ id: UUID, includingEntries: Bool) {
        let hadEntries = store.entries.contains { $0.group == id }
        guard store.deleteGroup(id, includingEntries: includingEntries) else { presentDeleteFailure(); return }
        if includingEntries, hadEntries { playDeletionSound() }
    }

    // MARK: Pasting

    /// Puts what is on the clipboard on the shelf, whether or not that happens by itself.
    func paste() {
        guard isPresented, feedback == nil, let reading = ScreenshotShelfClipboard.read(clipboard) else { NSSound.beep(); return }
        let id = presentationID
        Task { [weak self] in
            let clips = await reading.clips()
            // Closed while it decoded, even if opened again since: nothing to show and nothing to warn about.
            guard let self, isPresented, presentationID == id else { return }
            guard let clip = clips.last, clips.map({ self.store.add($0) }).contains(true) else { NSSound.beep(); return }
            // It would seem lost in a view that does not show it, a search included.
            if !query.isEmpty { endSearch() }
            if filter != .all, !entries.contains(where: { $0.digest == clip.digest }) { show(.all) }
        }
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
        if previewedID != nil, let focusedID { showPreview(focusedID) }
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
            if hasFullBar { menu.addItem(moveItem(for: selection)) }
            menu.addItem(.separator())
            let item = NSMenuItem(title: L10n.format("screenshotShelf.deleteSelected", Int64(selection.count)),
                                  action: #selector(confirmDeleteSelection), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        } else if let id, let entry = entries.first(where: { $0.id == id }) {
            let caption = ScreenshotShelfCard.caption(for: entry, pixels: store.pixelDimensions(for: id))
            let details = NSMenuItem(title: [caption.age, caption.detail].compactMap { $0 }.joined(separator: " · "), action: nil, keyEquivalent: "")
            details.isEnabled = false
            menu.addItem(details)
            for group in Action.menu(for: entry, sorts: hasFullBar) {
                menu.addItem(.separator())
                addActions(group, for: entry, to: menu)
            }
        } else {
            if clothesline == nil {
                menu.addItem(resetSizeItem())
                menu.addItem(.separator())
            }
            menu.addItem(clearItem())
        }
        return menu
    }

    private func addActions(_ actions: [Action], for entry: ScreenshotShelfStore.Entry, to menu: NSMenu) {
        for action in actions {
            if action == .move { menu.addItem(moveItem(for: [entry.id])); continue }
            if action == .open, entry.kind == .link {
                menu.addItem(menuItem(L10n.text("screenshotShelf.openLink"), #selector(openLink(_:)), entry.id))
                continue
            }
            let title = switch action {
            case .open: openingApplication(for: entry).map { L10n.format("screenshotShelf.openWith", $0) } ?? L10n.text(action.key)
            case .translate where !entry.isImage: L10n.text("translate")
            default: L10n.text(action.key)
            }
            let item = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.tag = action.rawValue
            item.representedObject = entry.id
            item.target = self
            menu.addItem(item)
        }
    }

    /// The name of the app that opens the entry's file by default.
    private func openingApplication(for entry: ScreenshotShelfStore.Entry) -> String? {
        // The file that opens: a copied file where it is, or the picture or video itself, not a recording's note of it.
        let file = entry.fileLook != nil ? store.existingFiles(for: entry.id).first : entry.media
        guard let file, let application = NSWorkspace.shared.urlForApplication(toOpen: file) else { return nil }
        return (FileManager.default.displayName(atPath: application.path) as NSString).deletingPathExtension
    }

    @objc private func openLink(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let url = store.text(for: id).flatMap(URL.init(string:)) else { NSSound.beep(); return }
        if !keepsOpen { dismiss(restoreFocus: false, animated: true) }
        openLink(url)
    }

    private func resetSizeItem() -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text("screenshotShelf.resetSize"), action: #selector(resetSize), keyEquivalent: "")
        item.target = self
        item.isEnabled = hasCustomSize
        return item
    }

    private func clearItem() -> NSMenuItem {
        let item = NSMenuItem(title: clearTitle, action: #selector(confirmClear), keyEquivalent: "")
        item.target = self
        item.isEnabled = canClear
        return item
    }

    private var clearTitle: String {
        filter == .all ? L10n.text("screenshotShelf.clearContext") : L10n.format("screenshotShelf.clearGroup", filter.title(in: groups))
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
        if action == .preview { showPreview(id); return }
        if action == .open { open(id); return }
        if action == .reveal {
            let files = entries.first(where: { $0.id == id })?.fileLook != nil ? store.existingFiles(for: id)
                : store.revealableFile(for: id).map { [$0] } ?? []
            guard !files.isEmpty else { NSSound.beep(); return }
            dismiss()
            revealFile(files)
            return
        }
        if let entry = entries.first(where: { $0.id == id }), !entry.isImage {
            switch action {
            case .copy:
                guard copyFiles([entry]) else { NSSound.beep(); return }
                showCopyFeedback(for: [id])
            case .translate where entry.kind == .text:
                guard let text = store.text(for: id) else { NSSound.beep(); return }
                dismiss()
                translateText(text)
            case .pin where entry.kind == .text:
                guard let image = store.text(for: id).flatMap({ try? ScreenshotClipboardPin.textImage($0) }) else { NSSound.beep(); return }
                if !keepsOpen { dismiss(animated: true) }
                pinImage(image)
            default: NSSound.beep()
            }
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
        case .delete, .reveal, .share, .open, .move, .preview: break
        }
    }

    /// Opens a copied file where it is; a screenshot or recording opens as a copy, so editing it leaves the shelf's alone.
    private func open(_ id: UUID) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        let files: [URL]
        if entry.fileLook != nil {
            files = store.existingFiles(for: id)
        } else if let export = try? store.makeDragExport(for: id) {
            export.retainForReceiver()
            files = export.files
        } else {
            files = []
        }
        guard !files.isEmpty else { NSSound.beep(); return }
        if !keepsOpen { dismiss(restoreFocus: false, animated: true) }
        openFiles(files)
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

    /// Copies text as itself, several texts one per line, copied files as themselves, and anything else as file URLs to its
    /// own staged copies, kept for a day so a paste after the cards are gone still works.
    static func copyToPasteboard(_ entries: [ScreenshotShelfStore.Entry], from store: ScreenshotShelfStore,
                                 pasteboard: NSPasteboard = .general) -> Bool {
        // Nothing to copy must not empty the user's clipboard.
        guard !entries.isEmpty else { return false }
        if entries.allSatisfy(\.isText) {
            let texts = entries.compactMap { store.text(for: $0.id) }
            guard texts.count == entries.count else { return false }
            pasteboard.clearForOwnWrite()
            guard pasteboard.setString(texts.joined(separator: "\n"), forType: .string) else { return false }
            if entries.count == 1, entries[0].kind == .link { pasteboard.setString(texts[0], forType: .URL) }
            return true
        }
        guard let exports = try? store.makeExports(for: entries.map(\.id)) else { return false }
        pasteboard.clearForOwnWrite()
        guard pasteboard.writeObjects(exports.flatMap(\.pasteboardWriters)) else {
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

    /// Shows the card the user means: the one under the pointer, unless an arrow key has moved the focus since the pointer did.
    private func togglePreview() {
        guard previewedID == nil else { closePreview(); return }
        guard isPresented, feedback == nil, activeDrags.isEmpty else { return }
        let pointer = pointerLocation()
        let pointed = pointer == pointerAtLastArrow || !targetFrame.contains(pointer) ? nil
            : entryID(atWindowPoint: convertPoint(fromScreen: pointer))
        guard let id = pointed ?? focusedID else { return }
        showPreview(id)
    }

    /// Opens the system's Quick Look panel on the entry, with every card listed so its own arrow keys go on to the next.
    private func showPreview(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        // Arrow keys go on from the card shown.
        focus(index, scrollIntoView: false)
        if previewedID == nil { previewFront = NSWorkspace.shared.frontmostApplication }
        previewedID = id
        quickLook.onKey = { [weak self] in self?.routeKey($0) ?? false }
        quickLook.onMove = { [weak self] id in
            guard let self, previewedID != nil, previewedID != id, let index = entries.firstIndex(where: { $0.id == id }) else { return }
            previewedID = id
            focus(index, scrollIntoView: true)
        }
        quickLook.sourceFrame = { [weak self] id in
            guard let view = self?.cardView(for: id), let window = view.window else { return .zero }
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        quickLook.transitionImage = { [weak self] in self?.thumbnail(for: $0) }
        quickLook.show(entries.map(previewItem), at: id, level: level)
        // Seven stays in the background, where the system's panel cannot take the keyboard; the shelf keeps it and passes
        // Space, Esc and the arrows on.
        if isPresented { makeKey() }
    }

    /// The entry's own file under the name its card shows: a copied file where it was, or its card's picture once it is gone.
    private func previewItem(_ entry: ScreenshotShelfStore.Entry) -> ScreenshotShelfQuickLook.Item {
        guard entry.fileLook != nil else {
            let caption = ScreenshotShelfCard.caption(for: entry, pixels: store.pixelDimensions(for: entry.id))
            return .init(id: entry.id, url: store.filesAreGone(entry) ? store.thumbnailURL(for: entry) : entry.media, title: [caption.age, caption.detail].compactMap { $0 }.joined(separator: " · "))
        }
        let url = store.existingFiles(for: entry.id).first ?? store.thumbnailURL(for: entry)
        return .init(id: entry.id, url: url, title: ScreenshotShelfCard.fileName(for: entry))
    }

    private func closePreview() {
        guard previewedID != nil else { return }
        previewedID = nil
        quickLook.close()
        // The panel had the keyboard; the shelf takes it back.
        if isPresented { makeKey() }
    }

    /// Follows the focus when the card shown was deleted.
    private func refreshPreview() {
        guard let id = previewedID, !entries.contains(where: { $0.id == id }) else { return }
        if isPresented, let focusedID { showPreview(focusedID) } else { closePreview() }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewedID != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { quickLook.attach(to: panel) }

    /// The panel closed by itself, with Esc, Space or its own button.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLook.detach(from: panel)
        closePreview()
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
        guard resizeSession == nil else { return }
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

    /// Plain clicks copy one card, and paste it when set to, and drop the selection; ⌘ toggles a card, ⇧ extends from the last picked card.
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
            // Feedback shows only for a copy that worked.
            if feedback != nil, pastesOnClick() { pasteCopy(of: id) }
            return
        }
        refreshSelectionBadges()
    }

    private func pasteCopy(of id: UUID) {
        let origin = cardView(for: id).map { convertToScreen($0.convert($0.bounds, to: nil)) } ?? targetFrame
        // A pin has nowhere to paste, so what was clicked goes to the app in front and to no panel that takes the keyboard instead.
        if previousKeyWindow is ScreenshotPinPanel {
            previousKeyWindow = nil
            keyboardSource = frontmostPID()
        }
        let window = previousKeyWindow.flatMap { $0 !== self && $0.isVisible ? $0 : nil }
        closePreview()
        // Pasting must not wait for the shelf to close: a click or key press meanwhile would call it off.
        releaseKeyboard(to: window)
        pasteCopied(window, origin)
    }

    /// Gives the keyboard to Seven's own window, or back to the app in front, while the shelf stays on screen. Only ordering
    /// out the key window returns the keyboard to another app, so an invisible one takes it over and goes in the shelf's place.
    private func releaseKeyboard(to window: NSWindow?) {
        guard isKeyWindow else { return }
        yieldsKeyboard = true
        defer { yieldsKeyboard = false }
        if let window { window.makeKey(); return }
        let relay = ScreenshotShelfKeyboardRelay(contentRect: CGRect(origin: frame.origin, size: CGSize(width: 1, height: 1)),
                                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        relay.isReleasedWhenClosed = false
        relay.animationBehavior = .none
        relay.alphaValue = 0
        relay.ignoresMouseEvents = true
        relay.level = level
        relay.collectionBehavior = collectionBehavior
        // Ordering out the key panel makes AppKit pick another non-activating one, and pins are the only ones open beside the shelf.
        let pins = NSApp.windows.compactMap { $0 as? ScreenshotPinPanel }
        pins.forEach { $0.yieldsKeyboard = true }
        defer { pins.forEach { $0.yieldsKeyboard = false } }
        relay.makeKeyAndOrderFront(nil)
        relay.orderOut(nil)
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
        updateCount()
    }

    /// The bar's trash names what it will remove: the selected cards, or the whole shelf.
    private func updateTrashLabel() {
        activeClearButton.updateLocalizedLabel(selection.isEmpty ? clearTitle
            : L10n.format("screenshotShelf.deleteSelected", Int64(selection.count)))
    }

    /// With cards selected the bar's trash deletes them, as the Delete key does; otherwise it offers to clear the shelf.
    @objc private func showSettings() {
        dismiss(restoreFocus: false, animated: true)
        openSettings()
    }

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
        if !restored.isEmpty, !entries.contains(where: { restored.contains($0.id) }) {
            if !query.isEmpty { endSearch() }
            if !entries.contains(where: { restored.contains($0.id) }) { show(.all) }
        }
        guard let index = entries.firstIndex(where: { restored.contains($0.id) }) else { NSSound.beep(); return }
        showKeyboardFocus(true)
        focus(index, scrollIntoView: true)
        pointerAtLastArrow = pointerLocation()
    }

    @objc private func confirmClear() {
        guard canClear, !showingConfirmation else { return }
        showingConfirmation = true
        let alert = NSAlert()
        let filter = filter
        alert.messageText = filter == .all ? L10n.text("screenshotShelf.confirmClear")
            : L10n.format("screenshotShelf.confirmClearGroup", filter.title(in: groups))
        alert.informativeText = ScreenshotShelfSettings.clearSummary(store.entries, filter: filter, groups: groups)
        alert.addButton(withTitle: L10n.text("screenshotShelf.clear")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            self.showingConfirmation = false
            guard response == .alertFirstButtonReturn else { return }
            // An emptied shelf has nothing left to show, so it closes instead of showing the empty state. The cards stay
            // on screen while it leaves: following each deletion would shrink the bar to its empty frame mid-exit.
            self.observation = nil
            if self.store.clear(filter) {
                self.playDeletionSound()
                if self.store.entries.isEmpty { self.leaveAfterClearing() } else { self.observeEntries() }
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
        clothesline.show([])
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
        keepOrder(ofVisible: entries.map(\.id))
    }

    /// Cards the current group leaves out keep their places among those it shows.
    private func keepOrder(ofVisible ids: [UUID]) {
        let current = arranged(store.entries).map(\.id)
        let moved = Set(ids)
        guard current.count(where: moved.contains) == ids.count else { return }
        var next = ids.makeIterator()
        let changed = current.map { moved.contains($0) ? next.next() ?? $0 : $0 }
        guard changed != current else { return }
        order = changed
        didReorder(changed)
    }

    private func startDrag(_ id: UUID, from view: NSView, frame: CGRect, image: NSImage?, event: NSEvent) {
        let ids = dragIDs(startingAt: id)
        do {
            let exports = try beginDragExports(for: ids)
            guard !exports.isEmpty else { return }
            closePreview()
            let offset = Design.Space.xs
            let images = dragImages(for: ids, grabbed: id, grabbedImage: image)
            // Several files from one card each go as their own item, behind the card's picture.
            let writers = exports.enumerated().flatMap { index, export in export.dragWriters.map { (index, $0) } }
            let items = writers.enumerated().map { place, pair in
                let item = NSDraggingItem(pasteboardWriter: pair.1)
                let frame = frame.offsetBy(dx: CGFloat(place) * offset, dy: CGFloat(place) * offset)
                item.setDraggingFrame(frame, contents: images[pair.0])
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
        return store.thumbnail(for: entry, paper: clothesline == nil ? .card(surface.cardSize) : .hanging)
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
        if entry.isText {
            card.tile?.image = store.thumbnail(for: entry, paper: .card(surface.cardSize))
        } else if !card.loadThumbnail() {
            Task { [weak card, store] in
                if let restored = await store.restoreThumbnail(for: entry) { card?.loadRestoredThumbnail(restored) }
            }
        }
        card.showDimensions(store.pixelDimensions(for: entry.id), isGone: store.filesAreGone(entry))
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        if let tile = (item as? ScreenshotShelfCard)?.tile {
            tile.image = nil
            tile.reset()
        }
    }
}

/// Holds the keyboard for an instant; see `ScreenshotShelfPanel.releaseKeyboard`.
private final class ScreenshotShelfKeyboardRelay: NSPanel {
    override var canBecomeKey: Bool { true }
}
