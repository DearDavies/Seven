import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The caller owns membership and decides which running apps to suggest.
@MainActor
struct SettingsApplicationList: View {
    static let maximumVisibleRows = 8

    let bundleIDs: Set<String>
    let title: String
    let explanation: String
    let emptyMessage: String
    var suggests: (String) -> Bool = { _ in true }
    let add: ([String]) -> Void
    let remove: (String) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var selection: String?

    var body: some View {
        let selected = SettingsApplicationEntry.selected(bundleIDs)
        return SettingsCompactList(
            explanation: explanation,
            accessibilityTitle: title,
            items: selected.map { SettingsSecondaryItem(id: $0.id, title: $0.name, image: $0.icon) },
            selection: $selection, layout: .applications,
            removeTitle: L10n.text("capture.deliver.remove"),
            remove: remove,
            emptyMessage: emptyMessage,
            maximumRows: Self.maximumVisibleRows
        ) {
            SettingsApplicationAddButton(
                suggests: { !bundleIDs.contains($0) && suggests($0) },
                add: insert, chooseInstalledApps: chooseInstalledApps
            )
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { selection = nil }
        }
        .onChange(of: bundleIDs) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    private func insert(_ ids: [String]) {
        guard isEnabled, let first = ids.first else { return }
        add(ids)
        selection = first
    }

    private func chooseInstalledApps() {
        SettingsApplicationEntry.chooseApps(multiple: true, prompt: L10n.text("capture.deliver.addApps")) { urls in
            insert(urls.compactMap(SettingsApplicationEntry.at(_:)).map(\.id))
        }
    }
}

/// Resolve running candidates when the menu opens, without keeping a second application list.
@MainActor
private struct SettingsApplicationAddButton: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let suggests: (String) -> Bool
    let add: ([String]) -> Void
    let chooseInstalledApps: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSButton {
        let button = SettingsCompactActionButton(symbol: "plus", label: L10n.text("capture.deliver.addApps"))
        button.target = context.coordinator
        button.action = #selector(Coordinator.open(_:))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = isEnabled
        button.setAccessibilityLabel(L10n.text("capture.deliver.addApps"))
    }

    @MainActor final class Coordinator: NSObject {
        var parent: SettingsApplicationAddButton
        init(_ parent: SettingsApplicationAddButton) { self.parent = parent }

        @objc func open(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            let menu = NSMenu()
            let choices = SettingsApplicationEntry.running(matching: parent.suggests)
            if !choices.isEmpty {
                menu.addItem(.sectionHeader(title: L10n.text("capture.deliver.running")))
                for app in choices {
                    let item = menu.addItem(withTitle: app.name, action: #selector(choose(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = app.id
                    let icon = app.icon.copy() as? NSImage
                    icon?.size = NSSize(width: Design.Icon.action, height: Design.Icon.action)
                    item.image = icon
                }
                menu.addItem(.separator())
            }
            let other = menu.addItem(withTitle: L10n.text("capture.deliver.otherApps"), action: #selector(chooseOther), keyEquivalent: "")
            other.target = self
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
        }

        @objc private func choose(_ item: NSMenuItem) {
            if let id = item.representedObject as? String { parent.add([id]) }
        }

        @objc private func chooseOther() {
            parent.chooseInstalledApps()
        }
    }
}

@MainActor
struct SettingsApplicationEntry: Identifiable {
    let id: String
    let name: String
    let icon: NSImage

    static func running(matching suggests: (String) -> Bool) -> [Self] {
        let workspace = NSWorkspace.shared
        var choices: [String: Self] = [:]
        for app in workspace.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  suggests(id) else { continue }
            choices[id] = Self(id: id, name: app.localizedName ?? id, icon: app.icon ?? workspace.icon(for: .application))
        }
        return sorted(Array(choices.values))
    }

    static func selected(_ ids: Set<String>) -> [Self] {
        let workspace = NSWorkspace.shared
        return sorted(ids.map { id in
            workspace.urlForApplication(withBundleIdentifier: id).flatMap(at)
                ?? Self(id: id, name: id, icon: workspace.icon(for: .application))
        })
    }

    static func sorted(_ applications: [Self]) -> [Self] {
        applications.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Asks for apps in the Applications folder, in a sheet on the key window when there is one; `picked` is not called
    /// when the user cancels.
    static func chooseApps(multiple: Bool, prompt: String, picked: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.treatsFilePackagesAsDirectories = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = multiple
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.prompt = prompt
        let complete: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { picked(panel.urls) }
        }
        if let owner = NSApp.keyWindow {
            panel.beginSheetModal(for: owner, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    static func at(_ url: URL) -> Self? {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
              bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return Self(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }
}
