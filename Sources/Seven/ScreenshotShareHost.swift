import AppKit
import UniformTypeIdentifiers

/// Presents AppKit's share picker in a process that can exit without stopping the main app.
@MainActor final class ScreenshotShareHost: NSObject, NSApplicationDelegate, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    static let launchArgument = "--screenshot-share-host"
    enum Event: UInt8 { case presented = 1, selected, shown }
    /// Sent by the main app to close an undecided picker. End of input means the main app itself is gone.
    static let cancelCommand = Data("\n".utf8)
    /// A chosen destination is reported asynchronously, so a click waits this long before it counts as a cancel.
    private static let outsideClickDelay: TimeInterval = 0.1
    /// AppKit reports the picker visible slightly before it is drawn, and nobody can react to it sooner than this.
    private static let reactionTime: TimeInterval = 0.25

    private let fileURL: URL
    private let anchor: AnchorWindow
    private var picker: NSSharingServicePicker?
    private var escapeMonitor: Any?
    private var outsideClickMonitor: Any?
    private var shownTimer: Timer?
    private var shown = false
    private var selected = false
    private var finished = false

    private final class AnchorWindow: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private init(fileURL: URL, frame: NSRect, level: Int) {
        self.fileURL = fileURL
        anchor = AnchorWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.hasShadow = false
        anchor.hidesOnDeactivate = false
        anchor.isReleasedWhenClosed = false
        anchor.ignoresMouseEvents = true
        anchor.animationBehavior = .none
        anchor.level = NSWindow.Level(rawValue: level)
        anchor.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        anchor.contentView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        super.init()
    }

    static func run(arguments: [String]) {
        guard arguments.count == 4,
              let id = UUID(uuidString: arguments[0]), let level = Int(arguments[3]) else { return }
        let name = arguments[1]
        let frame = NSRectFromString(arguments[2])
        guard name.hasPrefix("Seven_"), name.hasSuffix(".png"), !name.contains("/"),
              !frame.isEmpty, [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) else { return }
        let directory = ScreenshotSharingSession.directory(id: id, in: FileManager.default.temporaryDirectory)
        let fileURL = directory.appending(path: name)
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else { return }

        // If Seven exits while the picker is open, writing an event must not abort cleanup.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let host = ScreenshotShareHost(fileURL: fileURL, frame: frame, level: level)
        app.delegate = host
        withExtendedLifetime(host) { app.run() }
    }

    static func shareItem(for fileURL: URL) -> NSItemProvider {
        // System Copy turns additional URL representations into separate pasteboard items.
        // One file-backed PNG lets extensions load either the file or its bytes.
        // Opening it in place hands out the retained export. A temporary copy would vanish before Notes or Messages reads it.
        let item = NSItemProvider()
        item.suggestedName = fileURL.lastPathComponent
        item.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: .openInPlace, visibility: .all) { completion in
            completion(fileURL, false, nil)
            return nil
        }
        return item
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FileHandle.standardInput.readabilityHandler = { [weak self] handle in
            guard handle.availableData.isEmpty else {
                DispatchQueue.main.async { self?.cancelPicker() }
                return
            }
            handle.readabilityHandler = nil
            DispatchQueue.main.async { self?.finish() }
        }
        guard let content = anchor.contentView else { finish(); return }
        let picker = NSSharingServicePicker(items: [Self.shareItem(for: fileURL)])
        picker.delegate = self
        self.picker = picker
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.isEscape(event) else { return event }
            let cancelled = MainActor.assumeIsolated { self?.cancelPicker() == true }
            return cancelled ? nil : event
        }
        // The editor behind the picker belongs to the main app, so AppKit does not always close the picker for clicks there.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shown else { return }
                let frames = self.pickerWindows.map(\.frame)
                guard Self.isOutside(NSEvent.mouseLocation, windows: frames) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.outsideClickDelay) { [weak self] in self?.cancelPicker() }
            }
        }
        anchor.orderFrontRegardless()
        anchor.makeKey()
        picker.show(relativeTo: content.bounds, of: content, preferredEdge: .minY)
        send(.presented)
        // AppKit loads destinations before the picker reaches the screen. Until then, a repeated click is impatience, not a cancel.
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportShown() }
        }
        shownTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private var pickerWindows: [NSWindow] { NSApp.windows.filter { $0.isVisible && $0 !== anchor } }

    private func reportShown() {
        guard pickerWindows.contains(where: { $0.occlusionState.contains(.visible) }) else { return }
        shownTimer?.invalidate()
        shownTimer = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reactionTime) { [weak self] in
            guard let self, !self.selected, !self.finished else { return }
            self.shown = true
            self.send(.shown)
        }
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, delegateFor service: NSSharingService) -> (any NSSharingServiceDelegate)? { self }

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if service == nil { finish() }
        else { selectService() }
    }

    func sharingService(_ service: NSSharingService, willShareItems items: [Any]) { selectService() }
    func sharingService(_ service: NSSharingService, didShareItems items: [Any]) { finish(removeDirectory: false) }
    func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: Error) { finish(removeDirectory: true) }

    /// Picker content may be drawn by a system service, so its clicks can also arrive as events from another process.
    /// Without a visible picker window the click cannot be judged and must not cancel a choice in progress.
    nonisolated static func isOutside(_ point: NSPoint, windows: [NSRect]) -> Bool {
        !windows.isEmpty && !windows.contains { $0.contains(point) }
    }

    nonisolated static func isEscape(_ event: NSEvent) -> Bool {
        event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    @discardableResult private func cancelPicker() -> Bool {
        guard !selected, !finished else { return false }
        finish()
        return true
    }

    private func selectService() {
        guard !finished, !selected else { return }
        selected = true
        removeCancelMonitors()
        send(.selected)
    }

    private func removeCancelMonitors() {
        shownTimer?.invalidate()
        shownTimer = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    private func send(_ event: Event) {
        do { try FileHandle.standardOutput.write(contentsOf: Data([event.rawValue])) }
        catch { finish() }
    }

    private func finish(removeDirectory: Bool = true) {
        guard !finished else { return }
        finished = true
        FileHandle.standardInput.readabilityHandler = nil
        removeCancelMonitors()
        // Let AppKit finish unwinding the delegate callback before closing its interface.
        DispatchQueue.main.async {
            self.picker?.delegate = nil
            self.picker?.close()
            self.picker = nil
            self.anchor.close()
            if removeDirectory {
                try? FileManager.default.removeItem(at: self.fileURL.deletingLastPathComponent())
            }
            NSApp.terminate(nil)
        }
    }
}
