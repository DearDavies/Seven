import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SelectionBubbleSettingsSection: View {
    @ObservedObject var preferences: SelectionBubblePreferences

    var body: some View {
        SettingsGroup(L10n.text("selectionBubble.group")) {
            SettingsToggleRow(
                L10n.text("selectionBubble.enable"),
                isOn: $preferences.isEnabled,
                explanation: L10n.text("selectionBubble.enableDescription")
            )
            .onChange(of: preferences.isEnabled) { _, enabled in
                if enabled && !SelectionReader.isAccessibilityTrusted {
                    AppAlert.confirmPermission(.accessibility, present: { AppAlert.runModal($0) }, authorize: nil)
                }
            }
            SettingsPickerRow(
                L10n.text("selectionBubble.triggerMode"),
                selection: $preferences.triggerMode
            ) {
                ForEach(SelectionBubbleTriggerMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            SettingsToggleRow(
                L10n.text("selectionBubble.clipboardFallback"),
                isOn: $preferences.allowsClipboardFallback,
                explanation: L10n.text("selectionBubble.clipboardFallbackDescription")
            )
            SelectionBubbleExcludedAppsRow(preferences: preferences)
        }
    }
}

@MainActor
private struct SelectionBubbleExcludedAppsRow: View {
    @ObservedObject var preferences: SelectionBubblePreferences
    @State private var choosingApps = false

    var body: some View {
        let selected = SelectionBubbleAppEntry.selected(preferences.excludedBundleIDs)
        let title = L10n.text("capture.deliver.chooseApps")
        let names = selected.map(\.name).joined(separator: "\n")
        return LabeledContent {
            Button {
                choosingApps = true
            } label: {
                if selected.isEmpty {
                    Text(title)
                } else {
                    HStack(spacing: Design.Space.s) {
                        HStack(spacing: Design.Space.xs) {
                            ForEach(selected.prefix(3)) { app in
                                Image(nsImage: app.icon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: Design.Icon.brand, height: Design.Icon.brand)
                            }
                        }
                        Image(systemName: "ellipsis")
                            .imageScale(.small)
                    }
                }
            }
            .buttonStyle(.bordered)
            .settingsSmartTarget("AXButton")
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(names))
            .help(names.isEmpty ? title : names)
        } label: {
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                Text(L10n.text("selectionBubble.excludedApps"))
                    .font(Design.Settings.rowFont)
                SettingsNote(text: L10n.text("selectionBubble.excludedAppsDescription"), multiline: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $choosingApps) {
            SelectionBubbleExcludedAppsPicker(preferences: preferences)
        }
    }
}

@MainActor
private struct SelectionBubbleExcludedAppsPicker: View {
    private static let checkboxScrollerClearance: CGFloat = 3

    @ObservedObject var preferences: SelectionBubblePreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var applications: [SelectionBubbleAppEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                Text(L10n.text("selectionBubble.excludedApps"))
                    .font(.headline)
                SettingsNote(text: L10n.text("selectionBubble.excludedAppsPickerExplanation"), multiline: true)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(applications.enumerated()), id: \.element.id) { index, app in
                        applicationRow(app, shaded: !index.isMultiple(of: 2))
                    }
                }
            }
            .frame(height: ScreenshotDeliveryPickerLayout.viewportHeight(rowCount: applications.count))
            .clipShape(RoundedRectangle(cornerRadius: Design.Space.s))

            HStack {
                Button(L10n.text("capture.deliver.addApps"), action: chooseInstalledApps)
                Spacer()
                Button { dismiss() } label: {
                    let label = Text(L10n.text("capture.deliver.done"))
                    if theme.usesNativeAccent { label }
                    else { label.foregroundStyle(theme.swiftUI.onAccent) }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.usesNativeAccent ? nil : theme.swiftUI.accentFill)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Design.Space.l)
        .frame(width: Design.PermissionGuide.width)
        .onAppear(perform: loadApplications)
    }

    private func applicationRow(_ app: SelectionBubbleAppEntry, shaded: Bool) -> some View {
        HStack(spacing: Design.Space.m) {
            Label {
                Text(app.name)
                    .lineLimit(1)
            } icon: {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: Design.Icon.brand, height: Design.Icon.brand)
            }
            .accessibilityHidden(true)
            Spacer(minLength: Design.Space.s)
            Toggle(app.name, isOn: Binding(
                get: { preferences.excludedBundleIDs.contains(app.id) },
                set: { preferences.setExcluded($0, bundleID: app.id) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .tint(theme.usesNativeAccent ? nil : theme.swiftUI.switchFill)
            .padding(.trailing, Self.checkboxScrollerClearance)
        }
        .padding(.horizontal, Design.Space.s)
        .frame(height: ScreenshotDeliveryPickerLayout.rowHeight)
        .background(shaded ? theme.swiftUI.ink.opacity(0.04) : Color.clear)
        .help(app.name)
    }

    private func loadApplications() {
        let workspace = NSWorkspace.shared
        let selected = SelectionBubbleAppEntry.selected(preferences.excludedBundleIDs)
        var choices = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        for app in workspace.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { continue }
            choices[id] = SelectionBubbleAppEntry(
                id: id,
                name: app.localizedName ?? id,
                icon: app.icon ?? workspace.icon(for: .application)
            )
        }
        applications = SelectionBubbleAppEntry.sorted(Array(choices.values))
    }

    private func chooseInstalledApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.treatsFilePackagesAsDirectories = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.prompt = L10n.text("capture.deliver.addApps")
        let complete: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            let picked = panel.urls.compactMap(SelectionBubbleAppEntry.at(_:))
            preferences.exclude(picked.map(\.id))
            loadApplications()
        }
        if let owner = NSApp.keyWindow {
            panel.beginSheetModal(for: owner, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }
}

@MainActor
private struct SelectionBubbleAppEntry: Identifiable {
    let id: String
    let name: String
    let icon: NSImage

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

    static func at(_ url: URL) -> Self? {
        guard let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier,
              id != Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
              bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return Self(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }
}
