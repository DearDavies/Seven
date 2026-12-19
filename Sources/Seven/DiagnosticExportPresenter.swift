import AppKit
import Darwin

/// Exports the diagnostics ZIP to Downloads and reveals it, asking for a location only when Downloads cannot be written.
@MainActor
enum DiagnosticExportPresenter {
    private static var isExporting = false

    static func export(logFiles: [URL] = FileDiagnosticLogger.shared.exportFiles) {
        guard !isExporting else { return }
        isExporting = true
        let environment = DiagnosticEnvironment.current()
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? AppDataPaths.bundleIdentifier
        let baseName = DiagnosticArchive.baseName()
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        Task {
            defer { isExporting = false }
            let contents = await Task.detached(priority: .userInitiated) {
                let since = Date().addingTimeInterval(-Double(DiagnosticArchive.crashWindowDays) * 86_400)
                let crashes = CrashReportCollection.load(bundleIdentifier: bundleIdentifier, since: since)
                return DiagnosticArchive.contents(environment: environment, logFiles: logFiles, crashes: crashes)
            }.value
            if let downloads, let archive = try? await write(contents, baseName: baseName, into: downloads) {
                NSWorkspace.shared.activateFileViewerSelecting([archive])
                return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = baseName + ".zip"
            panel.allowedContentTypes = [.zip]
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            do {
                try await write(contents, baseName: chosen.deletingPathExtension().lastPathComponent, replacing: chosen)
                NSWorkspace.shared.activateFileViewerSelecting([chosen])
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.text("diagnostics.exportFailed")
                alert.informativeText = L10n.text("checkSavePermissionsAndFreeSpace")
                alert.addButton(withTitle: L10n.text("ok"))
                AppAlert.runModal(alert)
            }
        }
    }

    private static func write(_ contents: DiagnosticArchive.Contents, baseName: String, into directory: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try DiagnosticArchive.write(contents, named: baseName, into: directory)
        }.value
    }

    /// The save panel already confirmed replacing the chosen file, so the archive is built aside and swapped in only once complete.
    private static func write(_ contents: DiagnosticArchive.Contents, baseName: String, replacing destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let manager = FileManager.default
            let aside = manager.temporaryDirectory.appending(path: "SevenDiagnosticsExport-" + UUID().uuidString, directoryHint: .isDirectory)
            try manager.createDirectory(at: aside, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: aside) }
            let archive = try DiagnosticArchive.write(contents, named: baseName, into: aside)
            if manager.fileExists(atPath: destination.fileSystemPath) {
                _ = try manager.replaceItemAt(destination, withItemAt: archive)
            } else {
                try manager.moveItem(at: archive, to: destination)
            }
        }.value
    }
}

/// Offers the export once after the previous run of this app crashed. Only a crash report whose bundle identifier,
/// process identifier and launch time match the recorded previous launch counts, so crashes of development builds,
/// helper processes or older runs never prompt; those reports remain available to a manual export.
enum CrashPrompt {
    static let previousLaunchKey = "diagnostics.previousLaunch.v1"
    /// Seconds between the recorded launch and the report's process launch time that still identify the same process.
    static let launchTolerance: TimeInterval = 5

    struct Launch: Equatable {
        var pid: Int
        var launched: Date
    }

    /// Stores this launch and returns the one recorded before it.
    static func exchange(_ current: Launch?, defaults: UserDefaults) -> Launch? {
        let stored = defaults.dictionary(forKey: previousLaunchKey)
        let previous: Launch? = {
            guard let pid = stored?["pid"] as? Int, let launched = stored?["launched"] as? Double else { return nil }
            return Launch(pid: pid, launched: Date(timeIntervalSince1970: launched))
        }()
        if let current {
            defaults.set(["pid": current.pid, "launched": current.launched.timeIntervalSince1970], forKey: previousLaunchKey)
        } else {
            defaults.removeObject(forKey: previousLaunchKey)
        }
        return previous
    }

    static func crash(of launch: Launch, in reports: [CrashReportSummary]) -> CrashReportSummary? {
        reports.first { report in
            guard report.isCrash, report.pid == launch.pid, let started = report.processLaunched else { return false }
            return abs(started.timeIntervalSince(launch.launched)) <= launchTolerance
        }
    }

    /// The kernel's start time for this process, the same clock the crash reporter records as the process launch time.
    static func currentLaunch() -> Launch? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Launch(pid: Int(getpid()), launched: Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000))
    }

    /// ReportCrash may still be writing the report when the app relaunches, so look a few times before giving up.
    static let searchDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(20)]

    static func findCrash(of launch: Launch, bundleIdentifier: String) async -> CrashReportSummary? {
        for delay in searchDelays {
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return nil }
            let reports = await Task.detached(priority: .utility) {
                CrashReportCollection.load(bundleIdentifier: bundleIdentifier, since: launch.launched.addingTimeInterval(-launchTolerance))
            }.value
            if let crash = crash(of: launch, in: reports.reports) { return crash }
        }
        return nil
    }

    @MainActor static func present(export: () -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.text("crashPrompt.title")
        alert.informativeText = L10n.text("crashPrompt.message")
        alert.addButton(withTitle: L10n.text("export"))
        alert.addButton(withTitle: L10n.text("crashPrompt.dismiss"))
        if AppAlert.runModal(alert) == .alertFirstButtonReturn { export() }
    }
}

/// Older versions sent crash reports through a third-party service. Its switch defaults to on when the preference is missing,
/// so the off value stays stored to keep a downgraded copy from uploading again; the queued reports and session records are removed.
enum LegacyCrashReportingCleanup {
    static let enabledKey = "diagnostics.crashReportingEnabled.v1"
    static let removedKeys = ["diagnostics.crashConsentGeneration.v1", "diagnostics.retiredCrashGenerations.v1"]

    static func run(defaults: UserDefaults, dataDirectory: URL) {
        if defaults.object(forKey: enabledKey) as? Bool != false { defaults.set(false, forKey: enabledKey) }
        removedKeys.forEach(defaults.removeObject(forKey:))
        // removeItem deletes a symbolic link itself and never follows it.
        try? FileManager.default.removeItem(at: dataDirectory.appending(path: "SentryCache", directoryHint: .isDirectory))
    }
}
