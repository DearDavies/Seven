import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ScreenshotDeliverySuggestions {
    private static let hiddenByDefault: Set<String> = [
        "com.apple.ActivityMonitor",
        "com.apple.AppStore",
        "com.apple.Console",
        "com.apple.Dictionary",
        "com.apple.DiskUtility",
        "com.apple.Preview",
        "com.apple.SystemProfiler",
        "com.apple.audio.AudioMIDISetup",
        "com.apple.calculator",
        "com.apple.clock",
        "com.apple.finder",
        "com.apple.iCal",
        "com.apple.stocks",
        "com.apple.systempreferences",
        "com.apple.weather",
    ]

    static func includes(_ bundleID: String, allowed: Set<String>) -> Bool {
        allowed.contains(bundleID) || !hiddenByDefault.contains(bundleID)
    }
}

enum ScreenshotDeliveryPickerLayout {
    static let rowHeight = Design.Settings.secondaryRowHeight
    static let maximumVisibleRows = 8

    static func viewportHeight(rowCount: Int) -> CGFloat {
        rowHeight * CGFloat(max(1, min(rowCount, maximumVisibleRows)))
    }
}

@MainActor
struct ScreenshotDeliverySettingsRow: View {
    let preferences: ScreenshotDeliveryPreferences
    @State private var choosingApps = false

    var body: some View {
        let selected = ScreenshotDeliveryApplication.selected(preferences.allowedBundleIDs)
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
                                    .frame(width: 20, height: 20)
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
                Text(L10n.text("capture.deliver.setting"))
                    .font(Design.Settings.rowFont)
                SettingsNote(text: L10n.text("capture.deliver.windowRequirement"), multiline: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $choosingApps) {
            ScreenshotDeliveryApplicationPicker(preferences: preferences)
        }
    }
}

@MainActor
private struct ScreenshotDeliveryApplicationPicker: View {
    private static let checkboxScrollerClearance: CGFloat = 3

    let preferences: ScreenshotDeliveryPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var applications: [ScreenshotDeliveryApplication] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            VStack(alignment: .leading, spacing: Design.Space.xs) {
                Text(L10n.text("capture.deliver.setting"))
                    .font(.headline)
                SettingsNote(text: L10n.text("capture.deliver.pickerExplanation"), multiline: true)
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
        .frame(width: 420)
        .onAppear(perform: loadApplications)
    }

    private func applicationRow(_ app: ScreenshotDeliveryApplication, shaded: Bool) -> some View {
        HStack(spacing: Design.Space.m) {
            Label {
                Text(app.name)
                    .lineLimit(1)
            } icon: {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: 20, height: 20)
            }
            .accessibilityHidden(true)
            Spacer(minLength: Design.Space.s)
            Toggle(app.name, isOn: Binding(
                get: { preferences.allowedBundleIDs.contains(app.id) },
                set: { preferences.setAllowed($0, bundleID: app.id) }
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
        let selected = ScreenshotDeliveryApplication.selected(preferences.allowedBundleIDs)
        var choices = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        for app in workspace.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  ScreenshotDeliverySuggestions.includes(id, allowed: preferences.allowedBundleIDs) else { continue }
            choices[id] = ScreenshotDeliveryApplication(id: id, name: app.localizedName ?? id,
                                      icon: app.icon ?? workspace.icon(for: .application))
        }
        applications = ScreenshotDeliveryApplication.sorted(Array(choices.values))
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
            let picked = panel.urls.compactMap(ScreenshotDeliveryApplication.at(_:))
            preferences.allow(picked.map(\.id))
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
private struct ScreenshotDeliveryApplication: Identifiable {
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
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
              bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return Self(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }
}
