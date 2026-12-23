import AppKit
import SwiftUI

/// A sheet on the shelf that names a smart list and sets the conditions its entries meet, laid out as a grouped form like
/// the settings window's. Like the shelf, it takes the keyboard without making Seven the active app.
@MainActor
final class ScreenshotShelfSmartListEditor: NSPanel {
    typealias Token = Design.ScreenshotShelf.SmartList
    typealias Rule = ScreenshotShelfRule

    struct App: Equatable {
        let bundle: String
        let name: String
    }

    /// Nil when the user called it off.
    var onFinish: (_ result: (name: String, rule: Rule)?) -> Void = { _ in }

    private let draft: ScreenshotShelfSmartListDraft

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
        var apps = apps
        // An app chosen before keeps its place even when nothing from it is left on the shelf.
        for case .app(let bundle, let name) in rule?.conditions ?? [] where !apps.contains(where: { $0.bundle == bundle }) {
            apps.append(App(bundle: bundle, name: name))
        }
        draft = ScreenshotShelfSmartListDraft(name: name, rule: rule, apps: apps, taken: taken)
        super.init(contentRect: NSRect(origin: .zero, size: Token.size), styleMask: [.titled, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        let form = ScreenshotShelfSmartListForm(draft: draft, isNew: isNew,
                                                cancel: { [weak self] in self?.onFinish(nil) },
                                                finish: { [weak self] in self?.finish() })
        let host = ChromeHostingView(content: form)
        host.sizingOptions = []
        contentView = host
        setContentSize(Token.size)
    }

    /// What the sheet would save, once its name is free and every condition has what it needs.
    var result: (name: String, rule: Rule)? { draft.result }

    private func finish() {
        guard let result else { NSSound.beep(); return }
        onFinish(result)
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onFinish(nil) }
}

/// What the sheet holds while the user edits it.
@MainActor
final class ScreenshotShelfSmartListDraft: ObservableObject {
    typealias Rule = ScreenshotShelfRule

    /// What a condition looks at; changing it starts the condition over with a value of that kind.
    enum Field: Hashable, CaseIterable {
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

    func add() { rows.append(Row(condition: .kind(.text))) }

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
        }
    }
}

/// The sheet's form: the name and how conditions combine, one group per condition, and the buttons at the bottom.
private struct ScreenshotShelfSmartListForm: View {
    typealias Rule = ScreenshotShelfRule
    typealias Field = ScreenshotShelfSmartListDraft.Field

    @ObservedObject var draft: ScreenshotShelfSmartListDraft
    let isNew: Bool
    let cancel: () -> Void
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L10n.text("name"), text: $draft.name, prompt: Text(L10n.text("screenshotShelf.smart.namePlaceholder")))
                    Picker(L10n.text("screenshotShelf.smart.match"), selection: $draft.match) {
                        ForEach(Rule.Match.allCases, id: \.self) { Text(L10n.text("screenshotShelf.smart.match.\($0.rawValue)")).tag($0) }
                    }
                } header: {
                    Text(L10n.text(isNew ? "screenshotShelf.smart.newTitle" : "screenshotShelf.smart.editTitle"))
                        .font(Design.Settings.groupFont)
                } footer: {
                    if draft.isNameTaken { SettingsStatus(text: L10n.text("screenshotShelf.smart.nameTaken"), isError: true) }
                }
                ForEach(Array(draft.rows.enumerated()), id: \.element.id) { index, row in
                    Section { conditionRows(row, number: index + 1) }
                }
                Section {
                    Button(action: draft.add) {
                        Label(L10n.text("screenshotShelf.smart.addCondition"), systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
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
        .frame(width: ScreenshotShelfSmartListEditor.Token.size.width, height: ScreenshotShelfSmartListEditor.Token.size.height)
    }

    @ViewBuilder private func conditionRows(_ row: ScreenshotShelfSmartListDraft.Row, number: Int) -> some View {
        let title = L10n.format("screenshotShelf.smart.condition", Int64(number))
        LabeledContent {
            HStack(spacing: Design.Space.s) {
                Picker(title, selection: draft.field(of: row.id)) {
                    ForEach(draft.fields, id: \.self) { Text(L10n.text($0.key)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button { draft.remove(row.id) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .disabled(draft.rows.count < 2)
                    .help(L10n.text("screenshotShelf.smart.removeCondition"))
                    .accessibilityLabel(L10n.text("screenshotShelf.smart.removeCondition"))
            }
        } label: {
            Text(title).font(Design.Settings.rowFont)
        }
        valueRow(draft.condition(of: row.id))
    }

    @ViewBuilder private func valueRow(_ condition: Binding<Rule.Condition>) -> some View {
        switch condition.wrappedValue {
        case .kind(let kind):
            Picker(L10n.text("screenshotShelf.smart.field.kind"), selection: Binding { kind } set: { condition.wrappedValue = .kind($0) }) {
                ForEach(Rule.Kind.allCases, id: \.self) { Text(L10n.text("screenshotShelf.smart.kind.\($0.rawValue)")).tag($0) }
            }
        case .app(let bundle, _):
            Picker(L10n.text("screenshotShelf.smart.field.app"), selection: Binding { bundle } set: { chosen in
                if let app = draft.apps.first(where: { $0.bundle == chosen }) { condition.wrappedValue = .app(bundle: app.bundle, name: app.name) }
            }) {
                ForEach(draft.apps, id: \.bundle) { Text($0.name).tag($0.bundle) }
            }
        case .text(let text):
            TextField(L10n.text("screenshotShelf.smart.field.text"), text: Binding { text } set: { condition.wrappedValue = .text($0) },
                      prompt: Text(L10n.text("screenshotShelf.smart.textPlaceholder")))
        case .period(let period):
            Picker(L10n.text("screenshotShelf.smart.field.period"), selection: Binding { period } set: { condition.wrappedValue = .period($0) }) {
                ForEach(Rule.Period.allCases, id: \.self) { Text(L10n.text("screenshotShelf.smart.period.\($0.rawValue)")).tag($0) }
            }
        }
    }
}
