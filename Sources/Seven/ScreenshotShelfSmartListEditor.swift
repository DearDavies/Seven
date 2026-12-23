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
    }

    /// Nil when the user called it off.
    var onFinish: (_ result: (name: String, rule: Rule)?) -> Void = { _ in }

    private let draft: ScreenshotShelfSmartListDraft
    private var isFinished = false

    /// The one open, kept alive while it is.
    private static var current: ScreenshotShelfSmartListEditor?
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
            guard let editor else { return }
            current = nil
            editor.close()
            var saved: UUID?
            if let result {
                if let id {
                    saved = store.updateSmartGroup(id, name: result.name, rule: result.rule) ? id : nil
                } else {
                    saved = store.addGroup(named: result.name, rule: result.rule)?.id
                }
                if saved == nil { NSSound.beep() }
            } else if let previous, previous != NSRunningApplication.current {
                previous.activate()
            }
            finished(saved)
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
        draft = ScreenshotShelfSmartListDraft(name: name, rule: rule, apps: apps, taken: taken)
        super.init(contentRect: NSRect(origin: .zero, size: Token.size), styleMask: [.titled, .closable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = L10n.text(isNew ? "screenshotShelf.smart.newTitle" : "screenshotShelf.smart.editTitle")
        delegate = self
        let form = ScreenshotShelfSmartListForm(draft: draft, isNew: isNew,
                                                cancel: { [weak self] in self?.end(nil) },
                                                finish: { [weak self] in self?.finish() })
        let host = ChromeHostingView(content: form)
        host.sizingOptions = []
        contentView = host
        setContentSize(Token.size)
    }

    /// What the window would save, once its name is free and every condition has what it needs.
    var result: (name: String, rule: Rule)? { draft.result }

    private func finish() {
        guard let result else { NSSound.beep(); return }
        end(result)
    }

    private func end(_ result: (name: String, rule: Rule)?) {
        guard !isFinished else { return }
        isFinished = true
        onFinish(result)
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
    let apps: [ScreenshotShelfSmartListEditor.App]
    private let taken: Set<String>

    init(name: String, rule: Rule?, apps: [ScreenshotShelfSmartListEditor.App], taken: Set<String>) {
        self.name = name
        self.apps = apps
        self.taken = taken
        match = rule?.match ?? .all
        let conditions = rule?.conditions.isEmpty == false ? rule?.conditions ?? [] : [.kind(.text)]
        rows = conditions.map { Row(condition: $0) }
    }

    /// Nothing on the shelf came from an app yet, so there is none to choose.
    var fields: [Field] { Field.allCases.filter { $0 != .app || !apps.isEmpty } }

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
        case .app: apps.first.map { .app(bundle: $0.bundle, name: $0.name) }
        case .text: .text("")
        case .period: .period(.today)
        case .fileExtension: .fileExtension("")
        }
    }
}

/// The window's layout: the name, a card of conditions headed by how they combine, and the buttons at the bottom.
private struct ScreenshotShelfSmartListForm: View {
    typealias Rule = ScreenshotShelfRule
    typealias Token = ScreenshotShelfSmartListEditor.Token

    @ObservedObject var draft: ScreenshotShelfSmartListDraft
    let isNew: Bool
    let cancel: () -> Void
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L10n.text("name"), text: $draft.name, prompt: Text(L10n.text("screenshotShelf.smart.namePlaceholder")))
                } footer: {
                    if draft.isNameTaken { SettingsStatus(text: L10n.text("screenshotShelf.smart.nameTaken"), isError: true) }
                }
                Section {
                    matchRow
                    ForEach(draft.rows) { conditionRow($0) }
                }
            }
            .settingsForm()
            Divider()
            HStack(spacing: Design.Space.s) {
                Spacer()
                Button(L10n.text("cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L10n.text(isNew ? "screenshotShelf.smart.create" : "screenshotShelf.smart.done"), action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.result == nil)
            }
            .padding(Design.Layout.pageInset)
        }
        .frame(width: Token.size.width, height: Token.size.height)
    }

    /// "Include items matching [all] of the following conditions", the picker standing in the sentence.
    private var matchRow: some View {
        HStack(spacing: Design.Space.s) {
            Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.tint)
            Text(L10n.text("screenshotShelf.smart.match.prefix"))
            Picker(L10n.text("screenshotShelf.smart.match.prefix"), selection: $draft.match) {
                ForEach(Rule.Match.allCases, id: \.self) { Text(L10n.text("screenshotShelf.smart.match.\($0.rawValue)")).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Text(L10n.text("screenshotShelf.smart.match.suffix"))
            Spacer(minLength: 0)
        }
        .font(Design.Settings.rowFont)
    }

    private func conditionRow(_ row: ScreenshotShelfSmartListDraft.Row) -> some View {
        HStack(spacing: Design.Space.s) {
            Picker(L10n.text("screenshotShelf.smart.field"), selection: draft.field(of: row.id)) {
                ForEach(draft.fields, id: \.self) { Text(L10n.text($0.key)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            value(draft.condition(of: row.id))
            Spacer(minLength: 0)
            Button { draft.remove(row.id) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                .disabled(draft.rows.count < 2)
                .help(L10n.text("screenshotShelf.smart.removeCondition"))
                .accessibilityLabel(L10n.text("screenshotShelf.smart.removeCondition"))
            Button { draft.add(after: row.id) } label: { Image(systemName: "plus.circle.fill").foregroundStyle(.tint) }
                .help(L10n.text("screenshotShelf.smart.addCondition"))
                .accessibilityLabel(L10n.text("screenshotShelf.smart.addCondition"))
        }
        .buttonStyle(.borderless)
        .imageScale(.large)
    }

    @ViewBuilder private func value(_ condition: Binding<Rule.Condition>) -> some View {
        switch condition.wrappedValue {
        case .kind(let kind):
            Picker(L10n.text("screenshotShelf.smart.field.kind"), selection: Binding { kind } set: { condition.wrappedValue = .kind($0) }) {
                ForEach(Rule.Kind.allCases, id: \.self) { Text(L10n.text("screenshotShelf.smart.kind.\($0.rawValue)")).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        case .app(let bundle, _):
            Picker(L10n.text("screenshotShelf.smart.field.app"), selection: Binding { bundle } set: { chosen in
                if let app = draft.apps.first(where: { $0.bundle == chosen }) { condition.wrappedValue = .app(bundle: app.bundle, name: app.name) }
            }) {
                ForEach(draft.apps, id: \.bundle) { app in
                    Label { Text(app.name) } icon: { Image(nsImage: Self.icon(of: app.bundle)) }.tag(app.bundle)
                }
            }
            .labelsHidden()
            .fixedSize()
        case .text(let text):
            TextField(L10n.text("screenshotShelf.smart.field.text"), text: Binding { text } set: { condition.wrappedValue = .text($0) },
                      prompt: Text(L10n.text("screenshotShelf.smart.textPlaceholder")))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: Token.textFieldWidth)
        case .fileExtension(let text):
            TextField(L10n.text("screenshotShelf.smart.field.extension"), text: Binding { text } set: { condition.wrappedValue = .fileExtension($0) },
                      prompt: Text(L10n.text("screenshotShelf.smart.extensionPlaceholder")))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: Token.textFieldWidth)
        case .period(let period):
            Picker(L10n.text("screenshotShelf.smart.field.period"), selection: Binding { period } set: { condition.wrappedValue = .period($0) }) {
                ForEach(Rule.Period.allCases, id: \.self) { Text(L10n.text("screenshotShelf.smart.period.\($0.rawValue)")).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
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
