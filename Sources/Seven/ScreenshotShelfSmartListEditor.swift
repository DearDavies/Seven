import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A window that names a smart list and sets the conditions its entries meet: the name on top, then one card that reads as
/// a sentence ("matching all of the following") with a row per condition. The shelf closes while it is open.
@MainActor
final class ScreenshotShelfSmartListEditor: NSWindow, NSWindowDelegate {
    typealias Token = Design.ScreenshotShelf.SmartList
    typealias Rule = ScreenshotShelfRule

    struct App: Equatable {
        let bundle: String
        let name: String

        static let seven = App(bundle: ScreenshotShelfRule.seven.bundle, name: ScreenshotShelfRule.seven.name)
    }

    /// Nil when the user called it off. False keeps the window open: what the user set could not be saved.
    var onFinish: (_ result: (name: String, rule: Rule)?) -> Bool = { _ in true }

    private let draft: ScreenshotShelfSmartListDraft
    private var isFinished = false

    /// The one open, kept alive while it is.
    private(set) static var current: ScreenshotShelfSmartListEditor?
    static var isOpen: Bool { current != nil }

    /// Apps something on the shelf came from, by name; Seven's own screenshots and recordings come from Seven.
    static func apps(in entries: [ScreenshotShelfStore.Entry]) -> [App] {
        var seen = Set<String>()
        let apps = entries.compactMap { entry -> App? in
            guard let bundle = entry.appBundle, let name = entry.appName, seen.insert(bundle).inserted else { return nil }
            return App(bundle: bundle, name: name)
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Apps open now, offered after those on the shelf.
    /// Seven is among them, which the settings' app lists leave out, so that its captures can be chosen ahead of time.
    static func running() -> [App] {
        [.seven] + SettingsApplicationEntry.running { _ in true }.map { App(bundle: $0.id, name: $0.name) }
    }

    /// Opens the editor for the smart list `id`, or for a new one, centred on `screen`, and saves what the user settles
    /// on. `finished` gets the list saved, or nil when nothing was. One already open comes forward instead.
    static func present(_ id: UUID?, store: ScreenshotShelfStore, on screen: NSScreen?, finished: @escaping (UUID?) -> Void) {
        if let current {
            NSApp.activate(ignoringOtherApps: true)
            current.makeKeyAndOrderFront(nil)
            return
        }
        let group = id.flatMap { id in store.groups.first { $0.id == id && $0.isSmart } }
        guard id == nil || group != nil else { return }
        let taken = Set(store.groups.filter { $0.id != id }.map(\.name)).union(ScreenshotShelfFilter.builtIn.map { $0.title(in: []) })
        let editor = ScreenshotShelfSmartListEditor(name: group?.name ?? "", rule: group?.rule, isNew: group == nil,
                                                    apps: apps(in: store.entries), taken: taken)
        // Called off, the user goes back to where they were; a list saved is shown on the shelf, which reopens.
        let previous = NSWorkspace.shared.frontmostApplication
        editor.onFinish = { [weak editor] result in
            guard let editor else { return true }
            var saved: UUID?
            if let result {
                if let id {
                    saved = store.updateSmartGroup(id, name: result.name, rule: result.rule) ? id : nil
                } else {
                    saved = store.addGroup(named: result.name, rule: result.rule)?.id
                }
                // Not saved: the window stays with what the user set, to try again or call off.
                guard saved != nil else { NSSound.beep(); return false }
            } else if let previous, previous != NSRunningApplication.current {
                previous.activate()
            }
            current = nil
            editor.close()
            finished(saved)
            return true
        }
        current = editor
        if let visible = (screen ?? NSScreen.main)?.visibleFrame {
            editor.setFrameOrigin(CGPoint(x: visible.midX - editor.frame.width / 2, y: visible.midY - editor.frame.height / 2))
        } else {
            editor.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        editor.makeKeyAndOrderFront(nil)
    }

    init(name: String, rule: Rule?, isNew: Bool, apps: [App], taken: Set<String>) {
        var apps = apps
        // An app chosen before keeps its place even when nothing from it is left on the shelf.
        for case .app(let bundle, let name) in rule?.conditions ?? [] where !apps.contains(where: { $0.bundle == bundle }) {
            apps.append(App(bundle: bundle, name: name))
        }
        let running = Self.running().filter { app in !apps.contains { $0.bundle == app.bundle } }
        draft = ScreenshotShelfSmartListDraft(name: name, rule: rule, apps: apps, running: running, taken: taken)
        super.init(contentRect: NSRect(origin: .zero, size: Token.size), styleMask: [.titled, .closable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = L10n.text(isNew ? "screenshotShelf.smart.newTitle" : "screenshotShelf.smart.editTitle")
        // The title bar runs into the form without a line between them.
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        delegate = self
        let form = ScreenshotShelfSmartListForm(draft: draft, isNew: isNew,
                                                cancel: { [weak self] in self?.end(nil) },
                                                finish: { [weak self] in self?.save() })
        let host = ChromeHostingView(content: form)
        host.sizingOptions = []
        contentView = host
        setContentSize(Token.size)
    }

    /// What the window would save, once its name is free and every condition has what it needs.
    var result: (name: String, rule: Rule)? { draft.result }

    /// What "Create" and "Save" do.
    func save() {
        guard let result else { NSSound.beep(); return }
        end(result)
    }

    private func end(_ result: (name: String, rule: Rule)?) {
        guard !isFinished else { return }
        isFinished = true
        isFinished = onFinish(result)
    }

    override func cancelOperation(_ sender: Any?) { end(nil) }

    /// The close button calls it off.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        end(nil)
        return false
    }
}

/// What the window holds while the user edits it.
@MainActor
final class ScreenshotShelfSmartListDraft: ObservableObject {
    typealias Rule = ScreenshotShelfRule

    /// What a condition looks at; changing it starts the condition over with a value of that kind.
    enum Field: Hashable, CaseIterable {
        case kind, app, text, period, fileExtension

        init(_ condition: Rule.Condition) {
            switch condition {
            case .kind: self = .kind
            case .app: self = .app
            case .text: self = .text
            case .period: self = .period
            case .fileExtension: self = .fileExtension
            }
        }

        var key: String {
            switch self {
            case .kind: "screenshotShelf.smart.field.kind"
            case .app: "screenshotShelf.smart.field.app"
            case .text: "screenshotShelf.smart.field.text"
            case .period: "screenshotShelf.smart.field.period"
            case .fileExtension: "screenshotShelf.smart.field.extension"
            }
        }
    }

    struct Row: Identifiable {
        let id = UUID()
        var condition: Rule.Condition
    }

    @Published var name: String
    @Published var match: Rule.Match
    @Published var rows: [Row]
    /// Apps something on the shelf came from, and those the user picked since.
    @Published private(set) var apps: [ScreenshotShelfSmartListEditor.App]
    /// Apps open now that nothing on the shelf came from yet.
    let running: [ScreenshotShelfSmartListEditor.App]
    private let taken: Set<String>

    init(name: String, rule: Rule?, apps: [ScreenshotShelfSmartListEditor.App], running: [ScreenshotShelfSmartListEditor.App] = [],
         taken: Set<String>) {
        self.name = name
        self.apps = apps
        self.running = running
        self.taken = taken
        match = rule?.match ?? .all
        let conditions = rule?.conditions.isEmpty == false ? rule?.conditions ?? [] : [.kind(.text)]
        rows = conditions.map { Row(condition: $0) }
    }

    /// An app chosen from all of them joins those offered.
    func offer(_ app: ScreenshotShelfSmartListEditor.App) {
        if !apps.contains(app) { apps.append(app) }
    }

    var isNameTaken: Bool { ScreenshotShelfGroup.cleaned(name).map(taken.contains) ?? false }

    var result: (name: String, rule: Rule)? {
        guard let name = ScreenshotShelfGroup.cleaned(name), !taken.contains(name) else { return nil }
        let rule = Rule(match: match, conditions: rows.map(\.condition))
        return rule.isComplete ? (name, rule) : nil
    }

    func field(of id: Row.ID) -> Binding<Field> {
        Binding { [weak self] in
            self?.rows.first { $0.id == id }.map { Field($0.condition) } ?? .kind
        } set: { [weak self] field in
            guard let self, let index = rows.firstIndex(where: { $0.id == id }), Field(rows[index].condition) != field,
                  let condition = defaultCondition(field) else { return }
            rows[index].condition = condition
        }
    }

    func condition(of id: Row.ID) -> Binding<Rule.Condition> {
        Binding { [weak self] in
            self?.rows.first { $0.id == id }?.condition ?? .kind(.text)
        } set: { [weak self] condition in
            guard let self, let index = rows.firstIndex(where: { $0.id == id }) else { return }
            rows[index].condition = condition
        }
    }

    /// A new condition goes right below the one whose plus was clicked, or at the end.
    func add(after id: Row.ID? = nil) {
        let index = id.flatMap { id in rows.firstIndex { $0.id == id } }.map { $0 + 1 } ?? rows.endIndex
        rows.insert(Row(condition: .kind(.text)), at: index)
    }

    func remove(_ id: Row.ID) {
        guard rows.count > 1 else { return }
        rows.removeAll { $0.id == id }
    }

    private func defaultCondition(_ field: Field) -> Rule.Condition? {
        switch field {
        case .kind: .kind(.text)
        case .app: (apps.first ?? running.first).map { .app(bundle: $0.bundle, name: $0.name) }
        case .text: .text("")
        case .period: .period(.today)
        case .fileExtension: .fileExtension("")
        }
    }
}

/// The window's layout: the name beside its label, a card of conditions headed by how they combine, and the buttons in a
/// bar at the bottom.
private struct ScreenshotShelfSmartListForm: View {
    typealias Rule = ScreenshotShelfRule
    typealias Token = ScreenshotShelfSmartListEditor.Token
    typealias App = ScreenshotShelfSmartListEditor.App

    @ObservedObject var draft: ScreenshotShelfSmartListDraft
    @Environment(\.theme) private var theme
    let isNew: Bool
    let cancel: () -> Void
    let finish: () -> Void

    /// Stands in the app menu for "Other Apps…", which asks for one in a file panel.
    private static let otherApp = "\u{0}other"

    var body: some View {
        // Laid out like the settings' sheet for adding languages: its insets, spacing and buttons.
        VStack(alignment: .leading, spacing: Design.Settings.languageAdditionHeaderSpacing) {
            nameRow
            conditions
            HStack {
                Spacer()
                Button(action: cancel) {
                    Text(L10n.text("cancel")).frame(minWidth: Design.Settings.languageAdditionButtonLabelWidth)
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                Button(action: finish) {
                    let label = Text(L10n.text(isNew ? "screenshotShelf.smart.create" : "save"))
                        .frame(minWidth: Design.Settings.languageAdditionButtonLabelWidth)
                    if theme.usesNativeAccent || draft.result == nil { label } else { label.foregroundStyle(theme.swiftUI.onAccent) }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.usesNativeAccent ? nil : theme.swiftUI.accentFill)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.result == nil)
            }
            .padding(.top, Design.Settings.languageAdditionActionsSpacing - Design.Settings.languageAdditionHeaderSpacing)
        }
        .font(Design.Settings.rowFont)
        .padding(.horizontal, Design.Settings.languageAdditionInset)
        .padding(.top, Design.Settings.languageAdditionInset)
        .padding(.bottom, Design.Settings.languageAdditionActionsSpacing)
        .frame(width: Token.size.width, height: Token.size.height)
    }

    private var nameRow: some View {
        VStack(alignment: .leading, spacing: Design.Space.xs) {
            HStack(spacing: Design.Space.s) {
                Text(L10n.text("screenshotShelf.smart.namePlaceholder"))
                // The label beside it says what goes in, so the field shows no placeholder of its own.
                TextField(L10n.text("screenshotShelf.smart.namePlaceholder"), text: $draft.name, prompt: Text(verbatim: ""))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            .frame(height: Design.Settings.controlHeight)
            if draft.isNameTaken { SettingsStatus(text: L10n.text("screenshotShelf.smart.nameTaken"), isError: true) }
        }
        .padding(.bottom, Design.Settings.languageAdditionHeaderSpacing)
    }

    /// A card headed by how the conditions combine, on a tinted band without a line under it, then one row per condition,
    /// scrolling once they outgrow the card.
    private var conditions: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.block, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            matchRow
                .padding(.horizontal, Design.Layout.cardInset)
                .frame(minHeight: Design.Settings.secondaryRowHeight + Design.Space.s)
                // Translucent, so the band stays a shade off the card in both appearances.
                // A plain rectangle: left to itself the band would round its lower corners like the card's.
                .background(ThemeStyle.formCardFill, in: Rectangle())
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(draft.rows) { conditionRow($0).frame(minHeight: Design.Settings.secondaryRowHeight) }
                }
                .padding(.horizontal, Design.Layout.cardInset)
                .padding(.vertical, Design.Space.xs)
            }
            .frame(maxHeight: .infinity)
        }
        // As the permission cards are: their raised fill would glare in the system's dark appearance.
        .background(theme.isSystem && theme.variant == .dark ? ThemeStyle.blockFill : ThemeStyle.permissionCardFill, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(ThemeStyle.permissionCardStroke).allowsHitTesting(false) }
    }

    /// "Include items matching [all] of the following conditions": the words in the secondary colour, as a header's are,
    /// the picker standing in the sentence.
    private var matchRow: some View {
        HStack(spacing: Design.Space.xs) {
            Text(L10n.text("screenshotShelf.smart.match.prefix")).foregroundStyle(ThemeStyle.nativeSecondary)
            choice("screenshotShelf.smart.match.prefix", $draft.match, named: "screenshotShelf.smart.match")
            Text(L10n.text("screenshotShelf.smart.match.suffix")).foregroundStyle(ThemeStyle.nativeSecondary)
            Spacer(minLength: 0)
        }
    }

    private func conditionRow(_ row: ScreenshotShelfSmartListDraft.Row) -> some View {
        HStack(spacing: Design.Space.s) {
            Picker(L10n.text("screenshotShelf.smart.field"), selection: draft.field(of: row.id)) {
                ForEach(ScreenshotShelfSmartListDraft.Field.allCases, id: \.self) { Text(L10n.text($0.key)).tag($0) }
            }
            .labelsHidden()
            .frame(width: Token.fieldWidth)
            value(draft.condition(of: row.id))
            Spacer(minLength: Design.Space.s)
            SettingsCompactAction(symbol: "minus", title: L10n.text("screenshotShelf.smart.removeCondition")) { draft.remove(row.id) }.fixedSize()
                .disabled(draft.rows.count < 2)
            SettingsCompactAction(symbol: "plus", title: L10n.text("screenshotShelf.smart.addCondition"), tint: .accentInk) { draft.add(after: row.id) }.fixedSize()
        }
    }

    @ViewBuilder private func value(_ condition: Binding<Rule.Condition>) -> some View {
        switch condition.wrappedValue {
        case .kind(let kind):
            choice("screenshotShelf.smart.field.kind", Binding { kind } set: { condition.wrappedValue = .kind($0) }, named: "screenshotShelf.smart.kind")
        case .app(let bundle, _):
            Picker(L10n.text("screenshotShelf.smart.field.app"), selection: Binding { bundle } set: { chosen in
                if chosen == Self.otherApp {
                    // After the menu has closed, so the panel attaches to a settled window.
                    DispatchQueue.main.async { chooseApp(for: condition) }
                } else if let app = (draft.apps + draft.running).first(where: { $0.bundle == chosen }) {
                    condition.wrappedValue = .app(bundle: app.bundle, name: app.name)
                }
            }) {
                if !draft.apps.isEmpty {
                    Section(L10n.text("screenshotShelf.smart.appsOnShelf")) { ForEach(draft.apps, id: \.bundle, content: appItem) }
                }
                if !draft.running.isEmpty {
                    Section(L10n.text("capture.deliver.running")) { ForEach(draft.running, id: \.bundle, content: appItem) }
                }
                Divider()
                Text(L10n.text("capture.deliver.otherApps")).tag(Self.otherApp)
            }
            .labelsHidden()
            .fixedSize()
        case .text(let text):
            field("screenshotShelf.smart.field.text", Binding { text } set: { condition.wrappedValue = .text($0) },
                  prompt: "screenshotShelf.smart.textPlaceholder")
        case .fileExtension(let text):
            field("screenshotShelf.smart.field.extension", Binding { text } set: { condition.wrappedValue = .fileExtension($0) },
                  prompt: "screenshotShelf.smart.extensionPlaceholder")
        case .period(let period):
            choice("screenshotShelf.smart.field.period", Binding { period } set: { condition.wrappedValue = .period($0) },
                   named: "screenshotShelf.smart.period")
        }
    }

    /// A menu of every case, each titled by the string under `names` and its raw value.
    private func choice<Value: CaseIterable & Hashable & RawRepresentable>(_ title: String, _ selection: Binding<Value>,
                                                                         named names: String) -> some View
    where Value.AllCases: RandomAccessCollection, Value.RawValue == String {
        Picker(L10n.text(title), selection: selection) {
            ForEach(Value.allCases, id: \.self) { Text(L10n.text("\(names).\($0.rawValue)")).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String) -> some View {
        TextField(L10n.text(title), text: text, prompt: Text(L10n.text(prompt)))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
    }

    private func appItem(_ app: App) -> some View {
        Label { Text(app.name) } icon: { Image(nsImage: Self.icon(of: app.bundle)) }.tag(app.bundle)
    }

    /// Any app on this Mac, picked the way the settings' app lists pick one.
    private func chooseApp(for condition: Binding<Rule.Condition>) {
        SettingsApplicationEntry.chooseApps(multiple: false, prompt: L10n.text("screenshotShelf.smart.chooseApp")) { urls in
            guard let url = urls.first else { return }
            // The settings' lists refuse Seven itself, which a smart list may well mean.
            let isSeven = Bundle(url: url)?.bundleIdentifier == ScreenshotShelfRule.seven.bundle
            guard let app = isSeven ? App.seven : SettingsApplicationEntry.at(url).map({ App(bundle: $0.id, name: $0.name) }) else { return }
            draft.offer(app)
            condition.wrappedValue = .app(bundle: app.bundle, name: app.name)
        }
    }

    /// The app's own icon at menu size, or a generic app icon once the app is gone from this Mac.
    private static func icon(of bundle: String) -> NSImage {
        let workspace = NSWorkspace.shared
        let own = bundle == Bundle.main.bundleIdentifier ? NSApp.applicationIconImage?.copy() as? NSImage : nil
        let image = own ?? workspace.urlForApplication(withBundleIdentifier: bundle).map { workspace.icon(forFile: $0.fileSystemPath) }
            ?? workspace.icon(for: .application)
        image.size = Token.appIconSize
        return image
    }
}
