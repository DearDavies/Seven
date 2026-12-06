import AppKit
import SwiftUI

indirect enum SettingsServiceMenuItem<Value: Hashable> {
    case option(Value, String)
    case separator
    case action(String, enabled: Bool, () -> Void)
    case submenu(String, [SettingsServiceMenuItem<Value>])
}

/// Keeps model and other service pickers on the same trailing-aligned settings row.
struct SettingsServiceMenuRow<Menu: View>: View {
    let title: String
    @ViewBuilder var menu: Menu

    var body: some View {
        HStack(spacing: Design.Space.m) {
            Text(title).font(Design.Settings.rowFont).layoutPriority(1)
            Spacer(minLength: Design.Space.s)
            menu.settingsSmartTarget("AXPopUpButton")
        }
    }
}

/// Native popup menu control for service and history settings, sized to its content while clamping to available row width.
struct SettingsServiceMenu<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let items: [SettingsServiceMenuItem<Value>]
    var placeholder = ""
    @Environment(\.isEnabled) private var isEnabled

    init(title: String, selection: Binding<Value>, options: [(Value, String)]) {
        self.title = title; self._selection = selection
        self.items = options.map { .option($0.0, $0.1) }
    }
    init(title: String, selection: Binding<Value>, items: [SettingsServiceMenuItem<Value>], placeholder: String = "") {
        self.title = title; self._selection = selection; self.items = items; self.placeholder = placeholder
    }

    var body: some View {
        SettingsServiceMenuControl(
            title: title,
            selection: selection,
            items: items,
            placeholder: placeholder,
            isEnabled: isEnabled
        ) {
            if selection != $0 { selection = $0 }
        }
    }
}

private struct SettingsServiceMenuControl<Value: Hashable>: NSViewRepresentable {
    @Environment(\.theme) private var theme
    let title: String
    let selection: Value
    let items: [SettingsServiceMenuItem<Value>]
    let placeholder: String
    let isEnabled: Bool
    let onSelect: (Value) -> Void
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let naturalSize = nsView.intrinsicContentSize
        guard naturalSize.width > 0, naturalSize.height > 0 else { return nil }
        return CGSize(width: min(naturalSize.width, proposal.width ?? naturalSize.width), height: naturalSize.height)
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton()
        button.controlSize = .regular
        button.font = Design.Text.settingsRow.nsFont
        button.isBordered = true
        (button.cell as? NSPopUpButtonCell)?.usesItemFromMenu = false
        (button.cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false
        button.cell?.usesSingleLineMode = true
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.target = context.coordinator
        button.action = #selector(Coordinator.chooseFromButton(_:))
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = isEnabled
        button.setAccessibilityLabel(title)
        var selectedItem: NSMenuItem?
        func makeMenu(_ entries: [SettingsServiceMenuItem<Value>], path: [String] = []) -> NSMenu {
          let menu = NSMenu()
          menu.autoenablesItems = false
          for entry in entries {
            switch entry {
            case .separator: menu.addItem(.separator())
            case .option(let value, let label):
                let item = NSMenuItem(title: label, action: #selector(Coordinator.choose(_:)), keyEquivalent: "")
                item.target = context.coordinator
                item.representedObject = SettingsServiceMenuValue(value)
                item.state = value == selection ? .on : .off
                item.isEnabled = isEnabled
                if value == selection { selectedItem = item }
                menu.addItem(item)
            case .action(let label, let enabled, _):
                let item = NSMenuItem(title: label, action: #selector(Coordinator.runAction(_:)), keyEquivalent: "")
                item.target = context.coordinator
                item.representedObject = SettingsServiceMenuAction(path: path + [label])
                item.isEnabled = isEnabled && enabled
                menu.addItem(item)
            case .submenu(let label, let children):
                let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                item.submenu = makeMenu(children, path: path + [label])
                item.isEnabled = isEnabled
                menu.addItem(item)
            }
          }
          return menu
        }
        let menu = makeMenu(items)
        button.menu = menu
        if let selectedItem { button.select(selectedItem) } else { button.selectItem(at: -1) }
        let selectedTitle = selectedItem?.title ?? placeholder
        button.applyThemeToMenuTitle(theme, title: selectedTitle)
        button.toolTip = selectedTitle
        button.setAccessibilityValue(selectedTitle)
    }
    final class Coordinator: NSObject {
        var parent: SettingsServiceMenuControl
        init(_ parent: SettingsServiceMenuControl) { self.parent = parent }
        @objc func choose(_ item: NSMenuItem) {
            guard parent.isEnabled, let value = item.representedObject as? SettingsServiceMenuValue<Value>,
                  parent.items.contains(where: {
                      if case .option(let candidate, _) = $0 { return candidate == value.value }; return false
                  }) else { return }
            parent.onSelect(value.value)
        }
        @objc func runAction(_ item: NSMenuItem) {
            guard parent.isEnabled, item.isEnabled,
                  let route = item.representedObject as? SettingsServiceMenuAction else { return }
            // An already-open menu may still hold a pre-refresh item; invoke the current closure according to the current enabled state.
            func run(_ entries: [SettingsServiceMenuItem<Value>], path: ArraySlice<String>) {
                guard let head = path.first else { return }
                for entry in entries {
                    switch entry {
                    case .action(let label, let enabled, let action) where path.count == 1 && label == head:
                        if enabled { action() }
                        return
                    case .submenu(let label, let children) where label == head:
                        run(children, path: path.dropFirst())
                        return
                    default: break
                    }
                }
            }
            run(parent.items, path: route.path[...])
        }
        @objc func chooseFromButton(_ button: NSPopUpButton) {
            if let item = button.selectedItem { choose(item) }
        }
    }
}

private final class SettingsServiceMenuAction: NSObject {
    let path: [String]
    init(path: [String]) { self.path = path }
}

private final class SettingsServiceMenuValue<Value>: NSObject {
    let value: Value
    init(_ value: Value) { self.value = value }
}
