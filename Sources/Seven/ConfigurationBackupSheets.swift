import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct PendingConfigurationImport: Identifiable {
    let id = UUID()
    let prepared: PreparedConfigurationImport
}

struct SettingsConfigurationBackupSection: View {
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    let model: TranslationModel
    let refreshDrafts: () -> Void

    @State private var showingExportSheet = false
    @State private var pendingImport: PendingConfigurationImport?
    @State private var statusMessage: LocalizedMessage?
    @State private var statusIsError = false

    private var service: ConfigurationBackupService {
        ConfigurationBackupService(translationModel: model, ocrStore: .shared)
    }

    var body: some View {
        SettingsGroup(L10n.text("configBackup.sectionTitle")) {
            SettingsButtonRow(
                L10n.text("configBackup.rowTitle"),
                explanation: L10n.text("configBackup.rowDescription")
            ) {
                HStack(spacing: Design.Space.s) {
                    Button(L10n.text("configBackup.exportButton")) {
                        showingExportSheet = true
                    }
                    Button(L10n.text("configBackup.importButton")) {
                        chooseImportFile()
                    }
                }
            }
            if let statusMessage {
                SettingsStatus(text: statusMessage.text, isError: statusIsError)
            }
        }
        .sheet(isPresented: $showingExportSheet) {
            ConfigurationExportSheet { includeAPIKeys in
                exportConfiguration(includeAPIKeys: includeAPIKeys)
            }
        }
        .sheet(item: $pendingImport) { pending in
            ConfigurationImportPreviewSheet(preview: pending.prepared.preview) {
                applyPreparedImport(pending.prepared)
            }
        }
    }

    private func exportConfiguration(includeAPIKeys: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ConfigurationBackupService.defaultExportFilename()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try service.exportToFile(at: destination, includeAPIKeys: includeAPIKeys)
            statusMessage = .key("configBackup.exportSuccess")
            statusIsError = false
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch let error as LocalizableIssue {
            statusMessage = error.issue
            statusIsError = true
        } catch {
            statusMessage = .key("configBackup.error.writeFailed")
            statusIsError = true
        }
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        do {
            let prepared = try service.prepareImport(fromFile: sourceURL)
            statusMessage = nil
            statusIsError = false
            pendingImport = PendingConfigurationImport(prepared: prepared)
        } catch let error as LocalizableIssue {
            statusMessage = error.issue
            statusIsError = true
        } catch {
            statusMessage = .key("configBackup.error.readFailed")
            statusIsError = true
        }
    }

    private func applyPreparedImport(_ prepared: PreparedConfigurationImport) {
        do {
            try service.applyImport(prepared)
            refreshDrafts()
            statusMessage = .key("configBackup.importSuccess")
            statusIsError = false
            presentRestartPrompt()
        } catch let error as LocalizableIssue {
            refreshDrafts()
            statusMessage = error.issue
            statusIsError = true
        } catch {
            refreshDrafts()
            statusMessage = .key("configBackup.error.commitRolledBack")
            statusIsError = true
        }
    }

    private func presentRestartPrompt() {
        let alert = NSAlert()
        alert.messageText = L10n.text("configBackup.restartTitle")
        alert.informativeText = L10n.text("configBackup.restartMessage")
        alert.addButton(withTitle: L10n.text("configBackup.restartNow"))
        alert.addButton(withTitle: L10n.text("configBackup.restartLater")).keyEquivalent = "\u{1b}"
        if AppAlert.runModal(alert) == .alertFirstButtonReturn,
           !ConfigurationBackupRelauncher.relaunchCurrentApp() {
            statusMessage = .key("configBackup.error.relaunch")
            statusIsError = true
        }
    }

    fileprivate static func formattedTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

private struct ConfigurationGroupedSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    let confirmTitle: String
    let onConfirm: () -> Void
    let content: Content

    init(
        confirmTitle: String,
        onConfirm: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.confirmTitle = confirmTitle
        self.onConfirm = onConfirm
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form { content }
                .settingsForm()
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)

            ThemedDivider()

            HStack(spacing: Design.Space.s) {
                Spacer()
                Button(L10n.text("cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    dismiss()
                    DispatchQueue.main.async {
                        onConfirm()
                    }
                } label: {
                    let label = Text(confirmTitle)
                    if theme.usesNativeAccent { label }
                    else { label.foregroundStyle(theme.swiftUI.onAccent) }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.usesNativeAccent ? nil : theme.swiftUI.accentFill)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, Design.Layout.pageInset)
            .padding(.vertical, Design.Space.m)
        }
        .frame(width: Design.Settings.configurationSheetWidth)
    }
}

private struct ConfigurationExportSheet: View {
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    @Environment(\.theme) private var theme
    let onConfirm: (Bool) -> Void

    @State private var includeAPIKeys = false

    var body: some View {
        ConfigurationGroupedSheet(
            confirmTitle: L10n.text("configBackup.exportButton"),
            onConfirm: { onConfirm(includeAPIKeys) }
        ) {
            Section {
                VStack(alignment: .leading, spacing: Design.Space.xs) {
                    Toggle(isOn: $includeAPIKeys) {
                        Text(L10n.text("configBackup.includeAPIKeys"))
                            .font(Design.Settings.rowFont)
                    }
                    .toggleStyle(.switch)
                    .tint(theme.usesNativeAccent ? nil : theme.swiftUI.switchFill)
                    .controlSize(.mini)
                    Text(L10n.text(includeAPIKeys ? "configBackup.includeAPIKeysOnWarning" : "configBackup.includeAPIKeysOffNote"))
                        .font(Design.Text.note.font)
                        .foregroundStyle(includeAPIKeys ? ThemeStyle.warning : ThemeStyle.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct ConfigurationImportPreviewSheet: View {
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    let preview: ConfigurationImportPreview
    let onConfirm: () -> Void

    var body: some View {
        ConfigurationGroupedSheet(
            confirmTitle: L10n.text("configBackup.importButton"),
            onConfirm: onConfirm
        ) {
            Section {
                SettingsValueRow(
                    title: L10n.text("configBackup.previewVersion"),
                    value: preview.appVersion
                )
                SettingsValueRow(
                    title: L10n.text("configBackup.previewExportedAt"),
                    value: SettingsConfigurationBackupSection.formattedTimestamp(preview.exportedAt)
                )
                SettingsValueRow(
                    title: L10n.text("configBackup.previewAPIKeys"),
                    value: L10n.text(
                        preview.includesAPIKeys
                            ? "configBackup.previewAPIKeysIncludedSimple"
                            : "configBackup.previewAPIKeysExcludedSimple"
                    )
                )
                if preview.totalSkippedItems > 0 {
                    LabeledContent {
                        Text(L10n.format("configBackup.previewSkippedCount", Int64(preview.totalSkippedItems)))
                            .foregroundStyle(ThemeStyle.warning)
                    } label: {
                        Text(L10n.text("configBackup.previewSkipped"))
                            .font(Design.Settings.rowFont)
                    }
                }
                if preview.downgradedSaveLocations > 0 {
                    LabeledContent {
                        Text(L10n.text("askEveryTime"))
                            .foregroundStyle(ThemeStyle.warning)
                    } label: {
                        Text(L10n.text("saveLocation"))
                            .font(Design.Settings.rowFont)
                    }
                }
            } footer: {
                Text(L10n.text("configBackup.previewNote"))
                    .font(Design.Text.note.font)
                    .foregroundStyle(ThemeStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

@MainActor
enum ConfigurationBackupRelauncher {
    /// Launches a fresh instance only after the current process exits so global hotkeys release cleanly before re-registering.
    static func relaunchCurrentApp(
        bundleURL: URL = Bundle.main.bundleURL,
        start: (Process) throws -> Void = { try $0.run() },
        terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
    ) -> Bool {
        guard bundleURL.pathExtension == "app" else { return false }
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        // Cover both termination grace periods, including a slow in-progress save.
        let wait = ScreenshotTerminationCoordinator.gracePeriod + ScreenshotTerminationCoordinator.savingGracePeriod
        let attempts = (wait.components.seconds + 5) * 10
        helper.arguments = [
            "-c",
            """
            i=0
            while kill -0 "$1" 2>/dev/null; do
                [ "$i" -lt "$3" ] || exit 1
                /bin/sleep 0.1
                i=$((i+1))
            done
            exec /usr/bin/open "$2"
            """,
            "_", String(getpid()), bundleURL.fileSystemPath, String(attempts)
        ]
        do { try start(helper) }
        catch { return false }
        terminate()
        return true
    }
}
