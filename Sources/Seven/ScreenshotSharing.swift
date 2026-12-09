import AppKit

/// Holds the export file and editor state until the separate AppKit sharing host exits.
@MainActor final class ScreenshotSharingSession {
    nonisolated private static let prefix = "Seven-Share-"
    nonisolated static let defaultRetentionSeconds: TimeInterval = 5 * 60
    let fileURL: URL
    private let directoryID = UUID()
    private let directory: URL
    private let retentionSeconds: TimeInterval
    private var retainedForReceiver = false
    private var hostInput: FileHandle?
    private var hostOutput: FileHandle?
    private var sourceCloseObserver: NSObjectProtocol?
    private weak var sourceWindow: NSWindow?
    private var presentationCancelled = false
    private var presented = false

    @MainActor private struct WindowState {
        weak var window: NSWindow?
        let level: NSWindow.Level
        init(_ window: NSWindow) { self.window = window; level = window.level }
    }
    private let sourceWindows: [WindowState]
    private var loweredWindows: [WindowState] = []
    private var serviceChosen: (() -> Void)?
    private let activityChanged: ((Bool) -> Void)?
    private var serviceStarted = false
    private var sharingActive = false
    private var keepAlive: ScreenshotSharingSession?
    private(set) var isFinished = false

    static func directory(id: UUID, in temporaryDirectory: URL) -> URL {
        temporaryDirectory.appending(path: Self.prefix + id.uuidString, directoryHint: .isDirectory)
    }

    init(image: NSImage, temporaryDirectory: URL = FileManager.default.temporaryDirectory, windows: [NSWindow] = [],
         retentionSeconds: TimeInterval = ScreenshotSharingSession.defaultRetentionSeconds,
         activityChanged: ((Bool) -> Void)? = nil, serviceChosen: (() -> Void)? = nil) throws {
        sourceWindows = windows.map(WindowState.init)
        self.retentionSeconds = retentionSeconds
        self.activityChanged = activityChanged
        self.serviceChosen = serviceChosen
        directory = Self.directory(id: directoryID, in: temporaryDirectory)
        fileURL = directory.appending(path: ScreenshotSaving.filename(format: .png))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try ScreenshotSaving.writePNG(image, to: fileURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.fileSystemPath)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        if !retainedForReceiver { try? FileManager.default.removeItem(at: directory) }
    }

    static func present(_ image: NSImage, from view: NSView, current: inout ScreenshotSharingSession?,
                        additionalWindows: [NSWindow] = [], activityChanged: ((Bool) -> Void)? = nil,
                        serviceChosen: (() -> Void)? = nil) {
        guard current == nil || current?.isFinished == true, let window = view.window else { return }
        do {
            guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
            var root = window
            while let parent = root.parent { root = parent }
            let session = try ScreenshotSharingSession(image: image, windows: [root] + additionalWindows,
                activityChanged: activityChanged, serviceChosen: serviceChosen)
            let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
            let process = Process()
            process.executableURL = executable
            process.arguments = [ScreenshotShareHost.launchArgument, session.directoryID.uuidString,
                                 session.fileURL.lastPathComponent, NSStringFromRect(anchor), String(window.level.rawValue)]
            try session.start(process, from: window)
            current = session
        } catch {
            showPreparationError(from: window)
        }
    }

    func start(_ process: Process, from window: NSWindow) throws {
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        keepAlive = self
        hostInput = input.fileHandleForWriting
        hostOutput = output.fileHandleForReading
        sourceWindow = window
        setSharingActive(true)
        sourceCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelPresentation() }
        }
        hostOutput?.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self else { return }
                if data.isEmpty { self.hostDidExit() }
                for byte in data {
                    if let event = ScreenshotShareHost.Event(rawValue: byte) { self.receive(event) }
                }
            }
        }
    }

    private func cancelPresentation() {
        guard !serviceStarted else { return }
        presentationCancelled = true
        try? hostInput?.close()
        hostInput = nil
    }

    func receive(_ event: ScreenshotShareHost.Event) {
        switch event {
        case .presented: presented = true
        case .selected: beginService()
        }
    }

    private func beginService() {
        guard !isFinished, !presentationCancelled, !serviceStarted else { return }
        serviceStarted = true
        setSharingActive(true)
        var seen = Set<ObjectIdentifier>()
        func collect(_ window: NSWindow) {
            guard window.isVisible, seen.insert(ObjectIdentifier(window)).inserted else { return }
            loweredWindows.append(WindowState(window))
            for child in window.childWindows ?? [] { collect(child) }
        }
        for source in sourceWindows { if let window = source.window { collect(window) } }
        for state in loweredWindows { state.window?.level = .normal }
        let chosen = serviceChosen
        serviceChosen = nil
        chosen?()
    }

    func hostDidExit() {
        guard !isFinished else { return }
        isFinished = true
        if let sourceCloseObserver { NotificationCenter.default.removeObserver(sourceCloseObserver) }
        sourceCloseObserver = nil
        try? hostInput?.close()
        hostInput = nil
        hostOutput = nil
        // Closed or hidden windows keep their visibility while their original level is restored.
        for state in loweredWindows { state.window?.level = state.level }
        loweredWindows = []
        serviceChosen = nil
        if serviceStarted, FileManager.default.fileExists(atPath: directory.fileSystemPath) {
            retainDirectoryForReceiver()
        } else {
            try? FileManager.default.removeItem(at: directory)
        }
        setSharingActive(false)
        keepAlive = nil
        if !presented, !presentationCancelled, let sourceWindow, sourceWindow.isVisible {
            Self.showPreparationError(from: sourceWindow)
        }
    }

    private func retainDirectoryForReceiver() {
        guard !retainedForReceiver else { return }
        retainedForReceiver = true
        let directory = self.directory
        let retention = max(0, retentionSeconds)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.fileSystemPath)
        Task.detached(priority: .utility) {
            do {
                try await Task.sleep(for: .seconds(retention))
                try FileManager.default.removeItem(at: directory)
            } catch {
                // Startup cleanup also removes expired share directories if the app exits first.
            }
        }
    }

    nonisolated static func removeExpired(
        from temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        now: Date = Date(),
        retentionSeconds: TimeInterval = defaultRetentionSeconds
    ) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let folders = try? files.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: Array(keys))
        else { return }
        let cutoff = now.addingTimeInterval(-retentionSeconds)
        for folder in folders {
            let name = folder.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let values = try? folder.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink != true, let modified = values.contentModificationDate,
                  modified <= cutoff else { continue }
            try? files.removeItem(at: folder)
        }
    }

    private func setSharingActive(_ active: Bool) {
        guard active != sharingActive else { return }
        sharingActive = active
        activityChanged?(active)
    }

    private static func showPreparationError(from window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = L10n.text("couldNotPrepareTheImageForSharing")
        alert.window.level = window.level
        AppAlert.runModal(alert)
    }
}
