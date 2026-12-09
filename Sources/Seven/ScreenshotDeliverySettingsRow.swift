import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ScreenshotDeliverySettingsRow: View {
    let preferences: ScreenshotDeliveryPreferences
    @State private var choosingApps = false

    var body: some View {
        SettingsButtonRow(L10n.text("capture.deliver.setting"), explanation: L10n.text("capture.deliver.explanation")) {
            Button(L10n.text("choose")) { choosingApps = true }
                .accessibilityLabel(L10n.text("capture.deliver.setting"))
        }
        .sheet(isPresented: $choosingApps) {
            ScreenshotDeliveryApplicationPicker(preferences: preferences)
        }
    }
}

@MainActor
private struct ScreenshotDeliveryApplicationPicker: View {
    let preferences: ScreenshotDeliveryPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var applications: [Application] = []

    private struct Application: Identifiable {
        let id: String
        let name: String
        let icon: NSImage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.m) {
            Text(L10n.text("capture.deliver.setting"))
                .font(.headline)
            SettingsNote(text: L10n.text("capture.deliver.explanation"), multiline: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Design.Space.s) {
                    ForEach(applications) { app in
                        Toggle(isOn: Binding(
                            get: { preferences.allowedBundleIDs.contains(app.id) },
                            set: { preferences.setAllowed($0, bundleID: app.id) }
                        )) {
                            Label {
                                Text(app.name)
                            } icon: {
                                Image(nsImage: app.icon)
                                    .resizable()
                                    .frame(width: 20, height: 20)
                                    .accessibilityHidden(true)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, Design.Space.xs)
            }
            .frame(height: 220)
            HStack {
                Button(L10n.text("capture.deliver.addApps"), action: chooseInstalledApps)
                Spacer()
                Button(L10n.text("close")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Design.Space.l)
        .frame(width: 420)
        .onAppear(perform: loadApplications)
    }

    private func loadApplications() {
        let workspace = NSWorkspace.shared
        var choices: [String: Application] = [:]
        for id in preferences.allowedBundleIDs {
            let url = workspace.urlForApplication(withBundleIdentifier: id)
            choices[id] = url.flatMap { Self.application(at: $0) } ?? Application(
                id: id, name: id, icon: workspace.icon(for: .application)
            )
        }
        for app in workspace.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { continue }
            choices[id] = Application(id: id, name: app.localizedName ?? id,
                                      icon: app.icon ?? workspace.icon(for: .application))
        }
        applications = choices.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func application(at url: URL) -> Application? {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
              bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return Application(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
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
            let picked = panel.urls.compactMap(Self.application(at:))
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
