import AppKit

/// The groups along the bar's far side: under a row, or beside a column. It comes out whole while the pointer is off the
/// cards and keeps nothing out at rest. It shows and lays out only; the surface draws and moves it, and the panel decides
/// when it opens and what a group does.
@MainActor
final class ScreenshotShelfTray: NSView, NSTextFieldDelegate {
    typealias Token = Design.ScreenshotShelf.Tray

    var onPick: (ScreenshotShelfFilter) -> Void = { _ in }
    var onAdd: () -> Void = {}
    /// The magnifier at the start of an open row was pressed.
    var onSearch: () -> Void = {}
    /// The name typed; nil when it was called off. False keeps the field open for another try.
    var onName: (_ name: String?, _ isFinal: Bool) -> Bool = { _, _ in true }

    var isVertical = false {
        didSet {
            guard isVertical != oldValue else { return }
            scroll.isVertical = isVertical
            updateParts()
            arrange()
        }
    }
    private(set) var tabs: [ScreenshotShelfTab] = []
    private let scroll = ScreenshotShelfScrollView()
    private let content = ScreenshotShelfTrayContent()
    private let addButton = ScreenshotShelfTab(title: "+")
    /// Only a row has it; a column searches from the bar's bottom line.
    let searchButton = SymbolButton(symbol: "magnifyingglass", label: L10n.text("screenshotShelf.search"))
    /// Shown while searching, in the magnifier's place.
    var searchField: NSView? {
        didSet {
            guard searchField !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let searchField { addSubview(searchField) }
            updateParts()
            arrange()
        }
    }
    private var field: ScreenshotShelfNameField?
    private var namedFilter: ScreenshotShelfFilter?
    private var selected = ScreenshotShelfFilter.all

    /// Whether the tray is out, or on its way out; clicks reach the groups only then.
    var isOpen = false

    private func updateParts() {
        searchButton.isHidden = isVertical || searchField != nil
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        wantsLayer = true
        scroll.documentView = content
        for view in [scroll, addButton, searchButton] {
            addSubview(view)
            view.wantsLayer = true
        }
        addButton.target = self
        addButton.action = #selector(add)
        searchButton.translatesAutoresizingMaskIntoConstraints = true
        searchButton.target = self
        searchButton.action = #selector(search)
        updateParts()
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Content

    func show(_ items: [(filter: ScreenshotShelfFilter, title: String)], selected: ScreenshotShelfFilter) {
        let moved = selected != self.selected
        self.selected = selected
        tabs.forEach { $0.removeFromSuperview() }
        tabs = items.map { item in
            let tab = ScreenshotShelfTab(title: item.title, filter: item.filter)
            tab.isSelected = item.filter == selected
            tab.target = self
            tab.action = #selector(pick(_:))
            content.addSubview(tab)
            return tab
        }
        let add = L10n.text("screenshotShelf.group.new")
        addButton.toolTip = add
        addButton.setAccessibilityLabel(add)
        setAccessibilityLabel(L10n.text("screenshotShelf.groups"))
        arrange()
        if moved { revealSelection() }
    }

    func tab(atWindowPoint point: CGPoint) -> ScreenshotShelfTab? {
        guard isOpen, scroll.frame.contains(convert(point, from: nil)) else { return nil }
        return tabs.first { $0.convert($0.bounds, to: nil).contains(point) }
    }

    private func revealSelection() {
        if let tab = tabs.first(where: \.isSelected) { content.scrollToVisible(tab.frame) }
    }

    /// What shows along the tray, in order, for popping in one by one.
    var visibleParts: [NSView] {
        let shown = scroll.documentVisibleRect
        let tabs = tabs.filter { !$0.isHidden && $0.frame.intersects(shown) }
        return ([searchField ?? searchButton] + tabs + [addButton]).filter { !$0.isHidden && $0.layer != nil }
    }

    @objc private func pick(_ tab: ScreenshotShelfTab) { if let filter = tab.filter { onPick(filter) } }
    @objc private func add() { onAdd() }
    @objc private func search() { onSearch() }

    // MARK: Naming

    var isNaming: Bool { field != nil }

    /// Puts a field in place of a group's tab, or at the end for a new group.
    func beginNaming(_ name: String, for filter: ScreenshotShelfFilter?) {
        endNaming()
        let field = ScreenshotShelfNameField(name: name)
        field.delegate = self
        self.field = field
        namedFilter = filter
        content.addSubview(field)
        arrange()
        content.scrollToVisible(field.frame)
        window?.makeFirstResponder(field)
    }

    func endNaming() {
        guard let field else { return }
        self.field = nil
        namedFilter = nil
        field.delegate = nil
        field.removeFromSuperview()
        arrange()
    }

    /// Takes the name typed so far, for when the user turns to something else.
    func commitNaming() {
        guard let field else { return }
        _ = onName(field.stringValue, true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): if !onName(textView.string, false) { NSSound.beep() }
        case #selector(NSResponder.cancelOperation(_:)): _ = onName(nil, true)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { commitNaming() }

    // MARK: Layout

    /// How long the tray is along the bar when everything in it shows.
    var fullLength: CGFloat {
        let count = CGFloat(tabs.count + (field != nil && namedFilter == nil ? 1 : 0))
        let tabs = tabs.reduce(0) { $0 + extent(of: $1) } + (field != nil && namedFilter == nil ? fieldLength : 0)
        return 2 * Token.endInset + leadLength + tabs + count * Token.tabSpacing + Token.tabHeight
    }

    /// The magnifier or the search field ahead of a row's groups, with the gap after it.
    private var leadLength: CGFloat {
        isVertical ? 0 : (searchField == nil ? Token.tabHeight : Token.searchWidth) + Token.tabSpacing
    }

    private var fieldLength: CGFloat { isVertical ? Token.tabHeight : Token.nameWidth }

    private func extent(of tab: ScreenshotShelfTab) -> CGFloat {
        if tab.filter == namedFilter, field != nil { return fieldLength }
        return isVertical ? Token.tabHeight : tab.fittingLength
    }

    /// Lays the groups out for a tray `length` points long; a longer list scrolls, with the plus always in view.
    func arrange(length: CGFloat? = nil) {
        if let length { arrangedLength = length }
        let room = max(0, min(arrangedLength, fullLength) - 2 * Token.endInset - Token.tabHeight - Token.tabSpacing - leadLength)
        let across = isVertical ? Token.columnDepth - 2 * Token.columnInset : Token.tabHeight
        func frame(_ start: CGFloat, _ length: CGFloat) -> CGRect {
            isVertical ? CGRect(x: 0, y: start, width: across, height: length) : CGRect(x: start, y: 0, width: length, height: across)
        }
        var place: CGFloat = 0
        for tab in tabs {
            let length = extent(of: tab)
            tab.frame = frame(place, length)
            tab.isHidden = field != nil && tab.filter == namedFilter
            if tab.isHidden { field?.frame = tab.frame }
            place += length + Token.tabSpacing
        }
        if let field, namedFilter == nil {
            field.frame = frame(place, fieldLength)
            place += fieldLength + Token.tabSpacing
        }
        content.frame.size = isVertical ? CGSize(width: across, height: max(0, place - Token.tabSpacing))
            : CGSize(width: max(0, place - Token.tabSpacing), height: across)
        scroll.frame.size = isVertical ? CGSize(width: across, height: room) : CGSize(width: room, height: across)
        addButton.frame.size = CGSize(width: isVertical ? across : Token.tabHeight, height: Token.tabHeight)
        needsLayout = true
    }

    private var arrangedLength = CGFloat.greatestFiniteMagnitude

    /// The groups centred along the tray; a column's lead from its outer end.
    override func layout() {
        super.layout()
        let length = 2 * Token.endInset + (isVertical ? scroll.frame.height : scroll.frame.width) + Token.tabSpacing + Token.tabHeight
        if isVertical {
            // From behind the bar: the outer end leads.
            let x = opensLeftward ? Token.columnInset : bounds.width - Token.columnDepth + Token.columnInset
            scroll.frame.origin = CGPoint(x: x, y: ((bounds.height - length) / 2).rounded() + Token.endInset)
            addButton.frame.origin = CGPoint(x: x, y: scroll.frame.maxY + Token.tabSpacing)
        } else {
            let y = ((Token.rowDepth - Token.tabHeight) / 4).rounded()
            let start = ((bounds.width - length - leadLength) / 2).rounded() + Token.endInset
            searchButton.frame = CGRect(x: start, y: y, width: Token.tabHeight, height: Token.tabHeight)
            scroll.frame.origin = CGPoint(x: start + leadLength, y: y)
            addButton.frame.origin = CGPoint(x: scroll.frame.maxX + Token.tabSpacing, y: y)
            searchField?.frame = CGRect(x: start, y: y, width: Token.searchWidth, height: Token.tabHeight)
        }
    }

    /// True beside a column at the right edge of the screen.
    var opensLeftward = false { didSet { needsLayout = true } }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isOpen || isNaming ? hit : self
    }

    override func mouseDown(with event: NSEvent) {}
}

private final class ScreenshotShelfTrayContent: NSView {
    override var isFlipped: Bool { true }
}

/// One group in the tray.
@MainActor
final class ScreenshotShelfTab: NSButton, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.Tray
    let filter: ScreenshotShelfFilter?
    var name: String { didSet { didChangeName() } }
    var isSelected = false {
        didSet {
            setAccessibilityValue(isSelected)
            needsDisplay = true
        }
    }
    private var palette = ThemePalette.system
    private var hoverArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }

    init(title: String, filter: ScreenshotShelfFilter? = nil) {
        self.filter = filter
        name = title
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        setAccessibilityRole(filter == nil ? .button : .radioButton)
        didChangeName()
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    /// No tooltip: the tab already shows its whole name.
    private func didChangeName() {
        setAccessibilityLabel(name)
        needsDisplay = true
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        needsDisplay = true
    }

    private func label(_ color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = .center
        return NSAttributedString(string: name, attributes: [
            .font: Design.Text.note.nsFont, .foregroundColor: color, .paragraphStyle: style
        ])
    }

    var fittingLength: CGFloat { ceil(label(palette.ink).size().width) + 2 * Token.tabPadding }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor? = isSelected ? palette.accent.withAlphaComponent(Token.selectedFillOpacity)
            : isHighlighted ? palette.toolbarPressedFill : isHovering ? palette.toolbarHoverFill : nil
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Token.tabRadius, yRadius: Token.tabRadius).fill()
        }
        let label = label(isSelected ? palette.accentInk : isHovering ? palette.ink : palette.inkSecondary)
        let height = ceil(label.size().height)
        let inset = min(Token.tabPadding, Design.Space.xs)
        label.draw(with: CGRect(x: inset, y: (bounds.height - height) / 2, width: bounds.width - 2 * inset, height: height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// Types a group's name in place.
@MainActor
final class ScreenshotShelfNameField: NSTextField, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.Tray

    func applyTheme(_ palette: ThemePalette) {
        textColor = palette.ink
        backgroundColor = palette.surfaceRaised
        layer?.borderColor = palette.focusStroke.cgColor
    }

    init(name: String) {
        super.init(frame: .zero)
        stringValue = name
        placeholderString = L10n.text("screenshotShelf.group.name")
        setAccessibilityLabel(L10n.text("screenshotShelf.group.name"))
        font = Design.Text.note.nsFont
        isBordered = false
        focusRingType = .none
        drawsBackground = true
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        wantsLayer = true
        layer?.cornerRadius = Token.tabRadius
        layer?.borderWidth = Token.nameBorder
        ThemeManager.shared.register(self)
    }

    required init?(coder: NSCoder) { nil }

    override class var cellClass: AnyClass? {
        get { ScreenshotShelfNameFieldCell.self }
        set {}
    }
}

/// Centers the one line of text, clear of the rounded border.
private final class ScreenshotShelfNameFieldCell: NSTextFieldCell {
    private func inner(_ rect: NSRect) -> NSRect {
        let height = ceil(cellSize(forBounds: rect).height)
        return CGRect(x: rect.minX + Design.Space.xs, y: rect.midY - height / 2, width: rect.width - 2 * Design.Space.xs, height: height)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect { super.drawingRect(forBounds: inner(rect)) }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: inner(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: inner(rect), in: controlView, editor: textObj, delegate: delegate, start: start, length: length)
    }
}

/// Finds cards by their words; see `ScreenshotShelfSearch`.
@MainActor
final class ScreenshotShelfSearchField: NSSearchField {
    init() {
        super.init(frame: .zero)
        controlSize = .small
        font = Design.Text.note.nsFont
        placeholderString = L10n.text("screenshotShelf.search")
        setAccessibilityLabel(L10n.text("screenshotShelf.search"))
        sendsSearchStringImmediately = true
        sendsWholeSearchString = false
        maximumRecents = 0
        usesSingleLineMode = true
    }

    required init?(coder: NSCoder) { nil }

    /// Whether the user is typing in it.
    var isEditing: Bool { currentEditor() != nil }

    /// The ✕ that clears the field.
    var cancelButton: NSButtonCell? { (cell as? NSSearchFieldCell)?.cancelButtonCell }
}
