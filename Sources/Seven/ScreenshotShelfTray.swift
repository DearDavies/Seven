import AppKit

/// The groups on the bar's own line: along a row's bottom line, the magnifier, every group and the plus; along a column's
/// top line, the current group, which opens the list, and the magnifier. It shows and lays out only; the panel decides
/// what a group does.
@MainActor
final class ScreenshotShelfTray: NSView, NSTextFieldDelegate {
    typealias Token = Design.ScreenshotShelf.Tray

    var onPick: (ScreenshotShelfFilter) -> Void = { _ in }
    var onAdd: () -> Void = {}
    var onSearch: () -> Void = {}
    /// A column's current group was pressed; the panel lists the groups below it.
    var onPicker: (NSView) -> Void = { _ in }
    /// The name typed; nil when it was called off. False keeps the field open for another try.
    var onName: (_ name: String?, _ isFinal: Bool) -> Bool = { _, _ in true }

    var isVertical = false {
        didSet {
            guard isVertical != oldValue else { return }
            updateParts()
            arrange()
        }
    }
    private(set) var tabs: [ScreenshotShelfTab] = []
    /// A column's one tab: the current group.
    private(set) var picker = ScreenshotShelfTab(title: "")
    private let scroll = ScreenshotShelfScrollView()
    private let content = ScreenshotShelfTrayContent()
    private let addButton = ScreenshotShelfTab(title: "+")
    let searchButton = SymbolButton(symbol: "magnifyingglass", label: L10n.text("screenshotShelf.search"))
    /// Shown while searching, in the magnifier's place along a row and across the whole line of a column.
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

    private func updateParts() {
        searchButton.isHidden = searchField != nil
        scroll.isHidden = isVertical
        addButton.isHidden = isVertical
        picker.isHidden = !isVertical || searchField != nil || field != nil
        needsLayout = true
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        scroll.documentView = content
        for view in [scroll, addButton, searchButton, picker] { addSubview(view) }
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
        picker.removeFromSuperview()
        picker = ScreenshotShelfTab(title: items.first { $0.filter == selected }?.title ?? "", filter: selected)
        picker.showsChevron = true
        picker.target = self
        picker.action = #selector(openPicker)
        addSubview(picker)
        let add = L10n.text("screenshotShelf.group.new")
        addButton.toolTip = add
        addButton.setAccessibilityLabel(add)
        setAccessibilityLabel(L10n.text("screenshotShelf.groups"))
        updateParts()
        arrange()
        if moved { revealSelection() }
    }

    func tab(atWindowPoint point: CGPoint) -> ScreenshotShelfTab? {
        if isVertical { return !picker.isHidden && picker.convert(picker.bounds, to: nil).contains(point) ? picker : nil }
        guard scroll.frame.contains(convert(point, from: nil)) else { return nil }
        return tabs.first { $0.convert($0.bounds, to: nil).contains(point) }
    }

    private func revealSelection() {
        if !isVertical, let tab = tabs.first(where: \.isSelected) { content.scrollToVisible(tab.frame) }
    }

    @objc private func pick(_ tab: ScreenshotShelfTab) { if let filter = tab.filter { onPick(filter) } }
    @objc private func openPicker() { onPicker(picker) }
    @objc private func add() { onAdd() }
    @objc private func search() { onSearch() }

    // MARK: Naming

    var isNaming: Bool { field != nil }

    /// Puts a field in place of a group's tab, or at the end for a new group; in a column, in place of the current group.
    func beginNaming(_ name: String, for filter: ScreenshotShelfFilter?) {
        endNaming()
        let field = ScreenshotShelfNameField(name: name)
        field.delegate = self
        self.field = field
        namedFilter = filter
        if isVertical { addSubview(field) } else { content.addSubview(field) }
        updateParts()
        arrange()
        layoutSubtreeIfNeeded()
        if !isVertical { content.scrollToVisible(field.frame) }
        window?.makeFirstResponder(field)
    }

    func endNaming() {
        guard let field else { return }
        self.field = nil
        namedFilter = nil
        field.delegate = nil
        field.removeFromSuperview()
        updateParts()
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

    /// How long a row's line is when every group shows.
    var fullLength: CGFloat {
        let count = CGFloat(tabs.count + (field != nil && namedFilter == nil ? 1 : 0))
        let tabs = tabs.reduce(0) { $0 + extent(of: $1) } + (field != nil && namedFilter == nil ? Token.nameWidth : 0)
        return leadLength + tabs + count * Token.tabSpacing + Token.tabHeight
    }

    /// The magnifier or the search field ahead of a row's groups, with the gap after it.
    private var leadLength: CGFloat { (searchField == nil ? Token.tabHeight : Token.searchWidth) + Token.tabSpacing }

    private func extent(of tab: ScreenshotShelfTab) -> CGFloat {
        tab.filter == namedFilter && field != nil ? Token.nameWidth : tab.fittingLength
    }

    /// Lays a row's groups out; a longer list scrolls, with the plus always in view.
    func arrange() {
        guard !isVertical else { needsLayout = true; return }
        var place: CGFloat = 0
        for tab in tabs {
            let length = extent(of: tab)
            tab.frame = CGRect(x: place, y: 0, width: length, height: Token.tabHeight)
            tab.isHidden = field != nil && tab.filter == namedFilter
            if tab.isHidden { field?.frame = tab.frame }
            place += length + Token.tabSpacing
        }
        if let field, namedFilter == nil {
            field.frame = CGRect(x: place, y: 0, width: Token.nameWidth, height: Token.tabHeight)
            place += Token.nameWidth + Token.tabSpacing
        }
        content.frame.size = CGSize(width: max(0, place - Token.tabSpacing), height: Token.tabHeight)
        addButton.frame.size = CGSize(width: Token.tabHeight, height: Token.tabHeight)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = Token.tabHeight
        let y = ((bounds.height - height) / 2).rounded()
        if isVertical {
            searchButton.frame = CGRect(x: bounds.width - height, y: y, width: height, height: height)
            let room = max(0, (searchField == nil ? searchButton.frame.minX - Token.tabSpacing : bounds.width))
            picker.frame = CGRect(x: 0, y: y, width: min(picker.fittingLength, room), height: height)
            field?.frame = CGRect(x: 0, y: y, width: room, height: height)
            searchField?.frame = CGRect(x: 0, y: y, width: room, height: height)
            return
        }
        searchButton.frame = CGRect(x: 0, y: y, width: height, height: height)
        searchField?.frame = CGRect(x: 0, y: y, width: Token.searchWidth, height: height)
        let room = max(0, bounds.width - leadLength - Token.tabSpacing - height)
        scroll.frame = CGRect(x: leadLength, y: y, width: min(room, content.frame.width), height: height)
        addButton.frame.origin = CGPoint(x: scroll.frame.maxX + Token.tabSpacing, y: y)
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

    /// Ends the name with a small chevron, for a tab that opens a list.
    var showsChevron = false { didSet { needsDisplay = true } }

    var fittingLength: CGFloat {
        let chevron = showsChevron ? Token.chevronGap + ceil(chevron(palette.ink)?.size.width ?? Token.chevronSize) : 0
        return ceil(label(palette.ink).size().width) + 2 * Token.tabPadding + chevron
    }

    private func chevron(_ color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: Token.chevronSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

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
        let color = isSelected ? palette.accentInk : isHovering ? palette.ink : palette.inkSecondary
        let label = label(color)
        let height = ceil(label.size().height)
        let inset = min(Token.tabPadding, Design.Space.xs)
        var text = CGRect(x: inset, y: (bounds.height - height) / 2, width: bounds.width - 2 * inset, height: height)
        if showsChevron, let chevron = chevron(color) {
            // The name keeps its own width when it fits, with the chevron right after it.
            let room = Token.chevronGap + ceil(chevron.size.width)
            let width = min(ceil(label.size().width), max(0, bounds.width - 2 * Token.tabPadding - room))
            text = CGRect(x: Token.tabPadding, y: text.minY, width: width, height: height)
            chevron.draw(in: CGRect(x: text.maxX + Token.chevronGap, y: ((bounds.height - chevron.size.height) / 2).rounded(),
                                    width: chevron.size.width, height: chevron.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        label.draw(with: text, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
