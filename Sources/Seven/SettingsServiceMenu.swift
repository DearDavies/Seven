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

/// Reuses the grouped Form native menu environment from translation settings while letting the service detail view handle outer alignment.
struct SettingsServiceMenu<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let items: [SettingsServiceMenuItem<Value>]
    var placeholder = ""
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    init(title: String, selection: Binding<Value>, options: [(Value, String)]) {
        self.title = title; self._selection = selection
        self.items = options.map { .option($0.0, $0.1) }
    }
    init(title: String, selection: Binding<Value>, items: [SettingsServiceMenuItem<Value>], placeholder: String = "") {
        self.title = title; self._selection = selection; self.items = items; self.placeholder = placeholder
    }

    var body: some View {
        SettingsMenuFormHost { width in
            Form {
                SettingsServiceMenuControl(title: title, selection: selection, items: items, placeholder: placeholder, isEnabled: isEnabled) {
                    if selection != $0 { selection = $0 }
                }
                .frame(width: width)
                .fixedSize()
            }.settingsForm().groupBoxStyle(SettingsMenuFormGroupStyle()).scrollDisabled(true).scrollIndicators(.hidden).fixedSize()
                .environment(\.theme, theme)
                .environment(\.isEnabled, isEnabled).environment(\.colorScheme, colorScheme)
        }
    }
}

/// Exposes only the native button's layout bounds so the local Form's card chrome and margins do not consume space in the service row.
private struct SettingsMenuFormHost<Content: View>: NSViewRepresentable {
    let content: (CGFloat?) -> Content
    func makeNSView(context: Context) -> SettingsMenuFormViewport<Content> {
        SettingsMenuFormViewport(content: content)
    }
    func updateNSView(_ view: SettingsMenuFormViewport<Content>, context: Context) {
        view.updateContent(content)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SettingsMenuFormViewport<Content>, context: Context) -> CGSize? {
        let naturalSize = nsView.intrinsicContentSize
        return CGSize(width: min(naturalSize.width, proposal.width ?? naturalSize.width), height: naturalSize.height)
    }
}

private final class SettingsMenuFormViewport<Content: View>: NSView {
    private let host: NSHostingView<Content>
    private var content: (CGFloat?) -> Content
    private var menuSize = NSSize.zero
    private var widthLimit: CGFloat?
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { menuSize }

    init(content: @escaping (CGFloat?) -> Content) {
        self.content = content
        host = NSHostingView(rootView: content(nil))
        super.init(frame: .zero)
        host.sizingOptions = []
        identifier = NSUserInterfaceItemIdentifier("settingsMenuFormViewport")
        wantsLayer = true
        // Native Form hover can paint a rectangular fill beyond the popup's rounded bezel.
        layer?.cornerRadius = Design.Radius.control
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        addSubview(host)
        measureMenu()
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0, bounds.contains(convert(point, from: superview)) else { return nil }
        return Self.menu(in: host)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let limit = bounds.width > 0 && bounds.width < menuSize.width ? bounds.width : nil
        if limit != widthLimit {
            widthLimit = limit
            host.rootView = content(limit)
        }
        measureMenu()
    }

    func updateContent(_ content: @escaping (CGFloat?) -> Content) {
        self.content = content
        host.rootView = content(widthLimit)
        measureMenu()
        needsLayout = true
    }

    private func measureMenu() {
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let menu = Self.menu(in: host) else { return }
        setBoundsOrigin(menu.convert(menu.bounds, to: host).origin)
        let measured = menu.intrinsicContentSize
        if menuSize != measured {
            menuSize = measured
            invalidateIntrinsicContentSize()
        }
    }

    private static func menu(in view: NSView) -> NSPopUpButton? {
        if let menu = view as? NSPopUpButton { return menu }
        return view.subviews.lazy.compactMap { menu(in: $0) }.first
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

private struct SettingsMenuFormGroupStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.content }
}
