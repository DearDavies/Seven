import AppKit
import Carbon.HIToolbox
import Combine
import CryptoKit
import ImageIO

/// Something copied elsewhere, on its way to the shelf.
struct ScreenshotShelfClip: Sendable {
    enum Content: Sendable {
        case text(String)
        /// `title` is the page's name when the browser gave one.
        case link(String, title: String?)
        case image(ScreenshotShelfStore.Image)
        /// A file copied in Finder, by where it is; the shelf keeps no copy of it.
        case file(URL, ScreenshotShelfStore.FileLook)
    }

    let content: Content
    /// The app it was copied in, by the name shown to the user.
    let source: String?
    /// The same app by its bundle identifier, for its icon.
    let sourceBundle: String?
    /// Tells the same content copied twice.
    let digest: String

    init(text: String, source: String? = nil, sourceBundle: String? = nil) {
        self.init(content: .text(text), data: Data(text.utf8), source: source, sourceBundle: sourceBundle)
    }

    init(link: String, title: String? = nil, source: String? = nil, sourceBundle: String? = nil) {
        self.init(content: .link(link, title: title), data: Data(link.utf8), source: source, sourceBundle: sourceBundle)
    }

    /// A copied file, told apart by its path: a video or picture shows as itself, anything else as a file.
    init(file url: URL, source: String? = nil, sourceBundle: String? = nil) {
        self.init(content: .file(url, ScreenshotShelfStore.look(of: url)),
                  data: Data(url.standardizedFileURL.path(percentEncoded: false).utf8), source: source, sourceBundle: sourceBundle)
    }

    /// Decodes and fingerprints off the main actor; nil when the data is no image.
    static func image(_ data: Data, source: String?, sourceBundle: String? = nil) async -> ScreenshotShelfClip? {
        await Task.detached(priority: .utility) {
            guard let file = CGImageSourceCreateWithData(data as CFData, nil),
                  let raster = CGImageSourceCreateImageAtIndex(file, 0, nil) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any]
            func points(_ pixels: Int, _ key: CFString) -> CGFloat {
                let density = (properties?[key] as? Double).flatMap { $0 >= 1 ? $0 : nil } ?? 72
                return CGFloat(Double(pixels) / density * 72)
            }
            let size = CGSize(width: points(raster.width, kCGImagePropertyDPIWidth), height: points(raster.height, kCGImagePropertyDPIHeight))
            return ScreenshotShelfClip(content: .image(.init(raster: raster, size: size)), data: data, source: source,
                                       sourceBundle: sourceBundle)
        }.value
    }

    private init(content: Content, data: Data, source: String?, sourceBundle: String?) {
        self.content = content
        self.source = source
        self.sourceBundle = sourceBundle
        digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Reads what the user copied: text without its formatting, a web link, an image, or files.
@MainActor
enum ScreenshotShelfClipboard {
    static let textByteLimit = 1_024 * 1_024
    /// More files than this at once are left out, as a copy of a whole disk would be.
    static let fileLimit = 1_000
    private static let remoteType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")
    private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    private static let linkTitleType = NSPasteboard.PasteboardType("public.url-name")
    /// Marks password managers and similar tools used before the shared ones existed.
    private static let olderPrivateTypes: Set<NSPasteboard.PasteboardType> = [
        .init("com.agilebits.onepassword"), .init("de.petermaurer.TransientPasteboardType"),
        .init("com.typeit4me.clipping"), .init("Pasteboard generator type"), .init("net.antelle.keeweb")
    ]

    /// The app a copy came from.
    struct Source: Equatable, Sendable {
        var name: String?
        var bundle: String?
    }

    enum Reading {
        case text(ScreenshotShelfClip)
        case image(Data, Source)
        case files([URL], Source)
    }

    static func isPrivate(_ pasteboard: NSPasteboard) -> Bool {
        PasteboardSnapshot.containsSensitiveOrTransientPayload(pasteboard)
            || !olderPrivateTypes.isDisjoint(with: pasteboard.types ?? [])
    }

    static func isFromAnotherDevice(_ pasteboard: NSPasteboard) -> Bool { pasteboard.types?.contains(remoteType) == true }

    /// The app that says it wrote the clipboard, which may differ from the one in front.
    static func declaredSource(of pasteboard: NSPasteboard) -> String? {
        pasteboard.string(forType: sourceType).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Nil when there is nothing the shelf takes, such as a password, or files promised rather than given.
    static func read(_ pasteboard: NSPasteboard, source: Source = Source()) -> Reading? {
        guard let types = pasteboard.types, !types.isEmpty, !isPrivate(pasteboard) else { return nil }
        var source = source
        if let bundle = declaredSource(of: pasteboard) {
            // Kept even when the app cannot be found, so it can still be left out.
            source = Source(name: appName(bundleIdentifier: bundle), bundle: bundle)
        }
        if SelectionTextDecoder.containsFilePayload(pasteboard) {
            let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
                .filter(\.isFileURL).map { ($0 as NSURL).isFileReferenceURL() ? ($0 as NSURL).filePathURL ?? $0 : $0 }
            return (1...fileLimit).contains(files.count) ? .files(files, source) : nil
        }
        let imageType = [NSPasteboard.PasteboardType.png, .tiff].first(where: types.contains)
        let text = pasteboard.string(forType: .string) ?? (imageType == nil ? pasteboard.string(forType: .URL) : nil) ?? ""
        let link = webLink(text)
        // Spreadsheets add a picture of the cells to their text; browsers add an address to a picture.
        if let imageType, link != nil || text.allSatisfy(\.isWhitespace) {
            return pasteboard.data(forType: imageType).map { .image($0, source) }
        }
        guard !text.allSatisfy(\.isWhitespace), text.utf8.count <= textByteLimit else { return nil }
        guard let link else { return .text(.init(text: text, source: source.name, sourceBundle: source.bundle)) }
        let title = pasteboard.string(forType: linkTitleType)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .text(.init(link: link, title: title.flatMap { $0.isEmpty || $0 == link ? nil : $0 },
                           source: source.name, sourceBundle: source.bundle))
    }

    /// The whole text as one web address; text that merely contains one stays text.
    static func webLink(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host()?.isEmpty == false else { return nil }
        return text
    }

    private static func appName(bundleIdentifier: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { FileManager.default.displayName(atPath: $0.fileSystemPath) }
            .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
    }
}

/// Puts what the user copies on the shelf while they have that turned on. The system does not announce copies, so it
/// looks at the clipboard's change count and reads the contents only after a change.
@MainActor
final class ScreenshotShelfClipboardMonitor {
    private static let interval: TimeInterval = 0.3
    /// Apps empty the clipboard before they fill it, so a change is read once it has settled.
    private static let settling: Duration = .milliseconds(80)

    private let pasteboard: NSPasteboard
    private let workspaceNotificationCenter: NotificationCenter
    private weak var store: ScreenshotShelfStore?
    private weak var preferences: ScreenshotShelfPreferences?
    private var timer: Timer?
    private var reading: Task<Void, Never>?
    private var handled = 0
    /// Reads that found the clipboard emptied and not yet filled, for the change being read.
    private var emptyReads = (count: 0, reads: 0)
    /// About three seconds of waiting for an app to fill what it emptied, since filling does not count as a change; after
    /// that the empty clipboard counts as read.
    private static let emptyReadLimit = 10
    private var observation: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var activeSource = ScreenshotShelfClipboard.Source()
    private var pendingSource: (count: Int, source: ScreenshotShelfClipboard.Source, switched: Bool)?

    var frontmostApplication: () -> ScreenshotShelfClipboard.Source = {
        let app = NSWorkspace.shared.frontmostApplication
        return .init(name: app?.localizedName, bundle: app?.bundleIdentifier)
    }
    /// On while a password field anywhere has the keyboard.
    var isTypingPassword: () -> Bool = { IsSecureEventInputEnabled() }
    var accessIsBlocked: () -> Bool

    init(pasteboard: NSPasteboard = .general,
         workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.pasteboard = pasteboard
        self.workspaceNotificationCenter = workspaceNotificationCenter
        accessIsBlocked = { Self.accessIsBlocked(to: pasteboard) }
    }

    deinit {
        workspaceObservers.forEach(workspaceNotificationCenter.removeObserver)
    }

    var isRunning: Bool { timer != nil }

    /// True when the system would ask the user about every read, or refuse it. A first read is let through, since only
    /// then does the system offer the choice in its settings.
    static func accessIsBlocked(to pasteboard: NSPasteboard = .general) -> Bool {
        guard #available(macOS 15.4, *) else { return false }
        return [.ask, .alwaysDeny].contains(pasteboard.accessBehavior)
    }

    func start(preferences: ScreenshotShelfPreferences) {
        store = preferences.store
        self.preferences = preferences
        observation = preferences.$isEnabled.combineLatest(preferences.$collectsClipboard).map { $0 && $1 }.removeDuplicates()
            .sink { [weak self] in self?.setRunning($0) }
    }

    func stop() {
        observation = nil
        setRunning(false)
    }

    private func setRunning(_ running: Bool) {
        guard running != isRunning else { return }
        timer?.invalidate()
        timer = nil
        reading?.cancel()
        reading = nil
        let center = workspaceNotificationCenter
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers.removeAll()
        pendingSource = nil
        guard running else { return }
        // What was copied before stays out.
        handled = pasteboard.changeCount
        activeSource = frontmostApplication()
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    self?.applicationDidActivate(.init(name: app?.localizedName, bundle: app?.bundleIdentifier))
                }
            },
            center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    self?.applicationDidDeactivate(.init(name: app?.localizedName, bundle: app?.bundleIdentifier))
                }
            }
        ]
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer.tolerance = Self.interval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func applicationDidActivate(_ next: ScreenshotShelfClipboard.Source) {
        guard isRunning else { return }
        let previous = activeSource
        if next.bundle != nil || next.name != nil { activeSource = next }
        if previous.bundle != nil || previous.name != nil {
            check(preferredSource: previous)
        } else {
            check()
        }
    }

    func applicationDidDeactivate(_ departing: ScreenshotShelfClipboard.Source) {
        guard isRunning else { return }
        if departing.bundle != nil || departing.name != nil {
            check(preferredSource: departing)
        } else {
            check()
        }
    }

    private func check(preferredSource: ScreenshotShelfClipboard.Source? = nil) {
        guard reading == nil, pasteboard.changeCount != handled, !ClipboardOwnership.isBorrowed(pasteboard) else { return }
        let count = pasteboard.changeCount
        let source: ScreenshotShelfClipboard.Source
        let switched: Bool
        if let preferredSource {
            source = preferredSource
            switched = true
            pendingSource = (count, preferredSource, true)
        } else if let pending = pendingSource, pending.count == count {
            source = pending.source
            switched = pending.switched
        } else {
            let current = frontmostApplication()
            activeSource = current
            source = current
            switched = false
            pendingSource = (count, current, false)
        }
        let currentFrontBundle = switched ? frontmostApplication().bundle : nil
        let wasTypingPassword = isTypingPassword()
        reading = Task { [weak self] in
            try? await Task.sleep(for: Self.settling)
            guard let self, !Task.isCancelled else { return }
            await collect(count, source: source, currentFrontBundle: currentFrontBundle, wasTypingPassword: wasTypingPassword)
            if !Task.isCancelled { reading = nil }
        }
    }

    private func collect(_ count: Int, source: ScreenshotShelfClipboard.Source,
                         currentFrontBundle: String? = nil, wasTypingPassword: Bool) async {
        // Still changing, or Seven borrowed it meanwhile: the next check starts over.
        guard pasteboard.changeCount == count, !ClipboardOwnership.isBorrowed(pasteboard) else {
            if pasteboard.changeCount != count { pendingSource = nil }
            return
        }
        guard !ClipboardOwnership.wroteCurrentContents(of: pasteboard), !wasTypingPassword, !accessIsBlocked() else {
            handled = count
            pendingSource = nil
            return
        }
        // Emptied but not filled yet; one that stays empty is left alone until the next change.
        guard pasteboard.types?.isEmpty == false else {
            emptyReads = (count, emptyReads.count == count ? emptyReads.reads + 1 : 1)
            if emptyReads.reads >= Self.emptyReadLimit {
                handled = count
                pendingSource = nil
            }
            return
        }
        handled = count
        pendingSource = nil
        guard !ScreenshotShelfClipboard.isFromAnotherDevice(pasteboard) else { return }
        // Checked before the contents are read, so nothing of an excluded app's copy or a password is touched.
        guard !isTypingPassword(), preferences?.excludes(source.bundle) != true,
              preferences?.excludes(currentFrontBundle) != true,
              preferences?.excludes(ScreenshotShelfClipboard.declaredSource(of: pasteboard)) != true else { return }
        let reading = ScreenshotShelfClipboard.read(pasteboard, source: source)
        // Read across a change, it could belong to either copy.
        guard pasteboard.changeCount == count, let reading, preferences?.excludes(reading.source.bundle) != true,
              case let clips = await reading.clips(), !Task.isCancelled else { return }
        for clip in clips { store?.add(clip) }
    }
}

extension ScreenshotShelfClipboard.Reading {
    var source: ScreenshotShelfClipboard.Source {
        switch self {
        case .text(let clip): .init(name: clip.source, bundle: clip.sourceBundle)
        case .image(_, let source), .files(_, let source): source
        }
    }

    /// One clip for each file copied together, in the order to add them so the first file ends up in front.
    @MainActor
    func clips() async -> [ScreenshotShelfClip] {
        switch self {
        case .text(let clip): return [clip]
        case .image(let data, let source):
            return await ScreenshotShelfClip.image(data, source: source.name, sourceBundle: source.bundle).map { [$0] } ?? []
        case .files(let urls, let source):
            return urls.reversed().map { ScreenshotShelfClip(file: $0, source: source.name, sourceBundle: source.bundle) }
        }
    }
}
