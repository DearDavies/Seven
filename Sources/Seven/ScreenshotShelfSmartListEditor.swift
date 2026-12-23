import AppKit

/// A sheet on the shelf that names a smart list and sets the conditions its entries meet. Like the shelf, it takes the
/// keyboard without making Seven the active app.
@MainActor
final class ScreenshotShelfSmartListEditor: NSPanel, NSTextFieldDelegate, ThemeApplying {
    typealias Token = Design.ScreenshotShelf.SmartList
    typealias Rule = ScreenshotShelfRule

    struct App: Equatable {
        let bundle: String
        let name: String
    }

    /// Nil when the user called it off.
    var onFinish: (_ result: (name: String, rule: Rule)?) -> Void = { _ in }

    private let taken: Set<String>
    private let apps: [App]
    private var conditions: [Rule.Condition]

    private let nameField = NSTextField()
    private let matchButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rows = NSStackView()
    private let addButton = NSButton()
    private let hint = NSTextField(labelWithString: "")
    private let doneButton = NSButton()
    private let cancelButton = NSButton()

    /// Apps something on the shelf was copied in, by name.
    static func apps(in entries: [ScreenshotShelfStore.Entry]) -> [App] {
        var seen = Set<String>()
        let apps = entries.compactMap { entry -> App? in
            guard let bundle = entry.sourceBundle, let name = entry.source, seen.insert(bundle).inserted else { return nil }
            return App(bundle: bundle, name: name)
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    init(name: String, rule: Rule?, isNew: Bool, apps: [App], taken: Set<String>) {
        self.taken = taken
        var apps = apps
        // An app chosen before keeps its place even when nothing from it is left on the shelf.
        for case .app(let bundle, let name) in rule?.conditions ?? [] where !apps.contains(where: { $0.bundle == bundle }) {
            apps.append(App(bundle: bundle, name: name))
        }
        self.apps = apps
        conditions = rule?.conditions.isEmpty == false ? rule?.conditions ?? [] : [.kind(.text)]
        super.init(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false

        let title = NSTextField(labelWithString: L10n.text(isNew ? "screenshotShelf.smart.newTitle" : "screenshotShelf.smart.editTitle"))
        title.font = Design.Text.sectionTitle.nsFont

        let nameLabel = NSTextField(labelWithString: L10n.text("name"))
        nameLabel.font = Design.Text.settingsRow.nsFont
        nameField.stringValue = name
        nameField.placeholderString = L10n.text("screenshotShelf.smart.namePlaceholder")
        nameField.font = Design.Text.settingsRow.nsFont
        nameField.delegate = self
        nameField.setAccessibilityLabel(L10n.text("name"))
        let nameRow = NSStackView(views: [nameLabel, nameField])
        nameRow.spacing = Design.Space.s

        for match in Rule.Match.allCases {
            matchButton.addItem(withTitle: L10n.text("screenshotShelf.smart.match.\(match.rawValue)"))
            matchButton.lastItem?.representedObject = match.rawValue
        }
        matchButton.selectItem(at: Rule.Match.allCases.firstIndex(of: rule?.match ?? .all) ?? 0)

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = Design.Space.s

        addButton.title = L10n.text("screenshotShelf.smart.addCondition")
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.imagePosition = .imageLeading
        addButton.bezelStyle = .accessoryBarAction
        addButton.target = self
        addButton.action = #selector(addCondition)

        hint.font = Design.Text.note.nsFont
        hint.isHidden = true

        cancelButton.title = L10n.text("cancel")
        cancelButton.bezelStyle = .push
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        doneButton.title = L10n.text(isNew ? "screenshotShelf.smart.create" : "screenshotShelf.smart.done")
        doneButton.bezelStyle = .push
        doneButton.keyEquivalent = "\r"
        doneButton.target = self
        doneButton.action = #selector(finish)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [hint, spacer, cancelButton, doneButton])
        buttons.spacing = Design.Space.s

        let stack = NSStackView(views: [title, nameRow, matchButton, rows, addButton, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Space.m
        stack.setCustomSpacing(Design.Space.l, after: addButton)
        stack.edgeInsets = NSEdgeInsets(top: Design.Layout.pageInset, left: Design.Layout.pageInset,
                                        bottom: Design.Layout.pageInset, right: Design.Layout.pageInset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: Token.width),
            nameRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Design.Layout.pageInset),
            rows.widthAnchor.constraint(equalTo: nameRow.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: nameRow.widthAnchor)
        ])
        contentView = content
        initialFirstResponder = nameField
        ThemeManager.shared.register(self)
        rebuildRows()
    }

    func applyTheme(_ palette: ThemePalette) {
        hint.textColor = palette.error
    }

    /// What the sheet would save, once its name is free and every condition has what it needs.
    var result: (name: String, rule: Rule)? {
        guard let name = ScreenshotShelfGroup.cleaned(nameField.stringValue), !taken.contains(name) else { return nil }
        let match = (matchButton.selectedItem?.representedObject as? String).flatMap(Rule.Match.init) ?? .all
        let rule = Rule(match: match, conditions: conditions)
        return rule.isComplete ? (name, rule) : nil
    }

    // MARK: Conditions

    private enum Field: Int, CaseIterable {
        case kind, app, text, period

        init(_ condition: Rule.Condition) {
            switch condition {
            case .kind: self = .kind
            case .app: self = .app
            case .text: self = .text
            case .period: self = .period
            }
        }

        var key: String {
            switch self {
            case .kind: "screenshotShelf.smart.field.kind"
            case .app: "screenshotShelf.smart.field.app"
            case .text: "screenshotShelf.smart.field.text"
            case .period: "screenshotShelf.smart.field.period"
            }
        }
    }

    private func defaultCondition(_ field: Field) -> Rule.Condition? {
        switch field {
        case .kind: .kind(.text)
        case .app: apps.first.map { .app(bundle: $0.bundle, name: $0.name) }
        case .text: .text("")
        case .period: .period(.today)
        }
    }

    private func rebuildRows() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, condition) in conditions.enumerated() { rows.addArrangedSubview(row(for: condition, at: index)) }
        refresh()
        resizeToFit()
    }

    private func row(for condition: Rule.Condition, at index: Int) -> NSView {
        let field = NSPopUpButton(frame: .zero, pullsDown: false)
        for kind in Field.allCases {
            field.addItem(withTitle: L10n.text(kind.key))
            // Nothing on the shelf came from an app yet, so there is none to choose.
            field.lastItem?.isEnabled = kind != .app || !apps.isEmpty
        }
        field.autoenablesItems = false
        field.selectItem(at: Field(condition).rawValue)
        field.tag = index
        field.target = self
        field.action = #selector(fieldChanged(_:))
        field.setAccessibilityLabel(L10n.format("screenshotShelf.smart.condition", Int64(index + 1)))

        let value: NSView
        switch condition {
        case .kind(let kind):
            value = popUp(Rule.Kind.allCases.map { L10n.text("screenshotShelf.smart.kind.\($0.rawValue)") },
                          selected: Rule.Kind.allCases.firstIndex(of: kind), index: index)
        case .app(let bundle, _):
            value = popUp(apps.map(\.name), selected: apps.firstIndex { $0.bundle == bundle }, index: index)
        case .text(let text):
            let input = NSTextField(string: text)
            input.placeholderString = L10n.text("screenshotShelf.smart.textPlaceholder")
            input.font = Design.Text.settingsRow.nsFont
            input.tag = index
            input.delegate = self
            input.setAccessibilityLabel(L10n.text("screenshotShelf.smart.field.text"))
            value = input
        case .period(let period):
            value = popUp(Rule.Period.allCases.map { L10n.text("screenshotShelf.smart.period.\($0.rawValue)") },
                          selected: Rule.Period.allCases.firstIndex(of: period), index: index)
        }
        value.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let remove = NSButton(image: NSImage(systemSymbolName: "minus", accessibilityDescription: nil) ?? NSImage(),
                              target: self, action: #selector(removeCondition(_:)))
        remove.bezelStyle = .accessoryBarAction
        remove.tag = index
        remove.isEnabled = conditions.count > 1
        remove.setAccessibilityLabel(L10n.text("screenshotShelf.smart.removeCondition"))

        let row = NSStackView(views: [field, value, remove])
        row.spacing = Design.Space.s
        field.widthAnchor.constraint(equalToConstant: Token.fieldWidth).isActive = true
        return row
    }

    private func popUp(_ titles: [String], selected: Int?, index: Int) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: titles)
        if let selected { button.selectItem(at: selected) }
        button.tag = index
        button.target = self
        button.action = #selector(valueChanged(_:))
        return button
    }

    @objc private func fieldChanged(_ button: NSPopUpButton) {
        guard conditions.indices.contains(button.tag), let field = Field(rawValue: button.indexOfSelectedItem),
              field != Field(conditions[button.tag]), let condition = defaultCondition(field) else { return }
        conditions[button.tag] = condition
        rebuildRows()
    }

    @objc private func valueChanged(_ button: NSPopUpButton) {
        guard conditions.indices.contains(button.tag) else { return }
        let selected = button.indexOfSelectedItem
        switch conditions[button.tag] {
        case .kind: if Rule.Kind.allCases.indices.contains(selected) { conditions[button.tag] = .kind(Rule.Kind.allCases[selected]) }
        case .app: if apps.indices.contains(selected) { conditions[button.tag] = .app(bundle: apps[selected].bundle, name: apps[selected].name) }
        case .period: if Rule.Period.allCases.indices.contains(selected) { conditions[button.tag] = .period(Rule.Period.allCases[selected]) }
        case .text: break
        }
        refresh()
    }

    @objc private func addCondition() {
        conditions.append(.kind(.text))
        rebuildRows()
    }

    @objc private func removeCondition(_ button: NSButton) {
        guard conditions.count > 1, conditions.indices.contains(button.tag) else { return }
        conditions.remove(at: button.tag)
        rebuildRows()
    }

    func controlTextDidChange(_ notification: Notification) {
        if let input = notification.object as? NSTextField, input !== nameField, conditions.indices.contains(input.tag),
           case .text = conditions[input.tag] {
            conditions[input.tag] = .text(input.stringValue)
        }
        refresh()
    }

    // MARK: Finishing

    private func refresh() {
        let name = ScreenshotShelfGroup.cleaned(nameField.stringValue)
        let isTaken = name.map(taken.contains) ?? false
        hint.stringValue = isTaken ? L10n.text("screenshotShelf.smart.nameTaken") : ""
        hint.isHidden = !isTaken
        doneButton.isEnabled = result != nil
    }

    private func resizeToFit() {
        guard let contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize
        var frame = frameRect(forContentRect: NSRect(origin: .zero, size: size))
        // A sheet grows and shrinks downward from the edge it hangs from.
        frame.origin = CGPoint(x: self.frame.minX, y: self.frame.maxY - frame.height)
        setFrame(frame, display: true, animate: false)
    }

    @objc private func cancel() { onFinish(nil) }

    @objc private func finish() {
        guard let result else { NSSound.beep(); return }
        onFinish(result)
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { cancel() }
}
